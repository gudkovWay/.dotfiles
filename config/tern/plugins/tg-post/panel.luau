--!nonstrict
local delivery = require("./delivery")
local render = require("./render")
local ui = tern.ui
local M = {}

local function box(class, key, children)
	return ui.el("div", {class = class, key = key}, children)
end

local function text(label, tone)
	return ui.text({ui.span(tostring(label), tone or "")})
end

local function button(label, action, disabled, primary)
	return ui.button(label, {size = "sm", variant = primary and "primary" or "quiet", disabled = disabled == true,
		actions = {click = action}, key = action:gsub("=.*$", "") .. "_" .. tern.sha256(action):sub(1,10)})
end

local function destination(d)
	local topic = d.topic_id and ("топик #" .. d.topic_id) or "без топика"
	if d.will_create_topic then topic = "создать «" .. (d.topic_title or d.project) .. "»" end
	local chat = d.chat_type == "private" and (d.topic_id and "Private · Bot Topics" or "Private") or d.chat_type or "Чат"
	return string.format("%s · %s %s · %s", d.project, chat, tostring(d.chat_id), topic)
end

local function short(revision)
	return ((revision or ""):gsub("^sha256:", "")):sub(1, 12)
end

local function toolbar(s)
	local p = s.post
	local controls = {
		button("Editor", "editor", s.path == ""),
		button((s.viewport == "mobile" and "390" or "640") .. " · " .. s.theme, "view"),
	}
	if s.view_open then
		table.insert(controls, box("tg-fold-tray", "options", {
			button(s.viewport == "mobile" and "640" or "390", "viewport"),
			button(s.theme == "dark" and "Light" or "Dark", "theme"),
			button("Fold", "fold", s.viewport ~= "mobile", s.show_fold),
			button(s.reveal and "Скрыть спойлеры" or "Показать спойлеры", "spoiler"),
			button("Reload", "reload"),
		}))
	end
	local n = p and #(p.diagnostics or {}) or 0
	table.insert(controls, button(n > 0 and ("Lint · " .. n) or "Lint", "lint", not p))
	table.insert(controls, button("История", "history"))
	table.insert(controls, button("Dry-run", "dry", not delivery.ready(s)))
	table.insert(controls, button(s.duplicate and "Повтор…" or "Send…", "ask", not delivery.verified(s), delivery.verified(s)))
	return box("tg-toolbar", "toolbar", {box("tg-capsule", "capsule", controls)})
end

local function metadata(s, p)
	local meta = p.meta
	local actions = {
		button(meta.project, "topics", s.pending ~= nil),
		button(meta.silent and "Silent" or "Notify", "silent", s.pending ~= nil),
		button(meta.privacy, "privacy", s.pending ~= nil),
	}
	if p.body_path ~= p.source_path then table.insert(actions, button("Манифест", "manifest")) end
	if next(s.overrides) then table.insert(actions, button("Сбросить изменения", "reset", s.pending ~= nil)) end
	local nodes = {box("tg-actions", "meta", actions)}
	if p.series then
		local items = {}
		for i, item in ipairs(p.series.items) do
			local active = item.source_path == p.source_path
			table.insert(items, button(tostring(item.index) .. "/" .. p.series.total, "series=" .. i, active or s.pending ~= nil, active))
		end
		table.insert(nodes, box("tg-actions tg-series", "series", items))
	end
	if s.topics then
		local choices = {button("Закрыть", "topics")}
		for i, topic in ipairs(s.topics) do
			table.insert(choices, button(destination(topic), "topic=" .. i, topic.project == meta.project))
		end
		table.insert(nodes, box("tg-actions tg-topics", "targets", choices))
	end
	if delivery.verified(s) then
		local prefix = not s.gate and "Проверено · " or (s.gate.stage == "armed" and "Взведено · " or "Подтверждение · ")
		table.insert(nodes, text(prefix .. destination(s.verified.destination), "success"))
	end
	return box("tg-meta", "meta", nodes)
end

local function diagnostics(s, p)
	local rows = {}
	for i, d in ipairs(p.diagnostics or {}) do
		local source = d.source or {}
		local kind = d.severity == "error" and "err" or (d.severity == "warning" and "warn" or "info")
		local row = {text(d.code .. " · " .. d.message, d.severity)}
		if source.line and (not source.path or source.path == p.body_path or source.path == p.source_path) then
			table.insert(row, button("Строка " .. source.line, "diag=" .. i))
		end
		table.insert(rows, box("tg-lint-row " .. kind, "diag" .. i, row))
	end
	if #rows == 0 then table.insert(rows, text("Локальная проверка: замечаний нет", "success")) end
	return box("tg-lint-panel", "lint", rows)
end

local function preview(s, p)
	local body = render.blocks(s, p.blocks, "root")
	local bubble = {box("tg-body", "body", body)}
	if s.show_fold and s.viewport == "mobile" and (p.metrics.text_chars > 500 or p.metrics.media_count > 1) then
		table.insert(bubble, box("tg-fold-marker", "fold", {ui.el("span", {class = "tg-fold-pill", text = "≈ 1 экран"})}))
	end
	local nodes = {box("tg-bubble tg-theme-transition", "bubble", bubble)}
	if s.wipe then
		table.insert(nodes, box("tg-wipe-ring " .. s.theme .. (s.wipe % 2 == 0 and " tg-wipe-a" or " tg-wipe-b"), "wipe", {}))
	end
	return box("tg-stage tg-theme-transition " .. s.viewport .. " " .. s.theme, "stage", nodes)
end

