--!nonstrict
-- PreparedPost v1 -> native surface. Document data never supplies UI actions.
local ui = tern.ui
local feedback = require("./feedback")
local M = {}
local marks = { bold = "strong", italic = "em", strike = "del", strikethrough = "del", code = "code", mark = "mark" }

local function textNode(class, text, key)
	return ui.el("div", { class = class, text = text, key = key })
end

local function safeLink(url)
	return type(url) == "string" and (url:match("^https?://") or url:match("^mailto:") or url:match("^tel:"))
end

local function runs(items, s)
	if type(items) == "string" then return { ui.span(items) } end
	local result = {}
	for _, run in ipairs(items or {}) do
		local styles = {}
		local text = run.text or ""
		local hidden = false
		for _, name in ipairs(run.marks or {}) do
			if marks[name] then table.insert(styles, marks[name])
			elseif name == "spoiler" and not s.reveal then hidden = true
			elseif name == "reference" or name == "time" then table.insert(styles, "accent")
			elseif name == "math" then table.insert(styles, "code") end
		end
		local style = table.concat(styles, " ")
		if hidden then
			table.insert(result, ui.span("[спойлер]", "muted mark"))
		elseif safeLink(run.href) then
			table.insert(result, ui.link(text, run.href, style .. " link"))
		else
			table.insert(result, ui.span(text, style))
		end
	end
	return result
end

local function caption(nodes, b, s)
	for _, field in ipairs({ "caption", "cite" }) do
		if b[field] and #b[field] > 0 then
			table.insert(nodes, ui.el("div", { class = "tg-caption tg-" .. field }, { ui.text(runs(b[field], s)) }))
		end
	end
end

local function figure(node, b, s)
	local children = { node }
	caption(children, b, s)
	return ui.el("figure", { class = "tg-figure" }, children)
end

local function image(s, b)
	local media = s.media[b.media_id]
	if b.spoiler and not s.reveal then return textNode("tg-caption", "Фото скрыто · Показать спойлеры") end
	if media and media.blob then
		return ui.node("image", { blob = media.blob, alt = b.alt or b.media_id, role = "tg-photo" })
	end
	if safeLink(b.url) then return ui.text({ui.link("Внешнее медиа · " .. b.url, b.url, "link")}) end
	return textNode("tg-missing", "Нет превью · " .. tostring(b.media_id or b.type))
end

local function gallery(s, b)
	local slides, ratio = {}, 0
	for _, child in ipairs(b.blocks or {}) do
		local media = s.media[child.media_id]
		if media and media.width and media.width > 0 and media.height then
			ratio = math.max(ratio, media.height / media.width)
		end
		table.insert(slides, image(s, child))
	end
	if #slides == 0 then return textNode("tg-missing", "Нет слайдов") end
	if b.type == "collage" then return figure(ui.el("div", { class = "tg-collage" }, slides), b, s) end
	local width = s.viewport == "mobile" and 342 or 576
	local height = math.clamp(math.floor(width * (ratio > 0 and ratio or 0.625) + 0.5), 120, 520)
	local group = s.by_block[b]
	local carousel = ui.node("carousel", { key = group and "slides_" .. group.group or "slides",
		variant = "arrows", h = height, loop = false, index = group and (s.slides[group.group] or 1) - 1 or 0 }, slides)
	return figure(ui.el("div", {class = "tg-slideshow"}, { carousel }), b, s)
end

local function renderTable(s, b)
	local head, body = {}, {}
	for i, row in ipairs(b.rows or {}) do
		local cells = {}
		local header = i == 1
		for _, cell in ipairs(row.cells or {}) do
			header = header and cell.header == true
			local align = (cell.align == "center" or cell.align == "right") and cell.align or "left"
			table.insert(cells, ui.el(cell.header and "th" or "td", {
				class = "tg-align-" .. align,
				attrs = { colspan = cell.colspan or 1, rowspan = cell.rowspan or 1 },
			}, { ui.text(runs(cell.runs, s)) }))
		end
		table.insert(header and head or body, ui.el("tr", {}, cells))
	end
	local groups = {}
	if #head > 0 then table.insert(groups, ui.el("thead", {}, head)) end
	table.insert(groups, ui.el("tbody", {}, body))
	return figure(ui.el("div", {class = "tg-table"}, { ui.el("table", {}, groups) }), b, s)
end

local function buttons(s, b)
	local children = {}
	for _, button in ipairs(b.buttons or {}) do
		local label = button.label or button.text or button.type
		local copy = button.text
		if button.type == "copy_text" and type(copy) == "string" and not s.block_copy then
			local id = tern.sha256(copy)
			s.copies[id] = copy
			table.insert(children, ui.button(label, {size = "sm", actions = { click = "copy=" .. id }}))
		elseif button.type == "url" and safeLink(button.url) then
			table.insert(children, ui.text({ui.link(label, button.url, "link")}))
		else
			table.insert(children, ui.button(label, {size = "sm", disabled = true, title = "Только в Telegram"}))
		end
	end
	return ui.el("div", { class = "tg-actions" }, children)
end

