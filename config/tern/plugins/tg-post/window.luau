--!nonstrict
local BLOCK_KIND = "tg-post.preview"

local function local_host(cx, name)
	for _, host in cx.hosts:list() do
		if host.name == name or tostring(host.id) == tostring(name) then
			return host.kind == "local"
		end
	end
	return false
end

local function home_dir(): string
	return tern.getenv("HOME") or "/tmp"
end

local function is_tg_post_file(path: string)
	local lower = path:lower()
	return lower:match("%.tg%.md$") or lower:match("%.tg%.html$") or lower:match("%.tg%.json$")
end

local function is_post_candidate(path: string): boolean
	local lower = path:lower()
	return lower:match("%.md$") ~= nil or lower:match("%.markdown$") ~= nil
		or lower:match("%.html$") ~= nil or lower:match("%.json$") ~= nil
end

local function legacy_manifest(path)
	if not path:match("/post%d*%.json$") then return false end
	local ok, doc = pcall(function()
		return tern.json.decode(tern.fs.read(path, 32768))
	end)
	if not ok or type(doc) ~= "table" or type(doc.file) ~= "string" then return false end
	local file = doc.file:lower()
	if not (file:match("%.html$") or file:match("%.md$") or file:match("%.markdown$")) then return false end
	if doc.schema ~= nil then return doc.schema == "tg-post/v1" end
	return type(doc.project) == "string" and doc.project:find("%S") ~= nil
		and (type(doc.media) == "table" or doc.format == "html" or doc.format == "markdown")
end

local function resolve_rel(cwd: string, raw: string): string
	local trimmed = (raw:gsub("^%s+", ""):gsub("%s+$", ""))
	if trimmed:sub(1, 1) == "/" then
		return trimmed
	end
	if trimmed:sub(1, 2) == "~/" then
		return home_dir() .. trimmed:sub(2)
	end
	return cwd .. "/" .. trimmed
end

local function open_preview(cx, path: string, how: string?)
	local pane = cx:new_block(BLOCK_KIND, { path }, how or "beside", { focus = true })
	if not pane then
		cx:toast("error", "Telegram Post block is not ready on this host")
		return
	end
	cx.layout:focus(pane)
end

tern.route.open(function(req, cx)
	if type(req.path) ~= "string" or not local_host(cx, req.host) then return nil end
	if not is_tg_post_file(req.path) and not legacy_manifest(req.path) then return nil end
	if not tern.fs.exists(req.path) then return nil end
	return { block = BLOCK_KIND, args = { req.path } }
end)

-- The URL never specifies a filesystem path. Only an explicit host action can
-- mint a short-lived, single-use location for its own pane.
tern.route.link(function(link, cx)
	if not link.url:match("^tg%-post%-source:") then return nil end
	local handled = { handled = true }
	local pane = link.pane and cx.session:pane(link.pane)
	if not pane or pane.block ~= BLOCK_KIND then return handled end
	local slot = "source:" .. tostring(link.pane)
	local intent = tern.kv.get(slot)
	if not intent or link.url ~= "tg-post-source://" .. intent.token then return handled end
	tern.kv.set(slot, nil)
	if math.abs(os.time() - intent.at) > 10 then return handled end
	for _, host in cx.hosts:list() do
		if host.kind == "local" and table.find(host.panes, link.pane) then
			local path = intent.path
			if path:sub(1, 1) == "/" and is_post_candidate(path) and tern.fs.exists(path) then
				cx.docs:open(path, { how = "beside", line = intent.line })
			end
			break
		end
	end
	return handled
end)

