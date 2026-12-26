--!nonstrict
local delivery = require("./delivery")
local render = require("./render")
local feedback = require("./feedback")
local voice = require("./voice")
local ui = tern.ui
local M = {}

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function box(class, key, children)
	return ui.el("div", {class = class, key = key}, children)
end
local function label(class, value)
	return ui.el("div", {class = class, text = tostring(value)})
end
local function button(name, action, icon, title, disabled, extra)
	local props = {
		icon = icon,
		title = title,
		disabled = disabled == true,
		variant = "quiet",
		key = action:gsub("=.*$", "") .. "_" .. tern.sha256(action):sub(1, 10),
		actions = { click = action },
	}
	if type(extra) == "table" then
		for k, v in pairs(extra) do props[k] = v end
	end
	return ui.button(name, props)
end
local function close()
	return button("", "cancel", "x", "Закрыть")
end
local function active_target(s)
	for _, t in ipairs(s.targets or {}) do
		if t.pane == s.target_pane then return t end
	end
	return (s.targets or {})[1]
end
local function phase(s)
	local stage = s.gate and s.gate.stage
	if s.sheet == "history" then return "watching", s.history and "История публикаций" or "Открываем историю…" end
	if stage == "sending" then return "sending", "Отправляем…" end
	if stage == "armed" then return "armed", "Адрес подтверждён" end
	if stage == "locked" then return "ready", "Проверьте адрес" end
	if stage == "success" then return "published", "Опубликовано" end
	if s.pending and not stage then return "alert", "Проверьте историю" end
	if s.pending or s.notice then return "alert", s.notice or "Доставка не подтверждена" end
	if s.loading then return "watching", "Загружаем…" end
	if s.block_copy then return "alert", "Возможна утечка" end
	if not delivery.ready(s) then return "alert", "Нужны исправления" end
	if s.verify_error then return "alert", s.verify_error end
	if s.voice and s.voice.stage == "recording" then return "recording", "Запись " .. voice.elapsed_label(s.voice) end
	if s.voice and s.voice.stage == "transcribing" then return "verifying", "Распознаём…" end
	if s.agent_job then
		if s.agent_job.stage == "queued" then return "verifying", "В очереди…" end
		if s.agent_job.stage == "sending" then return "verifying", "Отправлено…" end
		return "working", "Агент правит…"
	end
	if next(s.changed) then return "updating", "Пост обновлён" end
	if s.check_visible then return "verifying", "Проверяем адрес…" end
	if s.copied then return "watching", s.copied.message end
	if s.marking then return "watching", "Выбрано: " .. #s.marks end
	if s.pocket == "series" then return "watching", "Выберите пост" end
	if s.pocket == "settings" then return "watching", s.viewport == "mobile" and "Телефон · 390" or "Компьютер · 640" end
	if s.duplicate then return "published", "Уже опубликовано" end
	if s.sleeping then return "sleeping", "Готово" end
	if delivery.verified(s) then return "ready", "Готово" end
	return "watching", "Черновик"
end
local function mascot(state)
	return box("tg-orb " .. state, "orb", {
		box("tg-eyes", "eyes", {box("tg-eye", "left", {}), box("tg-eye", "right", {})}),
	})
end
local function destination(d)
	if d.will_create_topic then return "Создать тему «" .. (d.topic_title or d.project) .. "»" end
	return d.topic_title or d.configured_title or d.project
end
local function chat(d)
	local title = d.chat_type == "private" and "Личный чат" or "Чат"
	if d.configured_title and not d.topic_title then title ..= " · " .. d.project end
	return title
end
local function time(stamp)
	if not stamp then return "" end
	return (stamp:gsub("^(%d+)%-(%d+)%-(%d+)T(%d+:%d+):%d+Z$", "%3.%2.%1 · %4 UTC"))
end
local function series(p)
	return p.series and (p.series.index .. " / " .. p.series.total) or nil
end

