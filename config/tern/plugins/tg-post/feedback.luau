--!nonstrict
-- References stay local. Neither a click nor a selection ever prompts an agent.
local M = {}
local labels = { heading = "Заголовок", paragraph = "Абзац", details = "Подробности", table = "Таблица",
	photo = "Фото", slideshow = "Слайдшоу", collage = "Коллаж", blockquote = "Цитата", pre = "Код",
	list = "Список", footer = "Подпись", document = "Документ", buttons = "Кнопки" }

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

-- A key/position is only meaningful within a revision. Across saves retain
-- marks only for unique, unchanged content (including referenced image bytes).
function M.index(s)
	local p = s.post
	s.block_copy, s.refs, s.by_block, s.slides = false, {}, {}, s.slides or {}
	for _, d in ipairs(p.diagnostics or {}) do
		if d.code == "SECRET_LEAK_DETECTED" or d.code == "PUBLIC_PRIVACY_LEAK" then s.block_copy = true end
	end
	if s.block_copy then s.marks, s.marking = {}, false; return end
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
			local ref = {id = id, label = label, fingerprint = fingerprint}
			s.refs[id], refs[i] = ref, ref
			if unique[fingerprint] == nil then unique[fingerprint] = ref else unique[fingerprint] = false end
		end
	end
	for i, mark in ipairs(s.marks) do
		local replacement = s.refs[mark.id] or unique[mark.fingerprint]
		if replacement then s.marks[i] = replacement else mark.stale = true end
	end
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
	if action == "clear" then s.marks = {}; return true end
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
