--!nonstrict
-- Telegram Rich Message (RPC) live preview, validator, quick raw editor, and publish runner.

local ui = tern.ui
local parser = require("./parser")
local utf16 = require("./utf16")

local POLL_MS = 650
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

local function recompute(state)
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
end

local function load_from_disk(state, force: boolean?): boolean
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
	state.error = nil
	state.disk_sig = combined
	state.raw = raw
	state.saved_raw = raw
	state.dirty = false
	state.last_loaded = os.date("%H:%M:%S")
	recompute(state)
	return true
end

local function save_raw_to_disk(state): boolean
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
	recompute(state)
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

local function build_image_node(state, cx, item, key_prefix: string)
	local base_dir = state.path ~= "" and parser.dirname(state.path) or "."
	if item.url_kind == "photo" or item.kind == "photo" then
		local id = item.id or ""
		local raw_path = state.meta and state.meta.media and state.meta.media[id]
		if not raw_path then
			return ui.el("div", { class = "tg-missing", key = key_prefix }, {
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
			return ui.el("div", { class = "tg-missing", key = key_prefix }, {
				ui.text({
					ui.span("⚠ ", "error bold"),
					ui.span(err or "ошибка картинки", "error"),
				}),
			})
		end
		local caption = (item.alt and item.alt ~= "") and item.alt or (id .. " · " .. parser.basename(abs_path))
		return ui.el("figure", { class = "tg-figure", key = key_prefix }, {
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
		return ui.el("div", { class = "tg-remote-img", key = key_prefix }, {
			ui.text({
				ui.span("🌐 Внешнее фото: ", "info"),
				ui.link(item.alt ~= "" and item.alt or item.target, item.target, "link"),
			}),
		})
	else
		return ui.el("div", { class = "tg-missing", key = key_prefix }, {
			ui.text({
				ui.span("✖ Невалидный URL фото: ", "error bold"),
				ui.span(item.target or "", "code"),
				ui.span(" (Telegram вернёт RICH_MESSAGE_PHOTO_URL_INVALID)", "muted"),
			}),
		})
	end
end

local function build_document_node(state, item, key_prefix: string)
	local base_dir = state.path ~= "" and parser.dirname(state.path) or "."
	local id = item.id or ""
	local raw_path = state.meta and state.meta.documents and state.meta.documents[id]
	if not raw_path then
		return ui.el("div", { class = "tg-missing", key = key_prefix }, {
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
	return ui.el("div", { class = "tg-doc-chip", key = key_prefix }, {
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
		if seg.kind == "md" then
			table.insert(
				nodes,
				ui.el("div", { class = "tg-md-chunk", key = k }, {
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
			table.insert(nodes, build_image_node(state, cx, seg, k))
		elseif seg.kind == "document" then
			table.insert(nodes, build_document_node(state, seg, k))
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
						table.insert(slides, build_image_node(state, cx, s_item, sk))
					end
				else
					table.insert(slides, build_image_node(state, cx, s_item, sk))
				end
			end
			if #slides > 0 then
				table.insert(
					nodes,
					ui.el("div", { class = "tg-slideshow", key = k }, {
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
					ui.el("div", { class = "tg-missing", key = k }, {
						ui.text({ ui.span("⚠ Пустой блок <tg-slideshow>", "warning") }),
					})
				)
			end
		elseif seg.kind == "details" then
			local child_nodes = render_segments(state, cx, seg.children or {}, k .. ".c")
			table.insert(
				nodes,
				ui.el("div", { class = "tg-details", key = k }, {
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
				ui.el("div", { class = "tg-mermaid-warn", key = k }, {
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
		if not save_raw_to_disk(state) then
			cx:render()
			return
		end
	end
	state.publishing = true
	state.confirm_send = false
	state.publish_log = send and "Отправляю в Telegram через remote-ai-manage…" or "Проверяю dry-run через remote-ai-manage…"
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
				state.publish_tone = "success"
				state.publish_log = "Отправлено в Telegram"
					.. (msg_id and (" · msg #" .. tostring(msg_id)) or "")
					.. (url and (" · " .. tostring(url)) or "")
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
			cx:toast("error", send and "Ошибка отправки" or "Dry-run не прошёл", tostring(err))
		end
		cx:render()
	end)
end

local function build_toolbar(state)
	local lint = state.lint or { errors = {}, warnings = {}, infos = {}, rich_size = 0, blocks = 0 }
	local err_n = #lint.errors
	local warn_n = #lint.warnings
	local lint_label = err_n > 0 and ("✖ " .. tostring(err_n) .. " err" .. (warn_n > 0 and (" · ⚠ " .. tostring(warn_n)) or ""))
		or (warn_n > 0 and ("⚠ " .. tostring(warn_n) .. " warn") or "✓ RPC OK")
	local lint_variant = err_n > 0 and "danger" or (warn_n > 0 and "default" or "quiet")

	local row_items = {
		ui.button(state.mode == "preview" and "Edit raw" or "Preview", {
			key = "btn_mode",
			size = "sm",
			icon = state.mode == "preview" and "edit" or "eye",
			variant = state.mode == "edit" and "primary" or "default",
			actions = { click = "toggle_mode" },
			title = "Переключить Превью / Редактор исходника (e)",
		}),
	}
	if state.mode == "edit" then
		table.insert(
			row_items,
			ui.button(state.dirty and "Save *" or "Saved", {
				key = "btn_save",
				size = "sm",
				icon = "save",
				variant = state.dirty and "primary" or "quiet",
				disabled = not state.dirty,
				actions = { click = "save" },
				title = "Сохранить файл (Ctrl+S)",
			})
		)
	else
		table.insert(
			row_items,
			ui.button(state.viewport == "mobile" and "Mobile 390px" or "Desktop 640px", {
				key = "btn_vp",
				size = "sm",
				variant = "default",
				actions = { click = "toggle_viewport" },
				title = "Переключить ширину Telegram: телефон / десктоп (m)",
			})
		)
		table.insert(
			row_items,
			ui.button(state.theme == "dark" and "TG Dark" or "TG Light", {
				key = "btn_theme",
				size = "sm",
				variant = "quiet",
				actions = { click = "toggle_theme" },
				title = "Переключить тему Telegram Dark / Light (t)",
			})
		)
		if state.viewport == "mobile" then
			table.insert(
				row_items,
				ui.button(state.show_fold and "Fold: ON" or "Fold: OFF", {
					key = "btn_fold",
					size = "sm",
					variant = state.show_fold and "default" or "quiet",
					on = state.show_fold,
					actions = { click = "toggle_fold" },
					title = "Показать/скрыть линию 1-го экрана телефона (f)",
				})
			)
		end
	end

	table.insert(
		row_items,
		ui.button(lint_label, {
			key = "btn_lint",
			size = "sm",
			variant = lint_variant,
			on = state.show_lint,
			actions = { click = "toggle_lint" },
			title = "Показать/скрыть проверки Telegram RPC (l)",
		})
	)
	table.insert(
		row_items,
		ui.button("Dry-run", {
			key = "btn_dry",
			size = "sm",
			variant = "default",
			busy = state.publishing,
			disabled = state.publishing or state.path == "",
			actions = { click = "dry_run" },
			title = "Прогнать remote-ai-manage publish --dry-run (d)",
		})
	)
	table.insert(
		row_items,
		ui.button("Send…", {
			key = "btn_send",
			size = "sm",
			variant = "primary",
			disabled = state.publishing or err_n > 0 or state.path == "",
			actions = { click = "ask_send" },
			title = err_n > 0 and "Исправь ошибки валидации перед отправкой" or "Отправить в Telegram (попросит подтверждение)",
		})
	)
	table.insert(
		row_items,
		ui.button("Editor", {
			key = "btn_open_ext",
			size = "sm",
			variant = "quiet",
			disabled = state.path == "",
			actions = { click = "open_external" },
			title = "Открыть исходник во внешнем редакторе (Doom Emacs)",
		})
	)
	table.insert(
		row_items,
		ui.button("", {
			key = "btn_reload",
			size = "sm",
			icon = "refresh",
			variant = "quiet",
			actions = { click = "reload" },
			title = "Перечитать файл с диска (r)",
		})
	)

	return ui.el("div", { class = "tg-toolbar", key = "toolbar" }, {
		ui.row(row_items),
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
	local stage_class = "tg-stage " .. state.viewport .. " " .. state.theme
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
				ui.el("span", { class = "tg-fold-pill", text = "📱 примерный край 1-го экрана телефона" }),
			})
		)
	end

	local body_nodes = render_segments(state, cx, state.segments or {}, "seg")
	if #body_nodes == 0 then
		table.insert(
			body_nodes,
			ui.el("div", { class = "tg-empty", key = "empty_body" }, {
				ui.text({ ui.span("Тело поста пока пустое — начни писать в файле или нажми Edit raw.", "muted") }),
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

	return ui.el("div", { class = stage_class, key = "stage" }, {
		ui.el("div", { class = "tg-bubble", key = "bubble" }, bubble_children),
	})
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
		ui.text(spans),
		ui.text({
			ui.span("e", "key"),
			ui.span(" edit · ", "dim"),
			ui.span("m", "key"),
			ui.span(" mobile/desktop · ", "dim"),
			ui.span("t", "key"),
			ui.span(" theme · ", "dim"),
			ui.span("f", "key"),
			ui.span(" fold · ", "dim"),
			ui.span("d", "key"),
			ui.span(" dry-run · ", "dim"),
			ui.span("r", "key"),
			ui.span(" reload", "dim"),
		}),
	})
end

local function build_confirm_overlay(state)
	if not state.confirm_send then
		return nil
	end
	local meta = state.meta or {}
	local lint = state.lint or { rich_size = 0, blocks = 0, resolved_media = {} }
	local media_n = 0
	for _ in pairs(lint.resolved_media or {}) do
		media_n += 1
	end
	local proj = tostring(meta.project or "posts")
	local topic_lbl = meta.topic_title or (proj == "posts" and "Посты и презентации" or proj)

	return ui.col({
		ui.node("overlay", {
			key = "confirm_send",
			head = "Опубликовать пост в Telegram?",
			size = "sm",
			modal = true,
		}, {
			ui.kv({
				{ "Файл", parser.basename(state.path) },
				{ "Топик (project)", proj .. " (" .. topic_lbl .. ")" },
				{ "Формат", meta.format == "html" and "Rich HTML" or "Rich Markdown" },
				{ "Размер", tostring(lint.rich_size) .. " / " .. tostring(parser.RICH_SOURCE_LIMIT) .. " UTF-16 (~" .. tostring(lint.blocks) .. " блоков)" },
				{ "Вложения", tostring(media_n) },
				{ "Звук", meta.silent == false and "со звуком (--notify)" or "тихо (--silent)" },
			}),
			ui.row({
				ui.button("Отмена", {
					key = "btn_cancel_send",
					variant = "quiet",
					actions = { click = "cancel_send" },
				}),
				ui.button("Отправить в Telegram", {
					key = "btn_do_send",
					variant = "danger",
					actions = { click = "confirm_send" },
				}),
			}),
		}),
	})
end

local function start_poll(state, cx)
	local function tick()
		if not is_alive(cx.pane) then
			return
		end
		if state.mode == "preview" and not state.dirty and state.path ~= "" then
			if load_from_disk(state, false) then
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
			lint = nil,
			blobs = {},
			disk_sig = "",
			mode = (type(saved) == "table" and saved.mode) or "preview",
			viewport = (type(saved) == "table" and saved.viewport) or "mobile",
			theme = (type(saved) == "table" and saved.theme) or "dark",
			show_fold = if type(saved) == "table" and saved.show_fold ~= nil then saved.show_fold else true,
			show_lint = false,
			dirty = false,
			caret = 0,
			undo_stack = {},
			confirm_send = false,
			publishing = false,
			publish_log = nil,
			publish_tone = nil,
			status = nil,
			last_loaded = nil,
			error = nil,
		}
		load_from_disk(state, true)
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
		if state.confirm_send then
			if key.key == "Escape" then
				state.confirm_send = false
				return true
			end
			return false
		end

		if state.mode == "edit" then
			if key.ctrl and (key.key == "s" or key.key == "S") then
				save_raw_to_disk(state)
				return true
			end
			if key.key == "Escape" then
				if state.dirty then
					save_raw_to_disk(state)
				end
				state.mode = "preview"
				cx:frame({ { "focus", tern.json.null } })
				return true
			end
			if key.key == "Backspace" then
				local c = state.caret or 0
				if c > 0 then
					table.insert(state.undo_stack, state.raw)
					state.raw = utf16.splice(state.raw, c - 1, c, "")
					state.caret = c - 1
					state.dirty = true
					recompute(state)
					return true
				end
				return false
			end
			if key.key == "Enter" then
				local c = state.caret or 0
				table.insert(state.undo_stack, state.raw)
				state.raw = utf16.splice(state.raw, c, c, "\n")
				state.caret = c + 1
				state.dirty = true
				recompute(state)
				return true
			end
			if key.text and key.text ~= "" and not key.ctrl and not key.meta and not key.alt then
				local c = state.caret or 0
				table.insert(state.undo_stack, state.raw)
				state.raw = utf16.splice(state.raw, c, c, key.text)
				state.caret = c + utf16.len(key.text)
				state.dirty = true
				recompute(state)
				return true
			end
			return false
		end

		-- Preview mode shortcuts
		if not key.ctrl and not key.meta and not key.alt then
			if key.key == "e" then
				state.mode = "edit"
				cx:frame({ { "focus", "main.root.editor_wrap.raw_editor" } })
				return true
			elseif key.key == "m" then
				state.viewport = state.viewport == "mobile" and "desktop" or "mobile"
				return true
			elseif key.key == "t" then
				state.theme = state.theme == "dark" and "light" or "dark"
				return true
			elseif key.key == "f" then
				state.show_fold = not state.show_fold
				return true
			elseif key.key == "l" then
				state.show_lint = not state.show_lint
				return true
			elseif key.key == "r" then
				load_from_disk(state, true)
				state.status = "Перечитано " .. os.date("%H:%M:%S")
				return true
			elseif key.key == "d" then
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
				recompute(state)
			end
			return
		end

		if ev.ev == "undo" and state.mode == "edit" then
			local prev = table.remove(state.undo_stack)
			if prev ~= nil then
				state.raw = prev
				state.dirty = (state.raw ~= state.saved_raw)
				recompute(state)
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
				state.mode = "edit"
				cx:frame({ { "focus", "main.root.editor_wrap.raw_editor" } })
			else
				if state.dirty then
					save_raw_to_disk(state)
				end
				state.mode = "preview"
				cx:frame({ { "focus", tern.json.null } })
			end
		elseif act == "save" then
			save_raw_to_disk(state)
		elseif act == "toggle_viewport" then
			state.viewport = state.viewport == "mobile" and "desktop" or "mobile"
		elseif act == "toggle_theme" then
			state.theme = state.theme == "dark" and "light" or "dark"
		elseif act == "toggle_fold" then
			state.show_fold = not state.show_fold
		elseif act == "toggle_lint" then
			state.show_lint = not state.show_lint
		elseif act == "reload" then
			load_from_disk(state, true)
			state.status = "Перечитано " .. os.date("%H:%M:%S")
		elseif act == "dry_run" then
			run_publish(state, cx, false)
		elseif act == "ask_send" then
			state.confirm_send = true
		elseif act == "cancel_send" then
			state.confirm_send = false
		elseif act == "confirm_send" then
			run_publish(state, cx, true)
		elseif act == "open_external" and state.path ~= "" then
			cx:open(state.path)
		end
	end,
})