-- Tern's text runs have no baseline or underline token. Use inline elements
-- only where the native span vocabulary would lose the author's formatting.
local function prose(s, b)
	local content, plain = {}, {}
	local function flush()
		if #plain > 0 then table.insert(content, ui.text(runs(plain, s))); plain = {} end
	end
	for _, r in ipairs(b.runs or {}) do
		local flags = r.marks or {}
		local hidden = not s.reveal and table.find(flags, "spoiler")
		if not hidden and (table.find(flags, "sub") or table.find(flags, "sup") or table.find(flags, "underline")) then
			flush()
			local styles = {"tg-inline"}
			for _, name in ipairs(flags) do
				if name == "sub" or name == "sup" or name == "underline" or marks[name] then
					table.insert(styles, "tg-" .. name)
				end
			end
			table.insert(content, ui.el("span", { class = table.concat(styles, " "), text = r.text,
				href = safeLink(r.href) and r.href or nil }))
		elseif not hidden and (r.button or table.find(flags, "math")) then
			flush()
			if r.button then
				local btn = table.clone(r.button)
				btn.label = r.text
				table.insert(content, buttons(s, {buttons = {btn}}))
			else
				table.insert(content, ui.node("md", {text = "$" .. r.text .. "$", run = false}))
			end
		else
			table.insert(plain, r)
		end
	end
	flush()
	return ui.el(b.type == "footer" and "footer" or "div", {class = "tg-" .. b.type}, content)
end

local function block(s, b, key)
	local t = b.type
	if t == "heading" then
		return ui.el("h" .. tostring(math.clamp(b.level or 1, 1, 4)), {}, { ui.text(runs(b.runs, s)) })
	elseif t == "paragraph" or t == "footer" then
		return prose(s, b)
	elseif t == "pre" then return ui.code(b.text or "", b.language or "text")
	elseif t == "divider" or t == "hr" then return ui.el("hr", {})
	elseif t == "table" then return renderTable(s, b)
	elseif t == "details" then
		return ui.node("section", { key = "details", head = runs(b.summary or "Подробнее", s),
			collapsible = true, collapsed = not b.is_open }, M.blocks(s, b.blocks, key))
	elseif t == "blockquote" or t == "pullquote" then
		local children = M.blocks(s, b.blocks, key)
		if #children == 0 then table.insert(children, ui.text(runs(b.runs, s))) end
		caption(children, b, s)
		local quote = ui.el(t == "pullquote" and "aside" or "blockquote", {class = "tg-quote"}, children)
		if b.expandable then return ui.node("section", {head = "Цитата", collapsible = true, collapsed = true}, {quote}) end
		return quote
	elseif t == "list" then
		local children = {}
		for i, item in ipairs(b.items or {}) do
			local marker = b.ordered and tostring((b.start or 1) + i - 1) .. "." or "•"
			if item.checked ~= nil then marker = item.checked and "[x]" or "[ ]" end
			local content = M.blocks(s, item.blocks, key .. ":item" .. i)
			if #content == 0 then table.insert(content, ui.text(runs(item.runs, s))) end
			table.insert(children, ui.row({ui.text({ui.span(marker, "muted")}), ui.col(content)}))
		end
		return ui.col(children)
	elseif t == "photo" then return figure(image(s, b), b, s)
	elseif t == "slideshow" or t == "collage" then return gallery(s, b)
	elseif t == "document" then
		local media = s.media[b.media_id]
		local label = media and media.path:match("[^/]+$") or b.url or b.media_id or "Документ"
		local detail = media and string.format("%s · %.1f KiB", media.mime or "document", (media.size or 0) / 1024) or "Внешний документ"
		return figure(ui.el("div", {class = "tg-doc-chip"}, {ui.text({ui.span(label, "strong")}), ui.text({ui.span(detail, "muted")})}), b, s)
	elseif t == "buttons" then return buttons(s, b)
	elseif t == "math" or t == "markdown" then
		local text = t == "math" and ("$$\n" .. (b.expression or "") .. "\n$$") or b.text or ""
		return ui.node("md", { text = text, run = false, head = "hover" })
	end
	return textNode("tg-missing", (b.tag or t or "?") .. " · " .. (b.reason or "Нет нативного представления") .. "\n" .. (b.text or ""))
end

function M.blocks(s, blocks, parent)
	local nodes, counts = {}, {}
	for _, b in ipairs(blocks or {}) do
		local basis = b.key or (b.type .. ":" .. (b.media_id or tern.json.encode(b.summary or b.runs or b.text or b.blocks or b)))
		local id = tern.sha256(tostring(basis)):sub(1, 20)
		counts[id] = (counts[id] or 0) + 1
		local key = id .. "_" .. counts[id]
		local path = parent .. ":" .. key
		local css = "tg-block" .. (b.type == "details" and " tg-details" or "")
		if s.changed[b.key] then css = css .. " tg-seg-updated tg-wave-" .. s.wave end
		local children = {block(s, b, path)}
		local pin = feedback.pin(s, b)
		if pin then table.insert(children, pin) end
		table.insert(nodes, ui.el("div", {class = css, key = key}, children))
	end
	return nodes
end

return M
