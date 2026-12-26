--!nonstrict
-- References stay local. Neither a click nor a selection ever prompts an agent.
-- Explicit Enter / Отправить formats a structured edit instruction for outbox delivery.
local M = {}

local MAX_DRAFT_BYTES = 8000
local MAX_UNDO = 64

local labels = { heading = "Заголовок", paragraph = "Абзац", details = "Подробности", table = "Таблица",
	photo = "Фото", slideshow = "Слайдшоу", collage = "Коллаж", blockquote = "Цитата", pre = "Код",
	list = "Список", footer = "Подпись", document = "Документ", buttons = "Кнопки" }

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function brief(text)
	text = (text or ""):gsub("%s+", " ")
	local cut = utf8.offset(text, 73)
	return cut and cut <= #text and (text:sub(1, cut - 1) .. "…") or text
end

local function quote(b)
	local parts = {}
	local runs = b.runs or b.summary or b.caption or {}
	if type(runs) == "string" then return brief(runs) end
	for _, r in ipairs(runs) do
		if not table.find(r.marks or {}, "spoiler") then table.insert(parts, r.text or "") end
	end
	return brief(#parts > 0 and table.concat(parts) or b.text)
end

-- UTF-16 helpers matching Tern's wire offsets (`editor` cursor / `edit` events).
function M.utf16_len(text)
	if type(text) ~= "string" or text == "" then return 0 end
	local units = 0
	for _, cp in utf8.codes(text) do
		units += (cp > 0xFFFF) and 2 or 1
	end
	return units
end

local function utf16_to_byte(text, target)
	if target <= 0 or text == "" then return 1 end
	local units = 0
	for pos, cp in utf8.codes(text) do
		if units >= target then return pos end
		units += (cp > 0xFFFF) and 2 or 1
	end
	return #text + 1
end

local function prev_char16(text, cursor)
	if cursor <= 0 or text == "" then return 0 end
	local prev, units = 0, 0
	for _, cp in utf8.codes(text) do
		local w = (cp > 0xFFFF) and 2 or 1
		if units + w >= cursor then return units end
		prev = units
		units += w
	end
	return prev
end

local function next_char16(text, cursor)
	if text == "" then return 0 end
	local units = 0
	for _, cp in utf8.codes(text) do
		local w = (cp > 0xFFFF) and 2 or 1
		units += w
		if units > cursor then return units end
	end
	return units
end

function M.splice16(text, from16, to16, insert)
	text = type(text) == "string" and text or ""
	insert = type(insert) == "string" and insert or ""
	local total = M.utf16_len(text)
	local a = math.clamp(math.floor(from16 or 0), 0, total)
	local b = math.clamp(math.floor(to16 or a), a, total)
	local b_from = utf16_to_byte(text, a)
	local b_to = utf16_to_byte(text, b)
	local result = text:sub(1, b_from - 1) .. insert .. text:sub(b_to)
	if #result > MAX_DRAFT_BYTES then
		return text, a
	end
	return result, a + M.utf16_len(insert)
end

function M.push_undo(s)
	s.draft_undo = s.draft_undo or {}
	table.insert(s.draft_undo, { text = s.draft or "", cursor = s.draft_cursor or 0 })
	if #s.draft_undo > MAX_UNDO then
		table.remove(s.draft_undo, 1)
	end
end

function M.undo(s)
	local stack = s.draft_undo
	if type(stack) ~= "table" or #stack == 0 then return false end
	local snap = table.remove(stack)
	s.draft = snap.text or ""
	s.draft_cursor = math.clamp(snap.cursor or 0, 0, M.utf16_len(s.draft))
	return true
end

function M.append_voice(s, spoken)
	local clean = trim(spoken)
	if clean == "" then return false end
	M.push_undo(s)
	local draft = s.draft or ""
	local total = M.utf16_len(draft)
	local cursor = math.clamp(s.draft_cursor or total, 0, total)
	local b_pos = utf16_to_byte(draft, cursor)
	local before = draft:sub(1, b_pos - 1)
	local after = draft:sub(b_pos)
	local prefix = (before ~= "" and not before:match("[%s\n]$")) and " " or ""
	local suffix = (after ~= "" and not after:match("^[%s\n.,!?;:]")) and " " or ""
	local next_text, next_cursor = M.splice16(draft, cursor, cursor, prefix .. clean .. suffix)
	s.draft = next_text
	s.draft_cursor = next_cursor
	return true
end

function M.apply_edit(s, ev)
	if type(ev.from) ~= "number" or type(ev.to) ~= "number" or type(ev.text) ~= "string" then
		return false
	end
	local current = s.draft or ""
	local current_len = M.utf16_len(current)
	if type(ev.len) == "number" and ev.len ~= current_len then
		return false
	end
	if ev.from ~= ev.to or ev.text ~= "" then
		M.push_undo(s)
	end
	local updated, auto_cursor = M.splice16(current, ev.from, ev.to, ev.text)
	s.draft = updated
	local max_cursor = M.utf16_len(updated)
	s.draft_cursor = type(ev.cursor) == "number" and math.clamp(ev.cursor, 0, max_cursor) or auto_cursor
	return true
end

function M.has_stale(s)
	for _, mark in ipairs(s.marks or {}) do
		if mark.stale then return true end
	end
	return false
end

function M.composer_open(s)
	return s.post ~= nil and s.marking == true and #(s.marks or {}) > 0 and not s.block_copy
end

function M.handle_key(s, key)
	local name = (key.name or ""):lower()
	local draft = s.draft or ""
	local total = M.utf16_len(draft)
	local cursor = math.clamp(s.draft_cursor or total, 0, total)
	s.draft_cursor = cursor

	if (name == "enter" or name == "return") and key.shift then
		M.push_undo(s)
		s.draft, s.draft_cursor = M.splice16(draft, cursor, cursor, "\n")
		return "edited"
	elseif (name == "enter" or name == "return") and not key.ctrl and not key.alt and not key.meta then
		return "submit"
	elseif name == "backspace" then
		if cursor > 0 then
			local prev = prev_char16(draft, cursor)
			M.push_undo(s)
			s.draft, s.draft_cursor = M.splice16(draft, prev, cursor, "")
		end
		return "edited"
	elseif name == "delete" then
		if cursor < total then
			local nxt = next_char16(draft, cursor)
			M.push_undo(s)
			s.draft, s.draft_cursor = M.splice16(draft, cursor, nxt, "")
		end
		return "edited"
	elseif name == "left" and not key.ctrl and not key.meta then
		s.draft_cursor = prev_char16(draft, cursor)
		return "edited"
	elseif name == "right" and not key.ctrl and not key.meta then
		s.draft_cursor = next_char16(draft, cursor)
		return "edited"
	elseif name == "home" then
		s.draft_cursor = 0
		return "edited"
	elseif name == "end" then
		s.draft_cursor = total
		return "edited"
	elseif name == "z" and (key.ctrl or key.meta) and not key.alt then
		M.undo(s)
		return "edited"
	end

	local raw = key.text
	if (not raw or raw == "") and name == "space" and not key.ctrl and not key.alt and not key.meta then
		raw = " "
	end
	if type(raw) == "string" and raw ~= "" and (name == "paste" or (not key.ctrl and not key.alt and not key.meta)) then
		local clean = raw:gsub("\r\n", "\n"):gsub("\r", "\n")
		M.push_undo(s)
		s.draft, s.draft_cursor = M.splice16(draft, cursor, cursor, clean)
		return "edited"
	end

	-- Suppress all single-letter panel shortcuts while inline composer is active.
	return "consumed"
end

-- A key/position is only meaningful within a revision. Across saves retain
-- marks only for unique, unchanged content (including referenced image bytes).
function M.index(s)
	local p = s.post
	s.block_copy, s.refs, s.by_block, s.slides = false, {}, {}, s.slides or {}
	for _, d in ipairs(p.diagnostics or {}) do
		if d.code == "SECRET_LEAK_DETECTED" or d.code == "PUBLIC_PRIVACY_LEAK" then s.block_copy = true end
	end
	if s.block_copy then s.marks, s.marking, s.draft, s.draft_cursor = {}, false, "", 0; return end
	local files, unique = {}, {}
	for _, m in ipairs(p.media or {}) do files[m.id] = m end
	for n, b in ipairs(p.blocks) do
		local group = tern.sha256(b.key or tostring(n)):sub(1, 16)
		local refs = {group = group}
		s.by_block[b] = refs
		local gallery = b.type == "slideshow"
		for i, part in ipairs(gallery and b.blocks or {b}) do
			local media = files[part.media_id]
			local line = (part.source or b.source or {}).line
			local label = gallery and ("Слайд " .. i .. "/" .. #b.blocks) or labels[b.type] or "Фрагмент"
			local excerpt = quote(part)
			if media then label ..= " · " .. ((media.path or ""):match("[^/]+$") or part.media_id) end
			if excerpt ~= "" then label ..= " «" .. excerpt .. "»" end
			if b.section and b.section ~= p.title and b.type ~= "heading" then label = "Раздел «" .. brief(b.section) .. "» · " .. label end
			label ..= " · " .. p.body_path:match("[^/]+$") .. (line and (":" .. line) or (" · блок " .. n))
			local body = table.clone(part)
			body.source, body.key = nil, nil
			local fingerprint = tern.sha256(tern.json.encode(body) .. (b.section or "") .. (media and media.sha256 or ""))
			local id = tern.sha256(tostring(p.revision) .. ":" .. n .. ":" .. i):sub(1, 20)
			local ref = {id = id, label = label, fingerprint = fingerprint, line = line}
			s.refs[id], refs[i] = ref, ref
			if unique[fingerprint] == nil then unique[fingerprint] = ref else unique[fingerprint] = false end
		end
	end
	for i, mark in ipairs(s.marks) do
		local replacement = s.refs[mark.id] or unique[mark.fingerprint]
		if replacement then s.marks[i] = replacement else mark.stale = true end
	end
end

function M.format_prompt(s)
	local p = s.post
	local note = trim(s.draft)
	if not p or #(s.marks or {}) == 0 or note == "" then return nil end
	local header = p.series and ("Пост " .. p.series.index .. "/" .. p.series.total) or "Пост"
	if p.title and p.title ~= "" then header ..= " · «" .. brief(p.title) .. "»" end
	local lines = {
		"Правка Telegram-поста из Living Stage (tg-post): " .. header,
		"- Манифест: " .. tostring(p.source_path or s.path or ""),
	}
	if p.body_path and p.body_path ~= p.source_path then
		table.insert(lines, "- HTML/файл: " .. tostring(p.body_path))
	end
	if p.revision then
		table.insert(lines, "- Ревизия: " .. tostring(p.revision))
	end
	table.insert(lines, "- Выбранные блоки:")
	for i, item in ipairs(s.marks) do
		table.insert(lines, "  " .. i .. ". " .. item.label)
	end
	table.insert(lines, "")
	table.insert(lines, "Инструкция владельца:")
	table.insert(lines, note)
	table.insert(lines, "")
	table.insert(lines, "Отредактируй только затронутые блоки и сохрани файл (Living Stage обновится автоматически). Не публикуй пост без отдельного подтверждения.")
	return table.concat(lines, "\n")
end

function M.pin(s, b)
	local group = s.by_block[b]
	if not group then return nil end
	local ref = group[s.slides[group.group] or 1] or group[1]
	if not ref then return nil end
	local index = table.find(s.marks, ref)
	local title = s.marking and (index and "Снять отметку" or "Отметить для агента") or "Скопировать наводку агенту"
	return tern.ui.el("div", {class = "tg-pin" .. (index and " selected" or ""), key = "pin"}, {
		tern.ui.button(index and tostring(index) or "", {icon = not index and (s.marking and "plus" or "copy") or nil,
			variant = "quiet", size = "sm", title = title, disabled = s.loading, actions = {click = "pin=" .. ref.id}}),
	})
end

function M.handle(s, cx, action, id)
	if s.block_copy then return false end
	if action == "mark" then s.marking, s.pocket = true, nil; return true end
	if action == "clear" then
		s.marks, s.draft, s.draft_cursor, s.draft_undo = {}, "", 0, {}
		return true
	end
	local ref = s.refs[id]
	if action == "pin" and ref and s.marking then
		local i = table.find(s.marks, ref)
		if i then table.remove(s.marks, i) else table.insert(s.marks, ref) end
		return true
	end
	if action ~= "collect" and not (action == "pin" and ref) then return false end
	local p = s.post
	local header = p.series and ("Пост " .. p.series.index .. "/" .. p.series.total) or "Пост"
	if p.title then header ..= " · «" .. brief(p.title) .. "»" end
	local lines = {header}
	for i, item in ipairs(ref and {ref} or s.marks) do
		if item.stale then cx:toast("warning", "Выберите изменённые фрагменты заново"); return true end
		table.insert(lines, (ref and "" or (i .. ". ")) .. item.label)
	end
	local note = not ref and trim(s.draft) or ""
	if note ~= "" then
		table.insert(lines, "")
		table.insert(lines, note)
	end
	if #lines > 1 then
		cx:copy(table.concat(lines, "\n"))
		local copied = {message = ref and "Наводка скопирована" or "Подборка скопирована"}
		s.copied = copied
		tern.timer(1600, function()
			if s.copied == copied then s.copied = nil; cx:render() end
		end)
	end
	return true
end

return M
