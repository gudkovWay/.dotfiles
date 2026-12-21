--!nonstrict
-- Telegram Rich Message (RPC) live preview, validator, quick raw editor, and publish runner (v0.2).

local ui = tern.ui
local parser = require("./parser")
local utf16 = require("./utf16")

local POLL_MS = 650
local DIFF_FLASH_MS = 1550
local THEME_WIPE_MS = 560
local MAX_FILE_BYTES = 512 * 1024
local MAX_IMAGE_BYTES = 10 * 1024 * 1024

local function is_alive(pane: number): boolean
	for _, info in tern.pane.list() do
		if info.pane == pane then
			return true
		end
	end
	return false
end

local function format_bytes(n: number?): string
	if not n then
		return ""
	end
	if n < 1024 then
		return tostring(n) .. " B"
	elseif n < 1024 * 1024 then
		return string.format("%.1f KiB", n / 1024)
	end
	return string.format("%.2f MiB", n / (1024 * 1024))
end

local function format_int(n: number): string
	local s = tostring(math.floor(n or 0))
	local out = s:reverse():gsub("(%d%d%d)", "%1 "):reverse()
	return (out:gsub("^ ", ""))
end

local function file_stat_via_fs(path: string): (boolean, number?)
	if not tern.fs.exists(path) then
		return false, nil
	end
	local ok, bytes = pcall(tern.fs.read, path, MAX_IMAGE_BYTES + 1)
	if not ok then
		-- File exists (possibly > 10 MiB document)
		return true, nil
	end
	return true, #bytes
end