local function receipt(r)
	local diff = r.structural_diff or {status = "unavailable"}
	local lines = {text(destination(r), "strong"), text("Сообщение #" .. r.message_id .. " · " .. (r.sent_at or ""), "num")}
	if r.url and r.url:match("^https://t%.me/") then table.insert(lines, ui.text({ui.link(r.url, r.url, "link")})) end
	local summary = r.server_summary
	if summary then
		local counts = {}
		for name, count in pairs(summary.types or {}) do table.insert(counts, name .. ": " .. count) end
		table.sort(counts)
		table.insert(lines, text("Telegram · " .. table.concat(counts, "  ·  "), "muted"))
	end
	local labels = {match = "Проверенная структура совпала", different = "Отправлено с отличиями", unavailable = "Нет серверного дерева"}
	table.insert(lines, text(labels[diff.status] or labels.unavailable, diff.status == "match" and "success" or "warning"))
	for _, d in ipairs(diff.items or {}) do table.insert(lines, text(d.message or d.field, "warning")) end
	table.insert(lines, text(short(r.revision) .. " · " .. r.operation_id, "muted mono"))
	return box("tg-receipt", "receipt", lines)
end

local function history(s)
	local nodes = {button("Закрыть историю", "hide_history")}
	if s.history and #s.history == 0 then table.insert(nodes, text("Нет записей", "muted")) end
	for _, item in ipairs(s.history or {}) do
		local label = item.status .. " · " .. (item.project or "") .. " · " .. short(item.revision)
		local detail = item.receipt and receipt(item.receipt) or text(item.operation_id .. " · " .. (item.code or ""), "muted")
		table.insert(nodes, ui.node("section", { key = item.operation_id, head = label, collapsible = true, collapsed = true }, {detail}))
	end
	return box("tg-lint-panel", "history", nodes)
end

local function gate(s)
	local g = s.gate
	if not g then return nil end
	local stage, nodes, title = g.stage, {}, "ConfirmGate · Telegram"
	if stage == "success" then
		stage, title = "settled-ok", "Пост опубликован"
		table.insert(nodes, receipt(s.receipt))
	elseif stage == "error" then
		stage, title = "settled-err", s.pending and "Доставка не подтверждена" or "Публикация отклонена"
		table.insert(nodes, box("tg-gate-error-banner", "error", {text(s.notice, "error")}))
	else
		local p = s.post
		table.insert(nodes, box("tg-gate-hero", "target", {
			text(destination(g.destination), "strong"),
			box("tg-gate-badges", "badges", {ui.badge(p.format, "info"), ui.badge(p.meta.privacy, "muted"),
				ui.badge(g.silent and "Silent" or "Notify", g.silent and "muted" or "warning")}),
		}))
		table.insert(nodes, box("tg-gate-summary", "summary", {ui.kv({
			{"Файл", p.body_path:match("[^/]+$")}, {"Медиа", tostring(p.metrics.media_count)},
			{"Ревизия", short(g.revision)}, {"Маршрут", short(g.delivery_revision)}, {"Операция", g.operation_id},
		})}))
		if g.force_duplicate then table.insert(nodes, text("Эта версия уже отправлена. Подтверждаете ещё одну копию?", "warning strong")) end
		if stage == "sending" then
			table.insert(nodes, box("tg-gate-flight", "flight", {box("tg-gate-flux-bar", "flux", {}), ui.progress(nil, "Отправка…")}))
		else
			local armed = stage == "armed"
			table.insert(nodes, box("tg-gate-rail" .. (armed and " armed" or ""), "rail", {
				text(armed and "2/2 · Подтвердите" or "1/2 · Проверьте адрес", "strong"),
				button(armed and "Снять взвод" or "Взвести", (armed and "disarm=" or "arm=") .. g.operation_id),
			}))
			table.insert(nodes, box("tg-gate-footer", "footer", { button("Отмена", "cancel"),
				button(g.force_duplicate and "Отправить повторно" or "Опубликовать", "publish=" .. g.operation_id, not armed, armed) }))
		end
	end
	if stage == "settled-ok" or stage == "settled-err" then table.insert(nodes, button("Закрыть", "cancel")) end
	return ui.col({ui.node("overlay", {key = "confirm", role = "tg-confirm-gate", head = title, size = "md", modal = true}, {
		box("tg-gate " .. stage, "gate", nodes),
	})})
end

function M.view(s)
	s.copies = {}
	local nodes = {toolbar(s)}
	local p = s.post
	local status = "Сохранённая версия"
	if p then
		local m = p.metrics
		status = string.format("%s · %s · %s%d блоков · %d медиа · %d UTF-16", status, short(p.revision), m.estimated and "~" or "", m.blocks, m.media_count, m.source_utf16)
		table.insert(nodes, metadata(s, p))
	end
	if s.notice then table.insert(nodes, box("tg-error-box", "notice", {text(s.notice, "warning")})) end
	if s.pending then table.insert(nodes, text("Операция · " .. s.pending.operation_id, "num")) end
	if s.show_history then table.insert(nodes, history(s)) end
	if s.receipt and not s.show_history then
		if s.gate and s.gate.stage == "success" then
			table.insert(nodes, text("Опубликовано · сообщение #" .. s.receipt.message_id, "success"))
		else
			table.insert(nodes, receipt(s.receipt))
		end
	end
	if p then
		if s.show_lint or not p.ok or #p.diagnostics > 0 then table.insert(nodes, diagnostics(s, p)) end
		if s.media_error then table.insert(nodes, text(s.media_error, "error")) end
		table.insert(nodes, preview(s, p))
	end
	return {
		main = ui.col({box("tg-root " .. s.theme, "root", nodes)}),
		dock = ui.col({box("tg-dock", "dock", {text(s.busy and (s.busy .. "…") or status, "muted num")})}),
		layer = gate(s),
	}
end

return M