local function preview(s, p, status)
	local d = s.verified and s.verified.destination or s.gate and s.gate.destination or s.receipt and s.receipt.destination
	local name = d and destination(d) or p.meta.project or "Telegram"
	local header = box("tg-chat", "chat", {
		box("tg-avatar", "avatar", {ui.node("icon", {name = "send"})}),
		box("tg-identity", "identity", {label("tg-name", name), label("tg-subtitle", d and chat(d) or "Предпросмотр")}),
		label("tg-status", status),
	})
	if s.block_copy then
		return box("tg-device " .. s.viewport, "device", {header, label("tg-problem", "Содержимое скрыто. Проверьте замечания перед публикацией.")})
	end
	local message = {box("tg-body", "body", render.blocks(s, p.blocks, "root")),
		label("tg-stamp", s.receipt and s.receipt.revision == p.revision and time(s.receipt.sent_at) or "Черновик")}
	if s.show_fold and s.viewport == "mobile" and (p.metrics.text_chars > 500 or p.metrics.media_count > 1) then
		table.insert(message, box("tg-fold", "fold", {}))
	end
	return box("tg-device " .. s.viewport .. " " .. s.theme .. (s.marking and " marking" or ""), "device", {
		header, box("tg-bubble", "bubble", message),
	})
end

local function pocket(s, p)
	local items = {}
	if s.pocket == "topics" then
		if not s.topics then table.insert(items, label("tg-muted", "Загружаем темы…"))
		elseif #s.topics == 0 then table.insert(items, label("tg-muted", "Нет доступных тем")) end
		for i, d in ipairs(s.topics or {}) do
			table.insert(items, button(destination(d), "topic=" .. i, nil, chat(d), d.project == p.meta.project))
		end
	elseif s.pocket == "lint" then
		for _, d in ipairs(p.diagnostics or {}) do
			local line = d.source and d.source.line
			table.insert(items, label("tg-problem", (line and ("Строка " .. line .. " · ") or "") .. d.message))
		end
		if s.media_error then table.insert(items, label("tg-problem", s.media_error)) end
		if #items == 0 then table.insert(items, label("tg-muted", "В посте нет замечаний")) end
		table.insert(items, button("Обновить", "reload", "repeat"))
	elseif s.pocket == "series" and p.series then
		for i, item in ipairs(p.series.items) do
			table.insert(items, button(item.index .. " · " .. item.title, "series=" .. i, nil, nil, item.source_path == p.source_path))
		end
	else
		local meta = p.meta
		local row = {button(s.viewport == "mobile" and "390 px" or "640 px", "viewport", "monitor"),
			button(s.theme == "dark" and "Тёмная" or "Светлая", "theme", "moon"),
			button(s.reveal and "Скрыть спойлеры" or "Показать спойлеры", "spoiler")}
		if s.viewport == "mobile" then table.insert(row, button(s.show_fold and "Убрать метку" or "Первый экран", "fold")) end
		table.insert(items, box("tg-row", "appearance", row))
		local route = {button(meta.project, "topics", "hash", "Получатель", s.pending ~= nil),
			button(meta.silent and "Без звука" or "Со звуком", "silent", meta.silent and "moon" or "bell", nil, s.pending ~= nil),
			button(meta.privacy == "public" and "Публичный" or "Внутренний", "privacy", "shield", "Проверка содержимого", s.pending ~= nil)}
		if next(s.overrides) then table.insert(route, button("Сбросить", "reset")) end
		table.insert(items, box("tg-row", "route", route))
		table.insert(items, box("tg-narrow-history", "history", {button("История публикаций", "history", "history")}))
	end
	return box("tg-pocket", "pocket", items)
end

