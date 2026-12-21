--!nonstrict
-- Pure Telegram Rich Message parser, frontmatter extractor, segmenter, and RPC linter.
-- Uses strictly valid Luau/Lua 5.1 string patterns (no PCRE alternation, {m,n}, or (...)?)

local utf16 = require("./utf16")

local M = {}

M.RICH_SOURCE_LIMIT = 32768
M.RICH_SOURCE_WARN = 28000
M.BLOCKS_WARN = 85
M.BLOCKS_LIMIT = 115
M.PHOTO_MAX_BYTES = 10 * 1024 * 1024
M.DOC_MAX_BYTES = 50 * 1024 * 1024

local function get_home(): string
	if tern and tern.getenv then
		local h = tern.getenv("HOME")
		if h and h ~= "" then
			return h
		end
	end
	return ""
end

function M.default_media_roots(): { string }
	local roots = { "/tmp" }
	local home = get_home()
	if home ~= "" then
		table.insert(roots, 1, home .. "/.gemini/antigravity-cli/brain")
		table.insert(roots, 1, home .. "/storage")
		table.insert(roots, 1, home .. "/dev")
	end
	return roots
end

local function trim(s: string): string
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function unquote(s: string): string
	local t = trim(s)
	if #t >= 2 then
		local first, last = t:sub(1, 1), t:sub(-1)
		if (first == '"' and last == '"') or (first == "'" and last == "'") then
			return t:sub(2, -2)
		end
	end
	return t
end