local function load_sidecar_if_any(file_path: string): any
	local candidates = { file_path .. ".media.json" }
	local lower = file_path:lower()
	for _, ext in { ".tg.md", ".tg.html", ".md", ".html" } do
		if lower:sub(-#ext) == ext then
			table.insert(candidates, file_path:sub(1, #file_path - #ext) .. ".media.json")
			break
		end
	end
	for _, cand in candidates do
		if tern.fs.exists(cand) then
			local ok, raw = pcall(tern.fs.read, cand, 256 * 1024)
			if ok then
				local dok, data = pcall(tern.json.decode, raw)
				if dok and type(data) == "table" then
					return data, cand
				end
			end
		end
	end
	return nil, nil
end

local function segment_sig(seg: any): string
	if type(seg) ~= "table" then
		return ""
	end
	local kind = tostring(seg.kind or "")
	if kind == "md" then
		return "md:" .. tern.sha256(tostring(seg.text or ""))
	elseif kind == "image" then
		return "img:"
			.. tostring(seg.url_kind or "")
			.. ":"
			.. tostring(seg.id or "")
			.. ":"
			.. tostring(seg.target or "")
			.. ":"
			.. tostring(seg.alt or "")
	elseif kind == "document" then
		return "doc:" .. tostring(seg.id or "") .. ":" .. tostring(seg.target or "") .. ":" .. tostring(seg.alt or "")
	elseif kind == "mermaid_warn" then
		return "mmd:" .. tern.sha256(tostring(seg.code or ""))
	elseif kind == "slideshow" then
		local parts = { "ss" }
		for _, item in seg.items or {} do
			table.insert(
				parts,
				tostring(item.kind or "")
					.. ":"
					.. tostring(item.id or "")
					.. ":"
					.. tostring(item.target or "")
					.. ":"
					.. tostring(item.alt or "")
			)
		end
		return table.concat(parts, "|")
	elseif kind == "details" then
		local parts = { "det", tostring(seg.summary or ""), tostring(seg.open == true) }
		for _, child in seg.children or {} do
			table.insert(parts, segment_sig(child))
		end
		return "det:" .. tern.sha256(table.concat(parts, "\n"))
	end
	return kind
end

local function collect_segment_sigs(segments: { any }, prefix: string, out: { [string]: string })
	for idx, seg in segments do
		local k = prefix .. "." .. tostring(idx)
		out[k] = segment_sig(seg)
		if type(seg) == "table" and seg.kind == "details" and type(seg.children) == "table" then
			collect_segment_sigs(seg.children, k .. ".c", out)
		end
	end
end

local function trigger_theme_wipe(state, cx)
	state.theme_epoch = (state.theme_epoch or 0) + 1
	state.theme_wiping = true
	local epoch = state.theme_epoch
	if cx and cx.pane then
		tern.timer(THEME_WIPE_MS, function()
			if not is_alive(cx.pane) then
				return
			end
			if state.theme_epoch == epoch then
				state.theme_wiping = false
				cx:render()
			end
		end)
	end
end

local function set_theme(state, cx, target: string)
	if state.theme == target then
		return
	end
	state.theme = target
	trigger_theme_wipe(state, cx)
end

local function recompute(state, cx: any?, track_diff: boolean?)
	local prev_sigs = state.segment_sigs
	local base_dir = state.path ~= "" and parser.dirname(state.path) or "."
	local meta, body = parser.parse_frontmatter(state.raw or "", state.path)
	local sidecar_data, sidecar_path = load_sidecar_if_any(state.path)
	if sidecar_data then
		parser.merge_sidecar_media(meta, sidecar_data)
	end
	state.meta = meta
	state.sidecar_path = sidecar_path
	state.body = body
	state.segments = parser.segment(body, meta.format)
	state.lint = parser.lint(body, meta, {
		base_dir = base_dir,
		file_stat = file_stat_via_fs,
	})

	local next_sigs: { [string]: string } = {}
	collect_segment_sigs(state.segments or {}, "seg", next_sigs)
	state.segment_sigs = next_sigs

	if track_diff and type(prev_sigs) == "table" then
		local changed: { [string]: boolean } = {}
		local changed_n = 0
		for k, sig in pairs(next_sigs) do
			if prev_sigs[k] ~= sig then
				changed[k] = true
				changed_n += 1
			end
		end
		if changed_n > 0 then
			state.diff_epoch = (state.diff_epoch or 0) + 1
			state.changed_keys = changed
			local epoch = state.diff_epoch
			if cx and cx.pane then
				tern.timer(DIFF_FLASH_MS, function()
					if not is_alive(cx.pane) then
						return
					end
					if state.diff_epoch == epoch then
						state.changed_keys = {}
						cx:render()
					end
				end)
			end
		end
	end
end

local function load_from_disk(state, force: boolean?, cx: any?, track_diff: boolean?): boolean
	if not state.path or state.path == "" then
		state.error = "Не указан файл поста. Открой через `tern open post.tg.md` или палитру «Telegram Post: Preview file…»."
		return false
	end
	if not tern.fs.exists(state.path) then
		state.error = "Файл не найден: " .. state.path
		return false
	end
	local ok, raw = pcall(tern.fs.read, state.path, MAX_FILE_BYTES)
	if not ok then
		state.error = "Не удалось прочитать файл (или > 512 KiB): " .. state.path
		return false
	end
	local digest = tern.sha256(raw)
	-- Also track sidecar hash if present
	local sidecar_sig = ""
	local _, spath = load_sidecar_if_any(state.path)
	if spath then
		local sok, sraw = pcall(tern.fs.read, spath, 256 * 1024)
		if sok then
			sidecar_sig = tern.sha256(sraw)
		end
	end
	local combined = digest .. ":" .. sidecar_sig
	if not force and combined == state.disk_sig then
		return false
	end
	local had_loaded = state.disk_sig ~= ""
	state.error = nil
	state.disk_sig = combined
	state.raw = raw
	state.saved_raw = raw
	state.dirty = false
	state.last_loaded = os.date("%H:%M:%S")
	recompute(state, cx, (track_diff ~= false) and had_loaded)
	return true
end

local function save_raw_to_disk(state, cx: any?): boolean
	if not state.path or state.path == "" then
		return false
	end
	local ok, err = pcall(tern.fs.write, state.path, state.raw or "")
	if not ok then
		state.status = "Ошибка сохранения: " .. tostring(err)
		return false
	end
	state.saved_raw = state.raw
	state.dirty = false
	state.disk_sig = tern.sha256(state.raw or "") .. ":"
	state.status = "Сохранено " .. os.date("%H:%M:%S")
	recompute(state, cx, true)
	return true
end

local function ensure_blob(state, cx, abs_path: string): (string?, string?)
	if not tern.fs.exists(abs_path) then
		return nil, "файл не найден: " .. abs_path
	end
	local ok, bytes = pcall(tern.fs.read, abs_path, MAX_IMAGE_BYTES)
	if not ok then
		return nil, "не удалось прочитать (> 10 MiB?): " .. abs_path
	end
	local key = abs_path .. ":" .. tern.sha256(bytes)
	if state.blobs[key] then
		return state.blobs[key], nil
	end
	local mime = parser.mime_for(abs_path)
	local bok, blob_id = pcall(function()
		return cx:blob(bytes, mime)
	end)
	if not bok or not blob_id then
		return nil, "ошибка загрузки blob: " .. tostring(blob_id)
	end
	state.blobs[key] = blob_id
	return blob_id, nil
end

local function seg_updated_class(state, key: string): string
	if state.changed_keys and state.changed_keys[key] then
		return ((state.diff_epoch or 0) % 2 == 0) and " tg-seg-updated tg-wave-a" or " tg-seg-updated tg-wave-b"
	end
	return ""
end

local function build_image_node(state, cx, item, key_prefix: string, extra_cls: string?)
	local suffix = extra_cls or ""
	local base_dir = state.path ~= "" and parser.dirname(state.path) or "."
	if item.url_kind == "photo" or item.kind == "photo" then
		local id = item.id or ""
		local raw_path = state.meta and state.meta.media and state.meta.media[id]
		if not raw_path then
			return ui.el("div", { class = "tg-missing" .. suffix, key = key_prefix }, {
				ui.text({
					ui.span("⚠ Нет media id ", "error bold"),
					ui.span(id, "code"),
					ui.span(" в frontmatter или .media.json", "muted"),
				}),
			})
		end
		local abs_path = parser.resolve_path(base_dir, raw_path)
		local blob_id, err = ensure_blob(state, cx, abs_path)
		if not blob_id then
			return ui.el("div", { class = "tg-missing" .. suffix, key = key_prefix }, {
				ui.text({
					ui.span("⚠ ", "error bold"),
					ui.span(err or "ошибка картинки", "error"),
				}),
			})
		end
		local caption = (item.alt and item.alt ~= "") and item.alt or (id .. " · " .. parser.basename(abs_path))
		return ui.el("figure", { class = "tg-figure" .. suffix, key = key_prefix }, {
			ui.node("image", {
				key = key_prefix .. ".img",
				blob = blob_id,
				alt = caption,
				title = caption,
				role = "tg-photo",
			}),
			ui.el("div", { class = "tg-caption", text = caption }),
		})
	elseif item.url_kind == "https" or item.kind == "https" then
		return ui.el("div", { class = "tg-remote-img" .. suffix, key = key_prefix }, {
			ui.text({
				ui.span("🌐 Внешнее фото: ", "info"),
				ui.link(item.alt ~= "" and item.alt or item.target, item.target, "link"),
			}),
		})
	else
		return ui.el("div", { class = "tg-missing" .. suffix, key = key_prefix }, {
			ui.text({
				ui.span("✖ Невалидный URL фото: ", "error bold"),
				ui.span(item.target or "", "code"),
				ui.span(" (Telegram вернёт RICH_MESSAGE_PHOTO_URL_INVALID)", "muted"),
			}),
		})
	end
end

local function build_document_node(state, item, key_prefix: string, extra_cls: string?)
	local suffix = extra_cls or ""
	local base_dir = state.path ~= "" and parser.dirname(state.path) or "."
	local id = item.id or ""
	local raw_path = state.meta and state.meta.documents and state.meta.documents[id]
	if not raw_path then
		return ui.el("div", { class = "tg-missing" .. suffix, key = key_prefix }, {
			ui.text({
				ui.span("⚠ Нет document id ", "error bold"),
				ui.span(id, "code"),
				ui.span(" в frontmatter `documents:`", "muted"),
			}),
		})
	end
	local abs_path = parser.resolve_path(base_dir, raw_path)
	local info = state.lint and state.lint.resolved_media and state.lint.resolved_media[id]
	local size_txt = info and format_bytes(info.size) or ""
	local label = (item.alt and item.alt ~= "") and item.alt or parser.basename(abs_path)
	return ui.el("div", { class = "tg-doc-chip" .. suffix, key = key_prefix }, {
		ui.text({
			ui.span("📄 ", "accent"),
			ui.span(label, "bold"),
			ui.span(size_txt ~= "" and ("  ·  " .. size_txt) or "", "muted"),
		}),
	})
end

local function render_segments(state, cx, segments: { any }, prefix: string): { any }
	local nodes = {}
	local base_dir = state.path ~= "" and parser.dirname(state.path) or "."
	for idx, seg in segments do
		local k = prefix .. "." .. tostring(idx)
		local upd = seg_updated_class(state, k)
		if seg.kind == "md" then
			table.insert(
				nodes,
				ui.el("div", { class = "tg-md-chunk" .. upd, key = k }, {
					ui.node("md", {
						key = k .. ".md",
						text = seg.text,
						cwd = base_dir,
						run = false,
						head = "hover",
					}),
				})
			)
		elseif seg.kind == "image" then
			table.insert(nodes, build_image_node(state, cx, seg, k, upd))
		elseif seg.kind == "document" then
			table.insert(nodes, build_document_node(state, seg, k, upd))
		elseif seg.kind == "slideshow" then
			local slides = {}
			for s_i, s_item in seg.items or {} do
				local sk = k .. ".s" .. tostring(s_i)
				if s_item.kind == "photo" and s_item.id then
					local raw_path = state.meta and state.meta.media and state.meta.media[s_item.id]
					local abs_path = raw_path and parser.resolve_path(base_dir, raw_path) or nil
					local blob_id = abs_path and ensure_blob(state, cx, abs_path) or nil
					if blob_id then
						local cap = (s_item.alt and s_item.alt ~= "") and s_item.alt or s_item.id
						table.insert(
							slides,
							ui.node("image", {
								key = sk,
								blob = blob_id,
								alt = cap,
								title = cap,
							})
						)
					else
						table.insert(slides, build_image_node(state, cx, s_item, sk, ""))
					end
				else
					table.insert(slides, build_image_node(state, cx, s_item, sk, ""))
				end
			end
			if #slides > 0 then
				table.insert(
					nodes,
					ui.el("div", { class = "tg-slideshow" .. upd, key = k }, {
						ui.node("carousel", {
							key = k .. ".car",
							variant = "arrows",
							h = state.viewport == "mobile" and 230 or 320,
							loop = false,
						}, slides),
					})
				)
			else
				table.insert(
					nodes,
					ui.el("div", { class = "tg-missing" .. upd, key = k }, {
						ui.text({ ui.span("⚠ Пустой блок <tg-slideshow>", "warning") }),
					})
				)
			end
		elseif seg.kind == "details" then
			local child_nodes = render_segments(state, cx, seg.children or {}, k .. ".c")
			table.insert(
				nodes,
				ui.el("div", { class = "tg-details" .. upd, key = k }, {
					ui.node("section", {
						key = k .. ".sec",
						head = seg.summary,
						collapsible = true,
						collapsed = not seg.open,
					}, child_nodes),
				})
			)
		elseif seg.kind == "mermaid_warn" then
			table.insert(
				nodes,
				ui.el("div", { class = "tg-mermaid-warn" .. upd, key = k }, {
					ui.el("div", { class = "tg-mermaid-banner" }, {
						ui.text({
							ui.span("⚠ Mermaid не рендерится в Telegram Rich Message", "warning bold"),
							ui.span(" — покажется сырым кодом; отрендери в PNG и вставь tg://photo?id=...", "muted"),
						}),
					}),
					ui.code(seg.code or "", "text"),
				})
			)
		end
	end
	return nodes
end

local function run_publish(state, cx, send: boolean)
	if state.publishing then
		return
	end
	if state.dirty then
		if not save_raw_to_disk(state, cx) then
			cx:render()
			return
		end
	end
	state.publishing = true
	if send then
		state.confirm_send = true
		state.confirm_stage = "sending"
		state.confirm_error = nil
		state.last_sent = nil
	end
	state.publish_log = send and "Отправляю в Telegram через remote-ai-manage…" or "Проверяю dry-run через remote-ai-manage…"
	state.publish_tone = "info"
	cx:render()

	local script = tern.plugin.dir .. "/scripts/publish_bridge.py"
	local argv = { "python3", script, "--file", state.path, send and "--send" or "--dry-run" }
	tern.process.run(argv, { timeout_ms = 185000 }, function(res)
		if not is_alive(cx.pane) then
			return
		end
		state.publishing = false
		local parsed = nil
		if res.stdout and res.stdout ~= "" then
			local ok, data = pcall(tern.json.decode, res.stdout)
			if ok and type(data) == "table" then
				parsed = data
			end
		end
		if res.status == 0 and parsed and parsed.ok then
			local resp = parsed.response
			if send then
				local url = type(resp) == "table" and resp.url or nil
				local msg_id = type(resp) == "table" and resp.message_id or nil
				local proj = type(resp) == "table" and resp.project or (state.meta and state.meta.project) or "posts"
				state.publish_tone = "success"
				state.publish_log = "Отправлено в Telegram"
					.. (msg_id and (" · msg #" .. tostring(msg_id)) or "")
					.. (url and (" · " .. tostring(url)) or "")
				state.confirm_stage = "success"
				state.confirm_error = nil
				state.last_sent = {
					message_id = msg_id,
					url = url,
					project = tostring(proj),
					time = os.date("%H:%M:%S"),
				}
				cx:toast("success", "Пост опубликован в Telegram", url or state.publish_log)
			else
				local chars = type(resp) == "table" and resp.characters or "?"
				local mcnt = type(resp) == "table" and resp.media_count or 0
				local proj = type(resp) == "table" and resp.project or (state.meta and state.meta.project) or "posts"
				state.publish_tone = "success"
				state.publish_log = string.format("Dry-run OK · project=%s · %s chars · media=%s", tostring(proj), tostring(chars), tostring(mcnt))
				cx:toast("info", "Dry-run OK", state.publish_log)
			end
		else
			local err = (parsed and parsed.error) or (res.stderr ~= "" and res.stderr) or (res.stdout ~= "" and res.stdout) or "unknown error"
			state.publish_tone = "error"
			state.publish_log = (send and "Ошибка отправки: " or "Dry-run ошибка: ") .. tostring(err)
			if send then
				state.confirm_stage = "error"
				state.confirm_error = tostring(err)
			end
			cx:toast("error", send and "Ошибка отправки" or "Dry-run не прошёл", tostring(err))
		end
		cx:render()
	end)
end

local function build_toolbar(state)
	local lint = state.lint or { errors = {}, warnings = {}, infos = {}, rich_size = 0, blocks = 0 }
	local err_n = #lint.errors
	local warn_n = #lint.warnings
	local lint_label = err_n > 0 and ("✖ " .. tostring(err_n) .. " err" .. (warn_n > 0 and (" · " .. tostring(warn_n) .. "w") or ""))
		or (warn_n > 0 and ("⚠ " .. tostring(warn_n) .. " warn") or "✓ RPC OK")
	local lint_variant = err_n > 0 and "danger" or (warn_n > 0 and "default" or "quiet")

	-- Group 1: Mode / Edit (inline Save + Editor when editing)
	local mode_children = {
		ui.button(state.mode == "preview" and "Edit" or "Preview", {
			key = "btn_mode",
			size = "sm",
			icon = state.mode == "preview" and "edit" or "eye",
			variant = state.mode == "edit" and "primary" or "quiet",
			actions = { click = "toggle_mode" },
			title = "Переключить Превью / Редактор исходника (e)",
		}),
	}
	if state.mode == "edit" then
		table.insert(
			mode_children,
			ui.el("div", { class = "tg-fold-tray tg-edit-tray", key = "edit_tray" }, {
				ui.button(state.dirty and "Save *" or "Saved", {
					key = "btn_save",
					size = "sm",
					icon = "save",
					variant = state.dirty and "primary" or "quiet",
					disabled = not state.dirty,
					actions = { click = "save" },
					title = "Сохранить файл (Ctrl+S)",
				}),
				ui.button("Editor", {
					key = "btn_open_ext",
					size = "sm",
					variant = "quiet",
					disabled = state.path == "",
					actions = { click = "open_external" },
					title = "Открыть исходник во внешнем редакторе",
				}),
				ui.button("", {
					key = "btn_reload_edit",
					size = "sm",
					icon = "refresh",
					variant = "quiet",
					actions = { click = "reload" },
					title = "Перечитать файл с диска (r)",
				}),
			})
		)
	end

	local capsule_children = {
		ui.el("div", { class = "tg-cap-group tg-cap-mode", key = "grp_mode" }, mode_children),
	}

	-- Group 2: InlineFoldDock [View] pocket (preview mode)
	if state.mode == "preview" then
		table.insert(capsule_children, ui.el("div", { class = "tg-cap-sep", key = "sep_1" }))
		if state.view_open then
			table.insert(
				capsule_children,
				ui.el("div", { class = "tg-fold-tray tg-view-tray", key = "view_tray" }, {
					ui.button("×", {
						key = "btn_view_close",
						size = "sm",
						variant = "quiet",
						actions = { click = "toggle_view_pocket" },
						title = "Свернуть панель вида (Esc)",
					}),
					ui.button("390", {
						key = "btn_vp_390",
						size = "sm",
						variant = state.viewport == "mobile" and "default" or "quiet",
						on = state.viewport == "mobile",
						actions = { click = "set_vp_mobile" },
						title = "Ширина телефона 390px (m)",
					}),
					ui.button("640", {
						key = "btn_vp_640",
						size = "sm",
						variant = state.viewport == "desktop" and "default" or "quiet",
						on = state.viewport == "desktop",
						actions = { click = "set_vp_desktop" },
						title = "Ширина десктопа 640px (m)",
					}),
					ui.el("div", { class = "tg-tray-sep", key = "tsep_1" }),
					ui.button("Dark", {
						key = "btn_th_dark",
						size = "sm",
						variant = state.theme == "dark" and "default" or "quiet",
						on = state.theme == "dark",
						actions = { click = "set_theme_dark" },
						title = "Тёмная тема Telegram (t)",
					}),
					ui.button("Light", {
						key = "btn_th_light",
						size = "sm",
						variant = state.theme == "light" and "default" or "quiet",
						on = state.theme == "light",
						actions = { click = "set_theme_light" },
						title = "Светлая тема Telegram (t)",
					}),
					ui.el("div", { class = "tg-tray-sep", key = "tsep_2" }),
					ui.button("Fold", {
						key = "btn_fold",
						size = "sm",
						variant = state.show_fold and "default" or "quiet",
						on = state.show_fold and state.viewport == "mobile",
						disabled = state.viewport ~= "mobile",
						actions = { click = "toggle_fold" },
						title = "Линия 1-го экрана телефона (f)",
					}),
					ui.el("div", { class = "tg-tray-sep", key = "tsep_3" }),
					ui.button("Editor", {
						key = "btn_open_ext",
						size = "sm",
						variant = "quiet",
						disabled = state.path == "",
						actions = { click = "open_external" },
						title = "Открыть исходник во внешнем редакторе",
					}),
					ui.button("", {
						key = "btn_reload",
						size = "sm",
						icon = "refresh",
						variant = "quiet",
						actions = { click = "reload" },
						title = "Перечитать файл с диска (r)",
					}),
				})
			)
		else
			local vp_short = state.viewport == "mobile" and "390" or "640"
			local th_short = state.theme == "dark" and "Dark" or "Light"
			local summary = vp_short .. " · " .. th_short
			table.insert(
				capsule_children,
				ui.el("div", { class = "tg-cap-group tg-has-sub", key = "grp_view" }, {
					ui.button(summary, {
						key = "btn_view_summary",
						size = "sm",
						variant = "quiet",
						actions = { click = "toggle_view_pocket" },
						title = "Вид: " .. summary .. (state.viewport == "mobile" and (state.show_fold and " · Fold ON" or " · Fold OFF") or "") .. " — нажми чтобы раскрыть (m/t/f/r)",
					}),
				})
			)
		end
	end

	-- Group 3: Lint Status
	table.insert(capsule_children, ui.el("div", { class = "tg-cap-sep", key = "sep_2" }))
	table.insert(
		capsule_children,
		ui.el("div", { class = "tg-cap-group tg-cap-lint", key = "grp_lint" }, {
			ui.button(lint_label, {
				key = "btn_lint",
				size = "sm",
				variant = lint_variant,
				on = state.show_lint,
				actions = { click = "toggle_lint" },
				title = "Показать/скрыть проверки Telegram RPC (l)",
			}),
		})
	)

	-- Group 4: Publish Actions
	table.insert(capsule_children, ui.el("div", { class = "tg-cap-sep", key = "sep_3" }))
	table.insert(
		capsule_children,
		ui.el("div", { class = "tg-cap-group tg-cap-actions", key = "grp_actions" }, {
			ui.button("Dry-run", {
				key = "btn_dry",
				size = "sm",
				variant = "quiet",
				busy = state.publishing and state.confirm_stage ~= "sending",
				disabled = state.publishing or state.path == "",
				actions = { click = "dry_run" },
				title = "Прогнать remote-ai-manage publish --dry-run (d)",
			}),
			ui.button("Send…", {
				key = "btn_send",
				size = "sm",
				variant = "primary",
				disabled = state.publishing or err_n > 0 or state.path == "",
				actions = { click = "ask_send" },
				title = err_n > 0 and "Исправь ошибки валидации перед отправкой" or "Открыть ConfirmGate для публикации в Telegram",
			}),
		})
	)

	local cap_cls = "tg-capsule" .. (state.view_open and " expanded" or "")
	return ui.el("div", { class = "tg-toolbar", key = "toolbar" }, {
		ui.el("div", { class = cap_cls, key = "capsule" }, capsule_children),
	})
end

local function build_lint_panel(state)
	local lint = state.lint
	if not lint then
		return nil
	end
	local has_any = (#lint.errors > 0) or (#lint.warnings > 0) or (#lint.infos > 0)
	if not state.show_lint and #lint.errors == 0 then
		return nil
	end
	if not has_any then
		return ui.el("div", { class = "tg-lint-panel ok", key = "lint_panel" }, {
			ui.text({ ui.span("✓ Ошибок и предупреждений Telegram RPC не найдено.", "success") }),
		})
	end
	local rows = {}
	for i, msg in lint.errors do
		table.insert(rows, ui.el("div", { class = "tg-lint-row err", key = "e" .. tostring(i) }, {
			ui.text({ ui.span("✖ ", "error bold"), ui.span(msg, "error") }),
		}))
	end
	for i, msg in lint.warnings do
		table.insert(rows, ui.el("div", { class = "tg-lint-row warn", key = "w" .. tostring(i) }, {
			ui.text({ ui.span("⚠ ", "warning bold"), ui.span(msg, "warning") }),
		}))
	end
	for i, msg in lint.infos do
		table.insert(rows, ui.el("div", { class = "tg-lint-row info", key = "i" .. tostring(i) }, {
			ui.text({ ui.span("ℹ ", "info"), ui.span(msg, "muted") }),
		}))
	end
	return ui.el("div", { class = "tg-lint-panel", key = "lint_panel" }, rows)
end

local function build_preview(state, cx)
	local stage_class = "tg-stage tg-theme-transition " .. state.viewport .. " " .. state.theme
	local meta = state.meta or {}
	local proj = tostring(meta.project or "posts")
	local topic_lbl = meta.topic_title or (proj == "posts" and "Посты и презентации" or proj)
	local fmt_lbl = meta.format == "html" and "Rich HTML" or "Rich Markdown"

	local bubble_children = {}
	table.insert(
		bubble_children,
		ui.el("div", { class = "tg-msg-header", key = "msg_hdr" }, {
			ui.text({
				ui.span(topic_lbl, "accent bold"),
				ui.span("  ·  " .. fmt_lbl, "muted"),
			}),
		})
	)

	if state.viewport == "mobile" and state.show_fold then
		table.insert(
			bubble_children,
			ui.el("div", { class = "tg-fold-marker", key = "fold_marker" }, {
				ui.el("span", { class = "tg-fold-pill", text = "1st screen" }),
			})
		)
	end

	local body_nodes = render_segments(state, cx, state.segments or {}, "seg")
	if #body_nodes == 0 then
		table.insert(
			body_nodes,
			ui.el("div", { class = "tg-empty", key = "empty_body" }, {
				ui.text({ ui.span("Тело поста пока пустое — начни писать в файле или нажми Edit.", "muted") }),
			})
		)
	end
	table.insert(bubble_children, ui.el("div", { class = "tg-body", key = "msg_body" }, body_nodes))

	table.insert(
		bubble_children,
		ui.el("div", { class = "tg-msg-footer", key = "msg_ftr" }, {
			ui.el("span", {
				class = "tg-msg-time",
				text = os.date("%H:%M") .. (meta.silent == false and " 🔔 ✓✓" or " 🔕 ✓✓"),
			}),
		})
	)

	local stage_children = {
		ui.el("div", { class = "tg-bubble tg-theme-transition", key = "bubble" }, bubble_children),
	}
	if state.theme_wiping then
		local wipe_cls = "tg-wipe-ring "
			.. state.theme
			.. (((state.theme_epoch or 0) % 2 == 0) and " tg-wipe-a" or " tg-wipe-b")
		table.insert(stage_children, ui.el("div", { class = wipe_cls, key = "wipe_ring" }))
	end

	return ui.el("div", { class = stage_class, key = "stage" }, stage_children)
end

local function build_editor(state)
	local props: { [string]: any } = {
		key = "raw_editor",
		text = state.raw or "",
		lang = (state.meta and state.meta.format == "html") and "html" or "markdown",
		aria = "Telegram Post Source",
		grow = 1,
	}
	if state.caret then
		props.cursor = state.caret
	end
	return ui.el("div", { class = "tg-editor-wrap", key = "editor_wrap" }, {
		ui.node("editor", props),
	})
end

local function build_dock(state)
	local lint = state.lint or { rich_size = 0, blocks = 0, errors = {}, warnings = {}, resolved_media = {} }
	local media_n = 0
	for _ in pairs(lint.resolved_media or {}) do
		media_n += 1
	end
	local size_tone = lint.rich_size > parser.RICH_SOURCE_LIMIT and "error"
		or (lint.rich_size > parser.RICH_SOURCE_WARN and "warning" or "muted")
	local blk_tone = lint.blocks > parser.BLOCKS_LIMIT and "error"
		or (lint.blocks >= parser.BLOCKS_WARN and "warning" or "muted")
	local proj = (state.meta and state.meta.project) or "posts"

	local spans = {
		ui.span("UTF-16 ", "dim"),
		ui.span(tostring(lint.rich_size) .. "/" .. tostring(parser.RICH_SOURCE_LIMIT), size_tone),
		ui.span("  ·  blocks ", "dim"),
		ui.span("~" .. tostring(lint.blocks), blk_tone),
		ui.span("  ·  media ", "dim"),
		ui.span(tostring(media_n), "muted"),
		ui.span("  ·  topic ", "dim"),
		ui.span(proj, "accent"),
	}
	if state.publish_log then
		table.insert(spans, ui.span("  ·  ", "dim"))
		table.insert(spans, ui.span(state.publish_log, state.publish_tone or "info"))
	elseif state.status then
		table.insert(spans, ui.span("  ·  ", "dim"))
		table.insert(spans, ui.span(state.status, "muted"))
	elseif state.last_loaded then
		table.insert(spans, ui.span("  ·  sync " .. state.last_loaded, "dim"))
	end

	return ui.el("div", { class = "tg-dock", key = "dock_wrap" }, {
		ui.el("div", {
			class = "tg-dock-stats",
			key = "dock_stats",
			actions = { click = "reload" },
			title = "Нажми чтобы перечитать файл с диска (r)",
		}, {
			ui.text(spans),
		}),
		ui.text({
			ui.span("e", "key"),
			ui.span(" edit · ", "dim"),
			ui.span("m", "key"),
			ui.span(" 390/640 · ", "dim"),
			ui.span("t", "key"),
			ui.span(" theme · ", "dim"),
			ui.span("f", "key"),
			ui.span(" fold · ", "dim"),
			ui.span("l", "key"),
			ui.span(" lint · ", "dim"),
			ui.span("d", "key"),
			ui.span(" dry · ", "dim"),
			ui.span("r", "key"),
			ui.span(" reload", "dim"),
		}),
	})
end

local function build_confirm_overlay(state)
	if not state.confirm_send then
		return nil
	end
	local stage = state.confirm_stage or "idle"
	local meta = state.meta or {}
	local lint = state.lint or { rich_size = 0, blocks = 0, resolved_media = {} }
	local media_n = 0
	for _ in pairs(lint.resolved_media or {}) do
		media_n += 1
	end
	local proj = tostring(meta.project or "posts")
	local topic_lbl = meta.topic_title or (proj == "posts" and "Посты и презентации" or proj)
	local fmt_lbl = meta.format == "html" and "Rich HTML" or "Rich Markdown"
	local is_notify = meta.silent == false
	local budget_ratio = math.min(1, (lint.rich_size or 0) / parser.RICH_SOURCE_LIMIT)
	local budget_pct = math.floor(budget_ratio * 100 + 0.5)
	local budget_tone = lint.rich_size > parser.RICH_SOURCE_LIMIT and "error"
		or (lint.rich_size > parser.RICH_SOURCE_WARN and "warning" or "success")

	local head_title = "ConfirmGate · Публикация в Telegram"
	if stage == "armed" then
		head_title = "ConfirmGate · Готово к отправке"
	elseif stage == "sending" then
		head_title = "Отправка в Telegram…"
	elseif stage == "success" then
		head_title = "Пост опубликован"
	elseif stage == "error" then
		head_title = "Ошибка публикации"
	end

	local gate_cls = "tg-gate " .. (stage == "success" and "settled-ok" or (stage == "error" and "settled-err" or stage))
	local gate_children = {}

	if stage == "success" then
		local sent = state.last_sent or {}
		local receipt_rows = {
			{ "Топик", ui.span(topic_lbl .. " (" .. tostring(sent.project or proj) .. ")", "accent bold") },
			{ "Файл", parser.basename(state.path) },
			{ "Время", tostring(sent.time or os.date("%H:%M:%S")) },
		}
		if sent.message_id then
			table.insert(receipt_rows, 1, { "Message ID", ui.span("#" .. tostring(sent.message_id), "num bold") })
		end
		if sent.url then
			table.insert(receipt_rows, { "Ссылка", ui.link(tostring(sent.url), tostring(sent.url), "link") })
		end

		table.insert(
			gate_children,
			ui.el("div", { class = "tg-gate-success-hero", key = "gate_ok_hero" }, {
				ui.el("div", { class = "tg-gate-check", text = "✓" }),
				ui.el("div", { class = "tg-gate-ok-title", text = "Опубликовано в Telegram" }),
				ui.el("div", {
					class = "tg-gate-ok-sub",
					text = topic_lbl .. (sent.message_id and (" · msg #" .. tostring(sent.message_id)) or ""),
				}),
			})
		)
		table.insert(
			gate_children,
			ui.el("div", { class = "tg-gate-summary", key = "gate_ok_kv" }, {
				ui.kv(receipt_rows),
			})
		)
		table.insert(
			gate_children,
			ui.el("div", { class = "tg-gate-footer", key = "gate_ok_ftr" }, {
				ui.button("Готово", {
					key = "btn_gate_done",
					variant = "primary",
					actions = { click = "cancel_send" },
					title = "Закрыть (Esc / Enter)",
				}),
			})
		)
	else
		-- Hero target & badges
		table.insert(
			gate_children,
			ui.el("div", { class = "tg-gate-hero", key = "gate_hero" }, {
				ui.el("div", { class = "tg-gate-target" }, {
					ui.text({
						ui.span("→ ", "dim"),
						ui.span(topic_lbl, "accent bold"),
						ui.span("  (" .. proj .. ")", "muted"),
					}),
				}),
				ui.el("div", { class = "tg-gate-badges" }, {
					ui.badge(fmt_lbl, "info"),
					ui.badge(is_notify and "🔔 Notify" or "🔕 Silent", is_notify and "warning" or "muted"),
					ui.badge(tostring(media_n) .. " media", media_n > 0 and "accent" or "muted"),
				}),
			})
		)

		-- Summary card + UTF-16 budget meter
		table.insert(
			gate_children,
			ui.el("div", { class = "tg-gate-summary", key = "gate_summary" }, {
				ui.kv({
					{ "Файл", ui.span(parser.basename(state.path), "path") },
					{ "Блоки", ui.span("~" .. tostring(lint.blocks) .. " / " .. tostring(parser.BLOCKS_LIMIT), "num") },
					{ "Звук", is_notify and ui.span("со звуком (--notify)", "warning bold") or ui.span("тихо (--silent)", "muted") },
				}),
				ui.el("div", { class = "tg-gate-budget", key = "gate_budget" }, {
					ui.meter(budget_ratio, {
						ui.span("UTF-16 ", "dim"),
						ui.span(format_int(lint.rich_size or 0) .. " / " .. format_int(parser.RICH_SOURCE_LIMIT), budget_tone .. " num"),
						ui.span(" (" .. tostring(budget_pct) .. "%)", "muted num"),
					}),
				}),
			})
		)

		if stage == "error" and state.confirm_error then
			table.insert(
				gate_children,
				ui.el("div", { class = "tg-gate-error-banner", key = "gate_err" }, {
					ui.text({
						ui.span("✖ ", "error bold"),
						ui.span(state.confirm_error, "error"),
					}),
				})
			)
		end

		if stage == "sending" then
			table.insert(
				gate_children,
				ui.el("div", { class = "tg-gate-flight", key = "gate_flight" }, {
					ui.el("div", { class = "tg-gate-flux-bar", key = "flux_bar" }),
					ui.progress(nil, "Отправляю в Telegram через remote-ai-manage…"),
				})
			)
		else
			-- 2-Step intentional gate rail
			local is_armed = stage == "armed"
			table.insert(
				gate_children,
				ui.el("div", { class = "tg-gate-rail" .. (is_armed and " armed" or ""), key = "gate_rail" }, {
					ui.el("div", { class = "tg-gate-step-info" }, {
						ui.text({
							ui.span(is_armed and "● ШАГ 2/2 · ARMED  " or "○ ШАГ 1/2 · LOCKED  ", is_armed and "accent bold" or "muted bold"),
							ui.span(
								is_armed and "Подтверди отправку кнопкой ниже" or "Сначала взведи предохранитель, чтобы исключить случайный клик",
								"muted"
							),
						}),
					}),
					ui.el("div", { class = "tg-gate-rail-actions" }, {
						is_armed and ui.button("Снять взвод", {
							key = "btn_disarm_send",
							size = "sm",
							variant = "quiet",
							actions = { click = "disarm_send" },
						}) or ui.button("▸ Взвести отправку", {
							key = "btn_arm_send",
							size = "sm",
							variant = "default",
							actions = { click = "arm_send" },
							title = "Шаг 1: разблокировать кнопку публикации",
						}),
					}),
				})
			)

			table.insert(
				gate_children,
				ui.el("div", { class = "tg-gate-footer", key = "gate_ftr" }, {
					ui.button("Отмена", {
						key = "btn_cancel_send",
						variant = "quiet",
						actions = { click = "cancel_send" },
						title = "Закрыть без отправки (Esc)",
					}),
					ui.button(is_armed and "↑ Опубликовать в Telegram" or "Заблокировано", {
						key = "btn_do_send",
						variant = is_armed and "primary" or "default",
						disabled = not is_armed,
						actions = { click = "confirm_send" },
						title = is_armed and "Шаг 2: выполнить реальную отправку в Telegram" or "Сначала нажми «Взвести отправку»",
					}),
				})
			)
		end
	end

	return ui.col({
		ui.node("overlay", {
			key = "confirm_send",
			role = "tg-confirm-gate",
			head = head_title,
			size = "md",
			modal = true,
		}, {
			ui.el("div", { class = gate_cls, key = "gate_body" }, gate_children),
		}),
	})
end

local function start_poll(state, cx)
	local function tick()
		if not is_alive(cx.pane) then
			return
		end
		if state.mode == "preview" and not state.dirty and state.path ~= "" then
			if load_from_disk(state, false, cx, true) then
				cx:render()
			end
		end
		tern.timer(POLL_MS, tick)
	end
	tern.timer(POLL_MS, tick)
end

tern.block.define("preview", {
	font = "sans",
	features = { "edit", "undo" },

	init = function(cx, args, saved)
		local path = (args and args[1]) or (type(saved) == "table" and saved.path) or ""
		local state = {
			path = path,
			raw = "",
			saved_raw = "",
			body = "",
			meta = nil,
			segments = {},
			segment_sigs = nil,
			changed_keys = {},
			diff_epoch = 0,
			lint = nil,
			blobs = {},
			disk_sig = "",
			mode = (type(saved) == "table" and saved.mode) or "preview",
			viewport = (type(saved) == "table" and saved.viewport) or "mobile",
			theme = (type(saved) == "table" and saved.theme) or "dark",
			theme_epoch = 0,
			theme_wiping = false,
			show_fold = if type(saved) == "table" and saved.show_fold ~= nil then saved.show_fold else true,
			show_lint = false,
			view_open = false,
			dirty = false,
			caret = 0,
			undo_stack = {},
			confirm_send = false,
			confirm_stage = "idle",
			confirm_error = nil,
			last_sent = nil,
			publishing = false,
			publish_log = nil,
			publish_tone = nil,
			status = nil,
			last_loaded = nil,
			error = nil,
		}
		load_from_disk(state, true, cx, false)
		start_poll(state, cx)
		return state
	end,

	title = function(state)
		local name = state.path ~= "" and parser.basename(state.path) or "no file"
		local dirty = state.dirty and " *" or ""
		local vp = state.viewport == "mobile" and "📱" or "🖥"
		return "TG " .. vp .. " " .. name .. dirty
	end,

	save = function(state)
		return {
			path = state.path,
			viewport = state.viewport,
			theme = state.theme,
			show_fold = state.show_fold,
		}
	end,

	view = function(state, cx)
		local children = { build_toolbar(state) }
		if state.error then
			table.insert(
				children,
				ui.el("div", { class = "tg-error-box", key = "err_box" }, {
					ui.text({ ui.span(state.error, "error") }),
				})
			)
		else
			local lp = build_lint_panel(state)
			if lp then
				table.insert(children, lp)
			end
			if state.mode == "edit" then
				table.insert(children, build_editor(state))
			else
				table.insert(children, build_preview(state, cx))
			end
		end
		return {
			main = ui.el("div", { class = "tg-root " .. state.theme, key = "root" }, children),
			dock = build_dock(state),
			layer = build_confirm_overlay(state),
		}
	end,

	key = function(state, key, cx)
		local name = type(key) == "table" and type(key.name) == "string" and key.name:lower() or ""
		if state.confirm_send then
			if name == "escape" then
				if state.confirm_stage ~= "sending" then
					state.confirm_send = false
					state.confirm_stage = "idle"
					state.confirm_error = nil
				end
				return true
			end
			if (name == "enter" or name == "return") and state.confirm_stage == "success" then
				state.confirm_send = false
				state.confirm_stage = "idle"
				return true
			end
			-- Swallow keys while modal gate is open so preview/edit never triggers underneath
			return true
		end

		if state.mode == "edit" then
			if key.ctrl and name == "s" then
				save_raw_to_disk(state, cx)
				return true
			end
			if name == "escape" then
				if state.dirty then
					save_raw_to_disk(state, cx)
				end
				state.mode = "preview"
				cx:frame({ { "focus", tern.json.null } })
				return true
			end
			if name == "backspace" then
				local c = state.caret or 0
				if c > 0 then
					table.insert(state.undo_stack, state.raw)
					state.raw = utf16.splice(state.raw, c - 1, c, "")
					state.caret = c - 1
					state.dirty = true
					recompute(state, cx, false)
					return true
				end
				return false
			end
			if name == "enter" or name == "return" then
				local c = state.caret or 0
				table.insert(state.undo_stack, state.raw)
				state.raw = utf16.splice(state.raw, c, c, "\n")
				state.caret = c + 1
				state.dirty = true
				recompute(state, cx, false)
				return true
			end
			if key.text and key.text ~= "" and not key.ctrl and not key.meta and not key.alt then
				local c = state.caret or 0
				table.insert(state.undo_stack, state.raw)
				state.raw = utf16.splice(state.raw, c, c, key.text)
				state.caret = c + utf16.len(key.text)
				state.dirty = true
				recompute(state, cx, false)
				return true
			end
			return false
		end

		-- Preview mode shortcuts (source-backed, all existing chords preserved)
		if name == "escape" and state.view_open then
			state.view_open = false
			return true
		end
		if not key.ctrl and not key.meta and not key.alt then
			if name == "e" then
				state.view_open = false
				state.mode = "edit"
				cx:frame({ { "focus", "main.root.editor_wrap.raw_editor" } })
				return true
			elseif name == "m" then
				state.viewport = state.viewport == "mobile" and "desktop" or "mobile"
				return true
			elseif name == "t" then
				set_theme(state, cx, state.theme == "dark" and "light" or "dark")
				return true
			elseif name == "f" then
				state.show_fold = not state.show_fold
				return true
			elseif name == "l" then
				state.show_lint = not state.show_lint
				return true
			elseif name == "r" then
				load_from_disk(state, true, cx, true)
				state.status = "Перечитано " .. os.date("%H:%M:%S")
				return true
			elseif name == "d" then
				run_publish(state, cx, false)
				return true
			end
		end
		return false
	end,

	event = function(state, ev, cx)
		if ev.ev == "edit" and state.mode == "edit" then
			if ev.len == utf16.len(state.raw or "") then
				table.insert(state.undo_stack, state.raw)
				if #state.undo_stack > 80 then
					table.remove(state.undo_stack, 1)
				end
				state.raw = utf16.splice(state.raw or "", ev.from, ev.to, ev.text or "")
				state.caret = ev.cursor or ev.from
				state.dirty = (state.raw ~= state.saved_raw)
				recompute(state, cx, false)
			end
			return
		end

		if ev.ev == "undo" and state.mode == "edit" then
			local prev = table.remove(state.undo_stack)
			if prev ~= nil then
				state.raw = prev
				state.dirty = (state.raw ~= state.saved_raw)
				recompute(state, cx, false)
			end
			return
		end

		if ev.ev == "focus" and state.mode == "edit" then
			cx:frame({ { "focus", ev.id } })
			return
		end

		if ev.ev ~= "action" then
			return
		end

		local act = ev.act
		if act == "toggle_mode" then
			if state.mode == "preview" then
				state.view_open = false
				state.mode = "edit"
				cx:frame({ { "focus", "main.root.editor_wrap.raw_editor" } })
			else
				if state.dirty then
					save_raw_to_disk(state, cx)
				end
				state.mode = "preview"
				cx:frame({ { "focus", tern.json.null } })
			end
		elseif act == "save" then
			save_raw_to_disk(state, cx)
		elseif act == "toggle_view_pocket" then
			state.view_open = not state.view_open
		elseif act == "toggle_viewport" then
			state.viewport = state.viewport == "mobile" and "desktop" or "mobile"
		elseif act == "set_vp_mobile" then
			state.viewport = "mobile"
		elseif act == "set_vp_desktop" then
			state.viewport = "desktop"
		elseif act == "toggle_theme" then
			set_theme(state, cx, state.theme == "dark" and "light" or "dark")
		elseif act == "set_theme_dark" then
			set_theme(state, cx, "dark")
		elseif act == "set_theme_light" then
			set_theme(state, cx, "light")
		elseif act == "toggle_fold" then
			state.show_fold = not state.show_fold
		elseif act == "toggle_lint" then
			state.show_lint = not state.show_lint
		elseif act == "reload" then
			load_from_disk(state, true, cx, true)
			state.status = "Перечитано " .. os.date("%H:%M:%S")
		elseif act == "dry_run" then
			run_publish(state, cx, false)
		elseif act == "ask_send" then
			state.view_open = false
			state.confirm_send = true
			state.confirm_stage = "idle"
			state.confirm_error = nil
			state.last_sent = nil
		elseif act == "arm_send" then
			if state.confirm_send and (state.confirm_stage == "idle" or state.confirm_stage == "error") then
				state.confirm_stage = "armed"
				state.confirm_error = nil
			end
		elseif act == "disarm_send" then
			if state.confirm_send and state.confirm_stage ~= "sending" then
				state.confirm_stage = "idle"
				state.confirm_error = nil
			end
		elseif act == "cancel_send" then
			if state.confirm_stage ~= "sending" then
				state.confirm_send = false
				state.confirm_stage = "idle"
				state.confirm_error = nil
			end
		elseif act == "confirm_send" then
			if state.confirm_send and state.confirm_stage == "armed" then
				run_publish(state, cx, true)
			end
		elseif act == "open_external" and state.path ~= "" then
			state.view_open = false
			cx:open(state.path)
		end
	end,
})
