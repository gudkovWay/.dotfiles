--!nonstrict
-- Window half for Telegram Post Preview (`tg-post`).
-- Provides:
--   1. `tern.route.open` for `*.tg.md` / `*.tg.html` (especially via `tern open --split right`)
--   2. Palette commands to preview any `.md`/`.html` post or create a new draft with frontmatter
--   3. Files pane header button to preview the selected Markdown/HTML post beside the Files pane

local BLOCK_KIND = "tg-post.preview"

local function home_dir(): string
	return tern.getenv("HOME") or "/tmp"
end

local function is_tg_post_file(path: string): boolean
	local lower = path:lower()
	return lower:match("%.tg%.md$") ~= nil or lower:match("%.tg%.html$") ~= nil
end

local function is_post_candidate(path: string): boolean
	local lower = path:lower()
	return lower:match("%.md$") ~= nil or lower:match("%.markdown$") ~= nil or lower:match("%.html$") ~= nil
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

tern.route.open(function(req, _cx)
	if type(req.path) ~= "string" then
		return nil
	end
	if not is_tg_post_file(req.path) then
		return nil
	end
	if not tern.fs.exists(req.path) then
		return nil
	end
	return {
		block = BLOCK_KIND,
		args = { req.path },
		how = req.how,
	}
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
		if is_post_candidate(name) then
			table.insert(items, {
				label = name,
				detail = is_tg_post_file(name) and "Telegram post" or "Markdown/HTML",
				icon = is_tg_post_file(name) and "newspaper" or "markdown",
				path = dir .. "/" .. name,
			})
		end
	end
	table.sort(items, function(a, b)
		local at = is_tg_post_file(a.label)
		local bt = is_tg_post_file(b.label)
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
			placeholder = "Choose a Markdown/HTML file to preview as Telegram Rich Post",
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
					if not tern.fs.exists(abs) then
						final_cx:toast("error", "File not found", abs)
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
			cx:toast("info", "Select a .md or .html file in Files first")
			return
		end
		if not is_post_candidate(target) then
			cx:toast("info", "Telegram Post Preview supports .md / .html files", target)
			return
		end
		open_preview(cx, target, "beside")
	end,
})