local function composer(s, stale)
	local target = active_target(s)
	local targets = s.targets or {}
	local multi = #targets > 1
	local pill_text = target and ("→ " .. target.label .. (multi and " ▾" or "")) or "Нет агента"
	local pill_title = target
		and (multi and ("Переключить агента (" .. #targets .. " в вкладке) · " .. (target.detail or target.label))
			or ("Целевой агент: " .. (target.detail or target.label)))
		or "Откройте рядом AGY/OMP или скопируйте подборку"
	local pill_cls = "tg-agent-pill" .. (not target and " missing" or (multi and " switchable" or ""))
	local pill_props = { class = pill_cls, key = "agent", title = pill_title }
	if multi then pill_props.actions = { click = "cycle_agent" } end
	local pill = ui.el("div", pill_props, {
		ui.node("icon", { name = "sparkle" }),
		label("tg-agent-name", pill_text),
	})

	local status_node
	if s.voice and s.voice.stage == "recording" then
		status_node = label("tg-voice-badge recording", "● Запись " .. voice.elapsed_label(s.voice))
	elseif s.voice and s.voice.stage == "transcribing" then
		status_node = label("tg-voice-badge busy", "Распознаём…")
	elseif stale then
		status_node = label("tg-voice-badge warn", "Выберите заново")
	else
		status_node = label("tg-composer-hint", "Enter отправить · Shift+Enter перенос")
	end

	local recording = s.voice and s.voice.stage == "recording"
	local transcribing = s.voice and s.voice.stage == "transcribing"
	local mic_btn = box("tg-mic" .. (recording and " recording" or ""), "mic", {
		button(
			"",
			"voice_toggle",
			recording and "stop" or "mic",
			recording and "Остановить запись и распознать" or (transcribing and "Распознаём и улучшаем…" or "Голосовая диктовка (GigaAM + Enhancer)"),
			transcribing == true,
			{ on = recording == true, busy = transcribing == true }
		),
	})

	local editor = ui.node("editor", {
		key = "prompt",
		text = s.draft or "",
		cursor = s.draft_cursor or 0,
		placeholder = "Напишите или продиктуйте правку…",
		maxLines = 4,
		variant = "field",
		aria = "Инструкция для агента",
	})

	return box("tg-composer", "composer", {
		box("tg-composer-head", "head", { pill, status_node }),
		box("tg-composer-row", "row", { editor, mic_btn }),
	})
end

local function dock(s, p, state)
	local row = {mascot(state)}
	local items = {}
	local composing = feedback.composer_open(s)
	if p and s.marking then
		local stale = feedback.has_stale(s)
		if composing then
			table.insert(items, composer(s, stale))
		end
		local target = active_target(s)
		local has_draft = trim(s.draft) ~= ""
		local send_disabled = stale or #s.marks == 0 or not target or not has_draft or s.voice ~= nil or s.agent_job ~= nil
		local send_title = not target and "Нет активного агента — используйте Копировать"
			or not has_draft and "Напишите или продиктуйте правку"
			or "Отправить правку агенту (Enter)"
		table.insert(row, label("tg-counter", stale and "Выберите заново" or s.copied and "Скопировано" or "Выбрано: " .. #s.marks))
		table.insert(row, button("", "clear", "trash", "Сбросить отметки", #s.marks == 0))
		table.insert(row, box("tg-copy-notes", "copy_notes", {
			button("", "collect", "copy", "Скопировать подборку агенту", stale or #s.marks == 0),
		}))
		table.insert(row, box("tg-cta", "send_agent", {
			button("Отправить", "send_agent", "send", send_title, send_disabled),
		}))
		table.insert(row, close())
	else
		if p then
			if s.pocket then table.insert(items, pocket(s, p)) end
			if p.series then table.insert(row, box("tg-series", "series", {button(series(p), "pocket=series", nil, "Посты серии", s.pending ~= nil)})) end
			if #p.diagnostics > 0 or s.media_error then table.insert(row, button("", "lint", "warn", "Замечания к посту")) end
			table.insert(row, box("tg-mark", "mark", {button("", "mark", "message", "Выбрать фрагменты для агента", s.block_copy or s.loading)}))
			table.insert(row, box("tg-settings", "settings", {button("", "pocket=settings", "sliders", "Вид и публикация")}))
			table.insert(row, box("tg-history", "history", {button("", "history", "history", "История публикаций")}))
		end
		local name, action = "Опубликовать", "ask"
		if s.pending then name, action = "Проверить", "history"
		elseif s.verify_error or not p or s.notice then name, action = "Обновить", "reload"
		elseif s.duplicate then name = "Повторить…"
		elseif not s.loading and not delivery.ready(s) then name, action = "Проблемы", "lint" end
		table.insert(row, box("tg-cta", "cta", {button(name, action, nil, nil, s.loading or s.ask ~= nil)}))
	end
	table.insert(items, box("tg-controls", "controls", row))
	local island_cls = "tg-island" .. (s.pocket and " open" or "") .. (composing and " composing" or "")
	return ui.col({box("tg-dock" .. ((s.gate or s.sheet) and " covered" or ""), "dock", {
		box(island_cls, "island", items),
	})})
end

local function tile(title, value)
	return box("tg-tile", nil, {label("tg-amount", value), label("tg-muted", title)})
end
local function audit(r)
	local values = {{"Версия", r.revision}, {"Маршрут", r.delivery_revision}, {"Операция", r.operation_id}}
	local d = r.chat_id and r or r.destination
	if d then
		table.insert(values, {"Чат", d.chat_id})
		table.insert(values, {"Тема", d.topic_id or "—"})
	end
	if r.message_id then table.insert(values, {"Сообщение", r.message_id}) end
	local lines = {}
	for _, pair in ipairs(values) do table.insert(lines, label("tg-id", pair[1] .. " · " .. tostring(pair[2]))) end
	return ui.node("section", {key = "audit", head = "Аудит", collapsible = true, collapsed = true}, lines)
end
local names = {heading = "Заголовки", table = "Таблицы", slideshow = "Слайдшоу", photo = "Фотографии", pre = "Код",
	details = "Раскрываемые блоки", collage = "Коллажи", list = "Списки", document = "Документы", buttons = "Кнопки",
	blockquote = "Цитаты", pullquote = "Выноски", math = "Формулы", tables = "Размеры таблиц", slideshows = "Слайды",
	collages = "Кадры в коллажах", details_open = "Подробности", code_languages = "Языки кода"}
local function human(value)
	if type(value) ~= "table" then return tostring(value) end
	local parts = {}
	for _, v in ipairs(value) do
		if type(v) == "table" then table.insert(parts, tostring(v[1]) .. " × " .. tostring(v[2]))
		elseif type(v) == "boolean" then table.insert(parts, v and "открыты" or "свёрнуты")
		else table.insert(parts, tostring(v)) end
	end
	return #parts == 0 and "нет" or table.concat(parts, ", ")
end
local function receipt(r)
	local diff, summary = r.structural_diff or {}, r.server_summary
	local match = diff.status == "match"
	local verdict = match and "Проверенная структура совпала" or diff.status == "different" and "Опубликовано с отличиями" or "Telegram не вернул структуру"
	local nodes = {label(match and "tg-good" or "tg-problem", verdict)}
	if summary then
		local tiles = {}
		local counts = summary.types or {}
		if counts.heading then table.insert(tiles, tile("Заголовки", counts.heading)) end
		if (counts.table or 0) > 0 then table.insert(tiles, tile("Таблицы", summary.tables and #summary.tables > 0 and human(summary.tables) or counts.table)) end
		if summary.slideshows and #summary.slideshows > 0 then table.insert(tiles, tile("Слайды", human(summary.slideshows))) end
		if #tiles < 3 and summary.media_count then table.insert(tiles, tile("Медиа", summary.media_count)) end
		table.insert(nodes, box("tg-tiles", "tiles", tiles))
	end
	local missing = {}
	local details = {tables = "types.table", details_open = "types.details", slideshows = "types.slideshow", collages = "types.collage", code_languages = "types.pre"}
	for _, d in ipairs(diff.items or {}) do
		if d.actual == 0 then missing[d.field] = true end
	end
	for _, d in ipairs(diff.items or {}) do
		if not missing[details[d.field]] then
			local name = names[d.field:gsub("^types%.", "")] or "Содержимое"
			local sentence = name .. ": " .. human(d.expected) .. " → " .. human(d.actual)
			if missing[d.field] then sentence = name .. ": отсутствуют в ответе Telegram" end
			table.insert(nodes, label("tg-diff", sentence))
		end
	end
	if r.url and r.url:match("^https://t%.me/") then table.insert(nodes, ui.text({ui.link("Открыть сообщение", r.url, "link")})) end
	table.insert(nodes, audit(r))
	return box("tg-stack", "receipt", nodes)
end
local function sheet(s, state, status)
	local g, p = s.gate, s.post
	local past = s.sheet == "history"
	if not g and not past then return nil end
	local stage = past and "history" or g.stage
	local title, subtitle = status, ""
	local nodes = {}
	if past then
		title, subtitle = "История публикаций", p and not s.block_copy and p.title or ""
		if not s.history or #s.history == 0 then table.insert(nodes, label("tg-muted", s.history_error or (s.history and "Публикаций пока нет" or "Загружаем…"))) end
		for _, item in ipairs(s.history or {}) do
			local r = item.receipt
			local result = item.status == "sent" and "Опубликовано" or item.status == "rejected" and "Отклонено" or item.status == "sending" and "Отправляем" or "Доставка не подтверждена"
			local name = result .. " · " .. (item.project or "") .. (r and " · " .. time(r.sent_at) or "")
			table.insert(nodes, ui.node("section", {key = item.operation_id, head = name, collapsible = true, collapsed = true}, {r and receipt(r) or audit(item)}))
		end
	elseif stage == "success" then
		local r = s.receipt
		subtitle = (r.project or "Telegram") .. " · " .. time(r.sent_at)
		table.insert(nodes, receipt(r))
	elseif stage == "error" then
		subtitle = s.pending and "Повторная отправка заблокирована" or "Проверьте пост и получателя"
		if s.pending then table.insert(nodes, button("Проверить историю", "history", "history")) end
	else
		local d = g.destination
		title = destination(d)
		subtitle = chat(d) .. (d.topic_id and " · тема №" .. d.topic_id or " · без темы")
		if d.will_create_topic then subtitle = chat(d) .. " · новая тема" end
		table.insert(nodes, label("tg-title", p.title or "Публикация в Telegram"))
		table.insert(nodes, box("tg-tiles", "tiles", {tile("Пост", series(p) or "1"), tile("Медиа", p.metrics.media_count), tile("Уведомление", g.silent and "Тихо" or "Со звуком")}))
		table.insert(nodes, label("tg-muted", p.meta.privacy == "public" and "Публичный материал" or "Внутренний материал"))
		if g.force_duplicate then table.insert(nodes, label("tg-problem", "Уже опубликовано. Будет отправлена ещё одна копия.")) end
		table.insert(nodes, audit(g))
		if stage == "sending" then table.insert(nodes, label("tg-flight", "Отправляем…"))
		else
			local armed = stage == "armed"
			table.insert(nodes, box("tg-actions", "actions", {
				box("tg-address", "address", {button(armed and "Назад" or "Адрес верный", (armed and "disarm=" or "arm=") .. g.operation_id)}),
				box("tg-send", "send", {button(g.force_duplicate and "Ещё копию" or "Отправить", "publish=" .. g.operation_id, "send", nil, not armed)}),
			}))
		end
	end
	local head = {mascot(state), box("tg-identity", "identity", {label("tg-headline", title), label("tg-muted", subtitle)})}
	if stage ~= "sending" then table.insert(head, close()) end
	table.insert(nodes, 1, box("tg-head", "head", head))
	return ui.col({ui.node("overlay", {key = "sheet", role = past and "tg-history" or "tg-publish", size = "md", modal = true, anchor = "bottom", aria = title}, {
		box("tg-sheet " .. stage, "content", nodes),
	})})
end

function M.view(s)
	s.copies = {}
	local state, status = phase(s)
	local p = s.post
	local content = p and preview(s, p, status) or label("tg-problem", status)
	return {main = ui.col({box("tg-stage", "stage", {content})}), dock = dock(s, p, state), layer = sheet(s, state, status)}
end
return M