local function split_lines(text: string): { string }
	local out = {}
	local normalized = (text or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
	for line in (normalized .. "\n"):gmatch("(.-)\n") do
		table.insert(out, line)
	end
	if #out > 0 and out[#out] == "" then
		table.remove(out)
	end
	return out
end

local function match_code_fence(line: string): (string?, string?)
	local lead, delim, info = line:match("^( *)(```+)(.*)$")
	if delim and #lead <= 3 then
		return delim, info
	end
	lead, delim, info = line:match("^( *)(~~~+)(.*)$")
	if delim and #lead <= 3 then
		return delim, info
	end
	return nil, nil
end

local function strip_inline_code(line: string): string
	if not line:find("`", 1, true) then
		return line
	end
	local out = {}
	local pos = 1
	local in_code = false
	while true do
		local tick = line:find("`", pos, true)
		if not tick then
			if not in_code then
				table.insert(out, line:sub(pos))
			end
			break
		end
		if not in_code then
			table.insert(out, line:sub(pos, tick - 1))
		end
		in_code = not in_code
		pos = tick + 1
	end
	return table.concat(out, "")
end

function M.dirname(path: string): string
	local dir = path:match("^(.*)/[^/]+$")
	if not dir or dir == "" then
		return "."
	end
	return dir
end

function M.basename(path: string): string
	return path:match("([^/]+)$") or path
end

function M.resolve_path(base_dir: string, raw: string): string
	local p = trim(raw)
	if p == "" then
		return ""
	end
	if p:sub(1, 2) == "~/" then
		local home = get_home()
		if home ~= "" then
			p = home .. p:sub(2)
		end
	elseif p:sub(1, 1) ~= "/" then
		if base_dir == "/" then
			p = "/" .. p
		elseif base_dir ~= "" and base_dir ~= "." then
			p = base_dir .. "/" .. p
		end
	end
	local parts = {}
	local is_abs = p:sub(1, 1) == "/"
	for seg in p:gmatch("[^/]+") do
		if seg == "." then
			-- skip
		elseif seg == ".." then
			if #parts > 0 and parts[#parts] ~= ".." then
				table.remove(parts)
			elseif not is_abs then
				table.insert(parts, "..")
			end
		else
			table.insert(parts, seg)
		end
	end
	return (is_abs and "/" or "") .. table.concat(parts, "/")
end

function M.within_roots(path: string, roots: { string }?): boolean
	local list = roots or M.default_media_roots()
	for _, root in list do
		local clean = root:gsub("/+$", "")
		if path == clean or path:sub(1, #clean + 1) == clean .. "/" then
			return true
		end
	end
	return false
end

function M.mime_for(path: string): string
	local lower = path:lower()
	if lower:match("%.png$") then
		return "image/png"
	elseif lower:match("%.jpe?g$") then
		return "image/jpeg"
	elseif lower:match("%.webp$") then
		return "image/webp"
	elseif lower:match("%.gif$") then
		return "image/gif"
	elseif lower:match("%.svg$") then
		return "image/svg+xml"
	end
	return "application/octet-stream"
end

function M.parse_frontmatter(raw: string, path: string?): ({ [string]: any }, string, number)
	local meta: { [string]: any } = {
		project = "posts",
		format = (path and path:lower():match("%.html?$")) and "html" or "markdown",
		silent = true,
		create_topic = false,
		topic_title = nil,
		title = nil,
		media = {},
		documents = {},
	}
	local normalized = (raw or ""):gsub("\r\n", "\n"):gsub("\r", "\n")
	if normalized:sub(1, 4) ~= "---\n" then
		return meta, normalized, 0
	end
	local lines = split_lines(normalized)
	local close_idx: number? = nil
	for i = 2, #lines do
		if lines[i] == "---" or lines[i] == "..." then
			close_idx = i
			break
		end
	end
	if not close_idx then
		return meta, normalized, 0
	end

	local section: string? = nil
	for i = 2, close_idx - 1 do
		local line = lines[i]
		local stripped = trim(line)
		if stripped == "" or stripped:sub(1, 1) == "#" then
			continue
		end
		local indent = #(line:match("^(%s*)") or "")
		if indent >= 2 and section then
			local item = stripped:gsub("^%-%s+", "")
			local k, v = item:match("^([A-Za-z0-9_%-]+)%s*:%s*(.*)$")
			if k and v and v ~= "" then
				local val = unquote(v:gsub("%s+#.*$", ""))
				if section == "media" or section == "photos" or section == "tg_media" then
					meta.media[k] = val
				elseif section == "documents" or section == "docs" then
					meta.documents[k] = val
				end
			end
		else
			section = nil
			local k, v = stripped:match("^([A-Za-z0-9_%-]+)%s*:%s*(.*)$")
			if k then
				local val_raw = trim((v or ""):gsub("%s+#.*$", ""))
				if val_raw == "" then
					section = k:lower()
				else
					local val = unquote(val_raw)
					local kl = k:lower()
					if kl == "project" then
						meta.project = val
					elseif kl == "format" then
						local fl = val:lower()
						if fl == "html" or fl == "rich-html" then
							meta.format = "html"
						else
							meta.format = "markdown"
						end
					elseif kl == "topic_title" then
						meta.topic_title = val
					elseif kl == "title" then
						meta.title = val
					elseif kl == "silent" then
						meta.silent = (val:lower() ~= "false" and val ~= "0")
					elseif kl == "create_topic" then
						meta.create_topic = (val:lower() == "true" or val == "1")
					end
				end
			end
		end
	end

	local body_lines = {}
	for i = close_idx + 1, #lines do
		table.insert(body_lines, lines[i])
	end
	local body = table.concat(body_lines, "\n")
	body = body:gsub("^\n+", "")
	return meta, body, close_idx
end

function M.merge_sidecar_media(meta: { [string]: any }, decoded: any)
	if type(decoded) ~= "table" then
		return
	end
	if #decoded > 0 then
		for _, item in decoded do
			if type(item) == "table" and type(item.id) == "string" and type(item.path) == "string" then
				local kind = tostring(item.type or "photo"):lower()
				if kind == "document" then
					if not meta.documents[item.id] then
						meta.documents[item.id] = item.path
					end
				else
					if not meta.media[item.id] then
						meta.media[item.id] = item.path
					end
				end
			end
		end
	else
		for k, v in pairs(decoded) do
			if type(k) == "string" and type(v) == "string" then
				if not meta.media[k] then
					meta.media[k] = v
				end
			elseif k == "media" and type(v) == "table" then
				for id, p in pairs(v) do
					if type(id) == "string" and type(p) == "string" and not meta.media[id] then
						meta.media[id] = p
					end
				end
			elseif k == "documents" and type(v) == "table" then
				for id, p in pairs(v) do
					if type(id) == "string" and type(p) == "string" and not meta.documents[id] then
						meta.documents[id] = p
					end
				end
			end
		end
	end
end

local function parse_tg_url(target: string): (string?, string?)
	local kind, id = target:match("^tg://(%a+)%?id=([A-Za-z0-9_%-]+)$")
	if kind == "photo" or kind == "document" or kind == "video" or kind == "audio" then
		return kind, id
	end
	return nil, nil
end

local function is_https(target: string): boolean
	return target:lower():match("^https://[^%s<>]+$") ~= nil
end

local function strip_html_tags(s: string): string
	return trim((s:gsub("<[^>]+>", "")))
end

local function extract_attr(tag: string, name: string): string?
	local v = tag:match(name .. '%s*=%s*"([^"]*)"')
	if v then
		return v
	end
	v = tag:match(name .. "%s*=%s*'([^']*)'")
	if v then
		return v
	end
	return tag:match(name .. "%s*=%s*([^%s>]+)")
end

local function parse_slideshow_items(inner: string): { { kind: string, id: string?, target: string, alt: string } }
	local items = {}
	for tag in inner:gmatch("<[Ii][Mm][Gg][^>]*>") do
		local src = extract_attr(tag, "src") or ""
		local alt = extract_attr(tag, "alt") or extract_attr(tag, "title") or ""
		if src ~= "" then
			local kind, id = parse_tg_url(src)
			table.insert(items, {
				kind = kind or (is_https(src) and "https" or "invalid"),
				id = id,
				target = src,
				alt = alt,
			})
		end
	end
	if #items == 0 then
		for alt, target in inner:gmatch("!%[([^%]]*)%]%(([^%)\r\n]+)%)") do
			local clean = trim(target):match("^<?([^%s>]+)>?") or ""
			local kind, id = parse_tg_url(clean)
			table.insert(items, {
				kind = kind or (is_https(clean) and "https" or "invalid"),
				id = id,
				target = clean,
				alt = trim(alt),
			})
		end
	end
	return items
end

function M.rich_html_to_preview_md(html: string): string
	local s = html
	s = s:gsub("<[Hh]1[^>]*>(.-)</[Hh]1>", "\n# %1\n")
	s = s:gsub("<[Hh]2[^>]*>(.-)</[Hh]2>", "\n## %1\n")
	s = s:gsub("<[Hh]3[^>]*>(.-)</[Hh]3>", "\n### %1\n")
	s = s:gsub("<[Hh]4[^>]*>(.-)</[Hh]4>", "\n#### %1\n")
	s = s:gsub("<[Bb][Rr]%s*/?>", "  \n")
	s = s:gsub("<[Hh][Rr]%s*/?>", "\n---\n")
	s = s:gsub("<[Pp][^>]*>(.-)</[Pp]>", "\n%1\n")
	s = s:gsub("<[Ss][Tt][Rr][Oo][Nn][Gg][^>]*>(.-)</[Ss][Tt][Rr][Oo][Nn][Gg]>", "**%1**")
	s = s:gsub("<[Bb]>(.-)</[Bb]>", "**%1**")
	s = s:gsub("<[Ee][Mm][^>]*>(.-)</[Ee][Mm]>", "*%1*")
	s = s:gsub("<[Ii]>(.-)</[Ii]>", "*%1*")
	s = s:gsub("<[Ss]>(.-)</[Ss]>", "~~%1~~")
	s = s:gsub("<[Dd][Ee][Ll][^>]*>(.-)</[Dd][Ee][Ll]>", "~~%1~~")
	s = s:gsub("<[Bb][Ll][Oo][Cc][Kk][Qq][Uu][Oo][Tt][Ee][^>]*>(.-)</[Bb][Ll][Oo][Cc][Kk][Qq][Uu][Oo][Tt][Ee]>", function(inner)
		local out = {}
		for _, ln in split_lines(trim(inner)) do
			table.insert(out, "> " .. ln)
		end
		return "\n" .. table.concat(out, "\n") .. "\n"
	end)
	s = s:gsub('<[Aa]%s+[^>]*href="([^"]+)"[^>]*>(.-)</[Aa]>', "[%2](%1)")
	s = s:gsub("<[Pp][Rr][Ee][^>]*><[Cc][Oo][Dd][Ee][^>]*>(.-)</[Cc][Oo][Dd][Ee]></[Pp][Rr][Ee]>", "\n```\n%1\n```\n")
	s = s:gsub("<[Cc][Oo][Dd][Ee][^>]*>(.-)</[Cc][Oo][Dd][Ee]>", "`%1`")
	s = s:gsub("<[Ll][Ii][^>]*>(.-)</[Ll][Ii]>", "- %1\n")
	s = s:gsub("</?[UuOo][Ll][^>]*>", "\n")
	s = s:gsub("<[Tt][Gg]%-spoiler>(.-)</[Tt][Gg]%-spoiler>", "||%1||")
	s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&amp;", "&")
	return s
end

local function segment_lines(lines: { string }, start_i: number, end_i: number, format: string): { any }
	local segments = {}
	local md_buf = {}

	local function flush_md()
		if #md_buf == 0 then
			return
		end
		local text = table.concat(md_buf, "\n")
		md_buf = {}
		if trim(text) ~= "" then
			if format == "html" then
				text = M.rich_html_to_preview_md(text)
			end
			table.insert(segments, { kind = "md", text = text })
		end
	end

	local i = start_i
	while i <= end_i do
		local line = lines[i]
		local stripped = trim(line)

		local fence_delim, fence_info = match_code_fence(line)
		if fence_delim then
			local fence_char = fence_delim:sub(1, 1)
			local fence_len = #fence_delim
			local lang = trim(fence_info or ""):lower()
			local close_j = end_i
			local found_close = false
			for j = i + 1, end_i do
				local c_delim, c_info = match_code_fence(lines[j])
				if c_delim and c_delim:sub(1, 1) == fence_char and #c_delim >= fence_len and trim(c_info or "") == "" then
					close_j = j
					found_close = true
					break
				end
			end
			if lang == "mermaid" then
				flush_md()
				local code_lines = {}
				local body_end = found_close and (close_j - 1) or end_i
				for k = i + 1, body_end do
					table.insert(code_lines, lines[k])
				end
				table.insert(segments, { kind = "mermaid_warn", code = table.concat(code_lines, "\n") })
			else
				for k = i, close_j do
					table.insert(md_buf, lines[k])
				end
			end
			i = close_j + 1
			continue
		end

		local stripped_low = stripped:lower()
		if stripped_low:match("^<tg%-slideshow") then
			flush_md()
			local block_lines = { line }
			local close_j = i
			if not stripped_low:find("</tg%-slideshow>", 1) then
				for j = i + 1, end_i do
					table.insert(block_lines, lines[j])
					close_j = j
					if lines[j]:lower():find("</tg%-slideshow>", 1) then
						break
					end
				end
			end
			local inner = table.concat(block_lines, "\n")
			table.insert(segments, {
				kind = "slideshow",
				items = parse_slideshow_items(inner),
			})
			i = close_j + 1
			continue
		end

		local details_attrs = stripped_low:match("^<details([^>]*)>")
		if details_attrs ~= nil and (details_attrs == "" or details_attrs:sub(1, 1):match("%s") ~= nil) then
			flush_md()
			local is_open = details_attrs:find("open", 1, true) ~= nil
			local depth = 1
			local close_j = end_i
			for j = i + 1, end_i do
				local low = strip_inline_code(lines[j]):lower()
				for _ in low:gmatch("<details[%s>]") do
					depth += 1
				end
				for _ in low:gmatch("</details%s*>") do
					depth -= 1
				end
				if depth <= 0 then
					close_j = j
					break
				end
			end
			local summary = "Подробнее"
			local inner_start = i + 1
			local inner_end = close_j - 1
			local inline_sum = line:match("<[Ss][Uu][Mm][Mm][Aa][Rr][Yy][^>]*>(.-)</[Ss][Uu][Mm][Mm][Aa][Rr][Yy]>")
			if inline_sum then
				summary = strip_html_tags(inline_sum)
			elseif inner_start <= inner_end then
				local s_line = lines[inner_start]
				local m_sum = s_line:match("<[Ss][Uu][Mm][Mm][Aa][Rr][Yy][^>]*>(.-)</[Ss][Uu][Mm][Mm][Aa][Rr][Yy]>")
				if m_sum then
					summary = strip_html_tags(m_sum)
					inner_start += 1
				end
			end
			local children = {}
			if inner_start <= inner_end then
				children = segment_lines(lines, inner_start, inner_end, format)
			end
			table.insert(segments, {
				kind = "details",
				summary = summary ~= "" and summary or "Подробнее",
				open = is_open,
				children = children,
			})
			i = close_j + 1
			continue
		end

		local alt, target = stripped:match("^!%[([^%]]*)%]%(([^%)\r\n]+)%)$")
		if alt and target then
			local clean = trim(target):match("^<?([^%s>]+)>?") or ""
			local kind, id = parse_tg_url(clean)
			flush_md()
			if kind == "document" then
				table.insert(segments, { kind = "document", id = id, target = clean, alt = trim(alt) })
			else
				table.insert(segments, {
					kind = "image",
					id = id,
					target = clean,
					alt = trim(alt),
					url_kind = kind or (is_https(clean) and "https" or "invalid"),
				})
			end
			i += 1
			continue
		end

		if stripped:match("^<[Ii][Mm][Gg]%s+[^>]+>$") then
			local src = extract_attr(stripped, "src") or ""
			local ialt = extract_attr(stripped, "alt") or extract_attr(stripped, "title") or ""
			if src ~= "" then
				local kind, id = parse_tg_url(src)
				flush_md()
				table.insert(segments, {
					kind = "image",
					id = id,
					target = src,
					alt = ialt,
					url_kind = kind or (is_https(src) and "https" or "invalid"),
				})
				i += 1
				continue
			end
		end

		local dlabel, dtarget = stripped:match("^%[([^%]]+)%]%((tg://document%?id=[A-Za-z0-9_%-]+)%)$")
		if dlabel and dtarget then
			local _, did = parse_tg_url(dtarget)
			flush_md()
			table.insert(segments, { kind = "document", id = did, target = dtarget, alt = trim(dlabel) })
			i += 1
			continue
		end

		table.insert(md_buf, line)
		i += 1
	end

	flush_md()
	return segments
end

function M.segment(body: string, format: string?): { any }
	local lines = split_lines(body or "")
	return segment_lines(lines, 1, #lines, format or "markdown")
end

function M.lint(body: string, meta: { [string]: any }, opts: {
	base_dir: string?,
	file_stat: ((path: string) -> (boolean, number?))?,
	media_roots: { string }?,
}?): {
	rich_size: number,
	blocks: number,
	errors: { string },
	warnings: { string },
	infos: { string },
	referenced_photos: { [string]: boolean },
	referenced_docs: { [string]: boolean },
	resolved_media: { [string]: { path: string, exists: boolean, size: number?, in_roots: boolean, kind: string } },
	first_screen_chars: number,
}
	local options = opts or {}
	local base_dir = options.base_dir or "."
	local media_roots = options.media_roots or M.default_media_roots()
	local file_stat = options.file_stat

	local errors = {}
	local warnings = {}
	local infos = {}
	local referenced_photos: { [string]: boolean } = {}
	local referenced_docs: { [string]: boolean } = {}
	local resolved_media = {}

	local rsize = utf16.len(body or "")
	if trim(body or "") == "" then
		table.insert(errors, "Пустой документ: Telegram отклонит пустой Rich Message.")
	elseif rsize > M.RICH_SOURCE_LIMIT then
		table.insert(
			errors,
			string.format("Превышен лимит Telegram Rich Message: %d / %d UTF-16.", rsize, M.RICH_SOURCE_LIMIT)
		)
	elseif rsize > M.RICH_SOURCE_WARN then
		table.insert(
			warnings,
			string.format("Близко к лимиту Rich Message: %d / %d UTF-16.", rsize, M.RICH_SOURCE_LIMIT)
		)
	end

	local function check_declared(tbl: { [string]: string }, kind: string)
		local max_bytes = kind == "photo" and M.PHOTO_MAX_BYTES or M.DOC_MAX_BYTES
		for id, raw_path in pairs(tbl or {}) do
			if not id:match("^[A-Za-z0-9_%-]+$") or #id > 64 then
				table.insert(errors, "Некорректный media id: `" .. tostring(id) .. "` (допустимо [A-Za-z0-9_-]{1,64}).")
			end
			local full = M.resolve_path(base_dir, raw_path)
			local exists, size = true, nil
			if file_stat then
				exists, size = file_stat(full)
			end
			local in_roots = M.within_roots(full, media_roots)
			resolved_media[id] = {
				path = full,
				exists = exists,
				size = size,
				in_roots = in_roots,
				kind = kind,
			}
			if not exists then
				table.insert(errors, "Файл media `" .. id .. "` не найден: " .. full)
			else
				if size ~= nil and size <= 0 then
					table.insert(errors, "Файл media `" .. id .. "` пустой: " .. full)
				elseif size ~= nil and size > max_bytes then
					table.insert(
						errors,
						string.format("Файл media `%s` превышает лимит %d МБ.", id, math.floor(max_bytes / (1024 * 1024)))
					)
				end
				if not in_roots then
					table.insert(errors, "Путь media `" .. id .. "` вне publish_media_roots: " .. full)
				end
			end
		end
	end
	check_declared(meta.media, "photo")
	check_declared(meta.documents, "document")

	local lines = split_lines(body or "")
	local fence_char: string? = nil
	local fence_len = 0
	local details_depth = 0
	local blocks = 0
	local in_para = false
	local in_table = false
	local slideshow_open = false
	local slideshow_count = 0
	local mermaid_count = 0

	for idx, line in lines do
		local stripped = trim(line)
		local fdelim, finfo = match_code_fence(line)

		if fence_char then
			if fdelim and fdelim:sub(1, 1) == fence_char and #fdelim >= fence_len and trim(finfo or "") == "" then
				fence_char = nil
				fence_len = 0
			end
			continue
		end

		if fdelim then
			fence_char = fdelim:sub(1, 1)
			fence_len = #fdelim
			in_para = false
			in_table = false
			blocks += 1
			if trim(finfo or ""):lower() == "mermaid" then
				mermaid_count += 1
			end
			continue
		end

		local clean_line = strip_inline_code(line)
		local low = clean_line:lower()

		for _ in low:gmatch("<details[%s>]") do
			details_depth += 1
			blocks += 1
		end
		for _ in low:gmatch("</details%s*>") do
			details_depth -= 1
			if details_depth < 0 then
				table.insert(errors, string.format("Лишний закрывающий </details> на строке %d.", idx))
				details_depth = 0
			end
		end

		if low:find("<tg%-slideshow", 1) then
			slideshow_open = true
			slideshow_count = 0
			blocks += 1
		end
		if slideshow_open then
			for _ in low:gmatch("<img[%s>]") do
				slideshow_count += 1
			end
			for _ in clean_line:gmatch("!%[[^%]]*%]%(") do
				slideshow_count += 1
			end
			if low:find("</tg%-slideshow>", 1) then
				if slideshow_count < 2 then
					table.insert(
						warnings,
						string.format("<tg-slideshow> на строке %d содержит %d слайд(ов) — для карусели нужно ≥ 2.", idx, slideshow_count)
					)
				end
				slideshow_open = false
			end
		end

		for _, target in clean_line:gmatch("!%[([^%]]*)%]%(([^%)\r\n]+)%)") do
			local clean = trim(target):match("^<?([^%s>]+)>?") or ""
			local kind, id = parse_tg_url(clean)
			if kind == "photo" and id then
				referenced_photos[id] = true
				if not meta.media[id] then
					table.insert(errors, "Ссылка tg://photo?id=" .. id .. " не объявлена в media (строка " .. tostring(idx) .. ").")
				end
			elseif kind == "document" and id then
				referenced_docs[id] = true
				if not meta.documents[id] then
					table.insert(errors, "Ссылка tg://document?id=" .. id .. " не объявлена в documents (строка " .. tostring(idx) .. ").")
				end
			elseif not is_https(clean) then
				table.insert(
					errors,
					string.format(
						"Локальная/невалидная картинка `%s` (строка %d) → Telegram вернёт RICH_MESSAGE_PHOTO_URL_INVALID. Замени на tg://photo?id=... и объяви в frontmatter.",
						clean,
						idx
					)
				)
			end
		end
		for tag in clean_line:gmatch("<[Ii][Mm][Gg][^>]*>") do
			local src = extract_attr(tag, "src") or ""
			local kind, id = parse_tg_url(src)
			if kind == "photo" and id then
				referenced_photos[id] = true
				if not meta.media[id] then
					table.insert(errors, "Ссылка tg://photo?id=" .. id .. " не объявлена в media (строка " .. tostring(idx) .. ").")
				end
			elseif src ~= "" and not is_https(src) then
				table.insert(
					errors,
					string.format("Невалидный <img src=%q> (строка %d) — нужен tg://photo?id=... или https://.", src, idx)
				)
			end
		end
		for did in clean_line:gmatch("tg://document%?id=([A-Za-z0-9_%-]+)") do
			referenced_docs[did] = true
			if not meta.documents[did] then
				table.insert(errors, "Ссылка tg://document?id=" .. did .. " не объявлена в documents (строка " .. tostring(idx) .. ").")
			end
		end

		if stripped == "" then
			in_para = false
			in_table = false
		elseif stripped:match("^#+%s") then
			blocks += 1
			in_para = false
			in_table = false
		elseif stripped:match("^%-%-%-+$") or stripped:match("^%*%*%*+$") then
			blocks += 1
			in_para = false
			in_table = false
		elseif stripped:match("^|.*|$") then
			if not in_table then
				blocks += 1
				in_table = true
			end
			in_para = false
		elseif stripped:match("^[-*+]%s") or stripped:match("^%d+%.%s") then
			blocks += 1
			in_para = false
			in_table = false
		elseif stripped:match("^>") then
			if not in_para then
				blocks += 1
				in_para = true
			end
		elseif not stripped:match("^</?details") and not stripped:match("^</?summary") and not stripped:match("^</?tg%-slideshow") then
			if not in_para then
				blocks += 1
				in_para = true
			end
			in_table = false
		end
	end

	if fence_char then
		table.insert(errors, "Незакрытый code fence (``` или ~~~).")
	end
	if details_depth > 0 then
		table.insert(errors, string.format("Не закрыто %d блок(ов) <details>.", details_depth))
	end
	if slideshow_open then
		table.insert(errors, "Незакрытый блок <tg-slideshow>.")
	end
	if mermaid_count > 0 then
		table.insert(
			warnings,
			string.format(
				"Найдено %d Mermaid-блок(ов): Telegram Rich Message НЕ рендерит Mermaid как схему (покажет сырой код). Отрендери в PNG и вставь через tg://photo?id=...",
				mermaid_count
			)
		)
	end
	if blocks > M.BLOCKS_LIMIT then
		table.insert(
			errors,
			string.format("Очень много блоков (~%d > %d): высок риск RICH_MESSAGE_BLOCKS_TOO_MANY. Сверни детали в <details> или сократи списки.", blocks, M.BLOCKS_LIMIT)
		)
	elseif blocks >= M.BLOCKS_WARN then
		table.insert(
			warnings,
			string.format("Много блоков (~%d): приближаемся к лимиту RICH_MESSAGE_BLOCKS_TOO_MANY.", blocks)
		)
	end

	for id, _ in pairs(meta.media or {}) do
		if not referenced_photos[id] then
			table.insert(infos, "Медиа `" .. id .. "` объявлено в frontmatter, но не вставлено в текст.")
		end
	end
	for id, _ in pairs(meta.documents or {}) do
		if not referenced_docs[id] then
			table.insert(infos, "Документ `" .. id .. "` объявлен в frontmatter, но не вставлено в текст.")
		end
	end

	local lead_chars = 0
	for _, line in lines do
		local st = trim(line)
		if st == "---" or st:match("^##%s") then
			break
		end
		lead_chars += utf16.len(line) + 1
		if lead_chars >= 900 then
			break
		end
	end

	return {
		rich_size = rsize,
		blocks = blocks,
		errors = errors,
		warnings = warnings,
		infos = infos,
		referenced_photos = referenced_photos,
		referenced_docs = referenced_docs,
		resolved_media = resolved_media,
		first_screen_chars = lead_chars,
	}
end

return M