local function collect_candidates(dir: string): { any }
	local items = {}
	if not dir or dir == "" or not tern.fs.exists(dir) then
		return items
	end
	local ok, entries = pcall(tern.fs.list, dir)
	if not ok or type(entries) ~= "table" then
		return items
	end
	for _, name in entries do
		if is_post_candidate(name) and (not name:lower():match("%.json$") or is_tg_post_file(name)
			or name:match("^post%d*%.json$")) then
			table.insert(items, {
				label = name,
				detail = is_tg_post_file(name) and "Telegram post" or "Markdown/HTML",
				icon = is_tg_post_file(name) and "newspaper" or "markdown",
				path = dir .. "/" .. name,
			})
		end
	end
	table.sort(items, function(a, b)
		local at = is_tg_post_file(a.label) ~= nil
		local bt = is_tg_post_file(b.label) ~= nil
		if at ~= bt then
			return at
		end
		return a.label < b.label
	end)
	return items
end

tern.command({
	id = "preview",
	title = "Telegram Post: Preview file",
	icon = "newspaper",
	run = function(cx)
		local focused = cx.session:focused()
		local pane = focused and cx.session:pane(focused)
		local cwd = (pane and pane.cwd and pane.cwd ~= "") and pane.cwd or home_dir()

		if pane and pane.kind == "file" and type(pane.path) == "string" and is_post_candidate(pane.path) then
			open_preview(cx, pane.path, "beside")
			return
		end

		local items = collect_candidates(cwd)
		table.insert(items, {
			label = "Enter path manually…",
			detail = cwd,
			icon = "folder-open",
			manual = true,
		})

		cx:pick({
			items = items,
			placeholder = "Telegram Post · JSON manifest, Markdown or HTML",
			icon = "newspaper",
			action = "preview",
		}):next(function(choice, _, next_cx)
			if not choice then
				return
			end
			if choice.manual then
				next_cx:prompt({
					value = cwd .. "/",
					placeholder = "/abs/path/to/post.tg.md",
					icon = "newspaper",
					action = "open",
				}):next(function(input, _, final_cx)
					if not input or input == "" then
						return
					end
					local abs = resolve_rel(cwd, input)
					if not is_post_candidate(abs) or not tern.fs.exists(abs) then
						final_cx:toast("error", "Choose an existing JSON, Markdown or HTML file", abs)
						return
					end
					open_preview(final_cx, abs, "beside")
				end)
			elseif type(choice.path) == "string" then
				open_preview(next_cx, choice.path, "beside")
			end
		end)
	end,
})

tern.command({
	id = "new",
	title = "Telegram Post: New draft (.tg.md)",
	icon = "file-plus",
	run = function(cx)
		local focused = cx.session:focused()
		local pane = focused and cx.session:pane(focused)
		local cwd = (pane and pane.cwd and pane.cwd ~= "") and pane.cwd or home_dir()
		cx:prompt({
			value = cwd .. "/post.tg.md",
			placeholder = "Path for new .tg.md draft",
			icon = "file-plus",
			action = "create",
		}):next(function(input, _, next_cx)
			if not input or input == "" then
				return
			end
			local abs = resolve_rel(cwd, input)
			if not tern.fs.exists(abs) then
				local template = [[---
project: posts
format: markdown
silent: true
media:
  # cover: ./cover.png
---

Заголовок или живое вступление — это первое, что увидят на экране телефона.

- **Тезис 1** — коротко и по делу
- **Тезис 2** — без технического мусора на первом экране

<details>
<summary>Подробности под катом</summary>

Детали, код, таблицы.

</details>
]]
				local ok, err = pcall(tern.fs.write, abs, template)
				if not ok then
					next_cx:toast("error", "Cannot create draft", tostring(err))
					return
				end
			end
			open_preview(next_cx, abs, "beside")
		end)
	end,
})

tern.files.button({
	id = "tg-preview",
	title = "Preview as Telegram Rich Post",
	icon = "newspaper",
	run = function(files, cx)
		local target = files.selection and files.selection[1]
		if not target or target == "" then
			cx:toast("info", "Select a JSON manifest, Markdown or HTML file first")
			return
		end
		if not local_host(cx, files.host) or not is_post_candidate(target) then
			cx:toast("info", "Choose a local JSON manifest, Markdown or HTML file", target)
			return
		end
		open_preview(cx, target, "beside")
	end,
})
