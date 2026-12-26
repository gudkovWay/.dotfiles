--!nonstrict
local delivery = require("./delivery")
local panel = require("./panel")
local feedback = require("./feedback")
local voice = require("./voice")
local home = tern.getenv("HOME") or ""
local root = tern.getenv("REMOTE_AI_MANAGE_DIR") or (home .. "/dev/qol/workflow/remote-ai-manage")
local cli = { root .. "/.venv/bin/python", "-m", "remote.rich_post_cli" }

local OUTBOX_DIR = tern.plugin.data .. "/outbox"
local AGENTS_FILE = tern.plugin.data .. "/agents.json"
local COMPOSER_ID = "dock.dock.island.composer.row.prompt"
pcall(tern.fs.mkdir, OUTBOX_DIR)

tern.on("unload", function()
	voice.cleanup_all()
end)

local function alive(cx)
	for _, pane in ipairs(tern.pane.list()) do
		if pane.pane == cx.pane then return true end
	end
	return false
end

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function focus_composer(s, cx)
	local id = s.composer_id or COMPOSER_ID
	tern.timer(10, function()
		if alive(cx) and feedback.composer_open(s) and not s.gate and not s.sheet then
			s.composer_focused = true
			cx:frame({ { "focus", id } })
		end
	end)
end

local function blur_composer(s, cx)
	if s.composer_focused then
		s.composer_focused = false
		cx:frame({ { "focus", tern.json.null } })
	end
end

local function sync_targets(s, cx)
	if not tern.fs.exists(AGENTS_FILE) then
		s.targets = {}
		s.target_pane = nil
		return false
	end
	local ok, raw = pcall(tern.fs.read, AGENTS_FILE, 65536)
	if not ok or type(raw) ~= "string" then return false end
	if raw == s._agents_raw then return false end
	s._agents_raw = raw
	local ok_dec, data = pcall(tern.json.decode, raw)
	if not ok_dec or type(data) ~= "table" or type(data.agents) ~= "table" then return false end

	local my_tab = nil
	if type(data.panes) == "table" and cx and cx.pane then
		local entry = data.panes[tostring(cx.pane)]
		if type(entry) == "table" and entry.tab ~= nil then
			my_tab = entry.tab
		end
	end

	local by_pane, same_tab, all_live = {}, {}, {}
	for _, agent in ipairs(data.agents) do
		if type(agent) == "table" and type(agent.pane) == "number" and agent.state ~= "exited" then
			by_pane[agent.pane] = agent
			table.insert(all_live, agent)
			if my_tab ~= nil and agent.tab == my_tab then
				table.insert(same_tab, agent)
			end
		end
	end

	local chosen = {}
	local seen = {}
	local function add(agent)
		if agent and not seen[agent.pane] then
			seen[agent.pane] = true
			table.insert(chosen, agent)
		end
	end

	-- Prefer originating pane first, then same-tab agents (falling back to the originating pane's tab
	-- when opened in a separate tab, or all live agents if tab is unknown).
	if type(s.origin_pane) == "number" and by_pane[s.origin_pane] then
		add(by_pane[s.origin_pane])
	end
	local pool = same_tab
	if #pool == 0 and type(s.origin_pane) == "number" and by_pane[s.origin_pane] and by_pane[s.origin_pane].tab ~= nil then
		local origin_tab = by_pane[s.origin_pane].tab
		pool = {}
		for _, agent in ipairs(all_live) do
			if agent.tab == origin_tab then table.insert(pool, agent) end
		end
	elseif my_tab == nil then
		pool = all_live
	end
	for _, agent in ipairs(pool) do
		add(agent)
	end

	s.targets = chosen
	if s.target_pane and not seen[s.target_pane] then
		s.target_pane = nil
	end
	if not s.target_pane and #chosen > 0 then
		s.target_pane = chosen[1].pane
	end
	return true
end

local function current_target(s)
	for _, t in ipairs(s.targets or {}) do
		if t.pane == s.target_pane then return t end
	end
	return (s.targets or {})[1]
end

local function cycle_target(s)
	local targets = s.targets or {}
	if #targets <= 1 then return false end
	local idx = 1
	for i, t in ipairs(targets) do
		if t.pane == s.target_pane then idx = i; break end
	end
	local nxt = targets[(idx % #targets) + 1]
	s.target_pane = nxt.pane
	return true
end

local function request(s, cx, op, args, done)
	args.protocol, args.op = 1, op
	if op ~= "topics" and not (op == "history" and args.operation_id) then args.source_path = s.path end
	if op ~= "history" and op ~= "topics" then args.overrides = s.overrides end
	local function finish(result)
		if not alive(cx) then return end
		local ok, response = pcall(tern.json.decode, result.stdout or "")
		if not ok or type(response) ~= "table" or response.protocol ~= 1 or type(response.ok) ~= "boolean"
			or result.timed_out or (response.ok and result.status ~= 0) then
			response = { ok = false, code = "CLI_ERROR", error = result.timed_out and "Таймаут CLI"
				or "Не получен ответ remote.rich_post_cli v1. Проверьте REMOTE_AI_MANAGE_DIR и .venv." }
		end
		done(response)
		cx:save()
		cx:render()
	end
	local opts = { cwd = root, stdin = tern.json.encode(args), timeout_ms = op == "send" and 205000 or op == "dry_run" and 12000 or 25000 }
	local started = pcall(tern.process.run, cli, opts, finish)
	if not started then
		done({ ok = false, status = "rejected", code = "CLI_UNAVAILABLE", error = "Не удалось запустить " .. cli[1] })
		cx:save()
		cx:render()
	end
end

-- Only a daemon-approved photo with the exact digest we prepared can become a blob.
local function loadMedia(s, cx, post)
	local previous = s.media
	s.media, s.media_error = {}, nil
	for _, m in ipairs(post.media or {}) do
		if m.type == "photo" and m.in_roots ~= false and m.sha256 and m.path then
			local old = previous[m.id]
			if old and old.blob and old.sha256 == m.sha256 then
				m.blob = old.blob
			else
				local ok, blob = pcall(function()
					local bytes = tern.fs.read(m.path, 10 * 1024 * 1024)
					if tern.sha256(bytes) ~= m.sha256 then return nil end
					return cx:blob(bytes, m.mime)
				end)
				if ok and blob then m.blob = blob else s.media_error = "Обновите превью: невозможно сверить фото " .. m.id end
			end
		end
		s.media[m.id] = m
	end
end

-- A slow preflight must never stop the file watcher or the reader. Coalesce
-- edits while one check runs; only the current generation can open a sheet.
local function verify(s, cx)
	if not delivery.ready(s) or s.checking or s.gate then return end
	local generation = s.generation
	s.checking, s.verify_error, s.verified = generation, nil, nil
	tern.timer(180, function()
		if alive(cx) and s.checking == generation and s.generation == generation then
			s.check_visible = true
			cx:render()
		end
	end)
	request(s, cx, "dry_run", {expected_revision = s.post.revision}, function(r)
		s.checking, s.check_visible = nil, false
		if generation ~= s.generation then verify(s, cx); return end
		s.verified = r
		if not delivery.verified(s) then
			s.verified, s.ask = nil, nil
			s.verify_error = r.code == "ROUTE_STALE" and "Проверьте получателя"
				or r.code == "REVISION_MISMATCH" and "Пост изменился"
				or r.code == "VALIDATION_FAILED" and "Проверка не пройдена"
				or "Нет связи с публикацией"
			return
		end
		s.checked_at = tern.now()
		s.duplicate = r.already_sent == true
		s.receipt = s.duplicate and r.existing_receipt or nil
		if s.ask == generation then delivery.open(s) end
		s.ask = nil
	end)
end

local function prepare(s, cx)
	if s.gate and s.gate.stage == "sending" then return end
	local old = s.post
	delivery.invalidate(s)
	s.loading, s.receipt, s.sheet, s.copied = true, nil, nil, nil
	s.notice = s.pending and "Доставка не подтверждена" or nil
	s.changed = {}
	s.generation = s.generation + 1
	local generation = s.generation
	request(s, cx, "prepare", {}, function(p)
		if generation ~= s.generation then return end
		s.loading = false
		if p.op ~= "prepare" or not p.meta or not p.blocks or not p.metrics then
			s.post = nil
			s.notice = p.error or "Некорректный PreparedPost"
			return
		end
		if s.path:lower():match("%.json$") and p.body_path == p.source_path then
			p.ok = false
			table.insert(p.diagnostics, {severity = "error", code = "INVALID_MANIFEST", message = "JSON не распознан как манифест поста"})
			p.blocks = {}
		end
		s.post = p
		feedback.index(s)
		loadMedia(s, cx, p)
		if old and old.revision ~= p.revision then
			local prev = {}
			for _, b in ipairs(old.blocks) do prev[b.key] = tern.json.encode(b) end
			for _, b in ipairs(p.blocks) do
				if prev[b.key] ~= tern.json.encode(b) then s.changed[b.key] = true end
			end
			if s.agent_job and s.agent_job.sent_revision ~= p.revision then
				s.agent_job = nil
				s.marks = {}
			end
			s.sleeping, s.active_at = false, tern.now()
			s.wave = s.wave == "a" and "b" or "a"
			tern.timer(1550, function()
				if alive(cx) and generation == s.generation then s.changed = {}; cx:render() end
			end)
		end
		verify(s, cx)
	end)
end

local function poll_agent_bridge(s, cx)
	local function tick()
		if not alive(cx) then return end
		local dirty = sync_targets(s, cx)

		local job = s.agent_job
		if job then
			local ack_path = OUTBOX_DIR .. "/" .. job.id .. ".ack"
			if tern.fs.exists(ack_path) then
				local ok, raw = pcall(tern.fs.read, ack_path, 16384)
				local ok_dec, ack = ok and pcall(tern.json.decode, raw) or false, nil
				if ok_dec and type(ack) == "table" and ack.id == job.id then
					if ack.state == "queued" or ack.state == "sending" then
						if job.stage ~= ack.state then
							job.stage = ack.state
							dirty = true
						end
					elseif ack.state == "sent" then
						pcall(tern.fs.remove, ack_path)
						job.stage = "working"
						dirty = true
					elseif ack.state == "error" then
						pcall(tern.fs.remove, ack_path)
						s.agent_job = nil
						if job.draft and job.draft ~= "" and s.draft == "" then
							s.draft = job.draft
							s.draft_cursor = feedback.utf16_len(s.draft)
						end
						if #(s.marks or {}) > 0 then
							s.marking = true
							focus_composer(s, cx)
						end
						cx:toast("error", "Не удалось отправить агенту", tostring(ack.error or ""))
						dirty = true
					end
				end
			end
		end

		local notice_path = OUTBOX_DIR .. "/notice_" .. tostring(cx.pane) .. ".json"
		if tern.fs.exists(notice_path) then
			local ok, raw = pcall(tern.fs.read, notice_path, 8192)
			pcall(tern.fs.remove, notice_path)
			local ok_dec, notice = ok and pcall(tern.json.decode, raw) or false, nil
			if ok_dec and type(notice) == "table" then
				local active_job = s.agent_job
				if active_job and (not notice.id or notice.id == active_job.id) then
					s.agent_job = nil
					local res = tostring(notice.result or "done")
					if res == "done" then
						-- Clear applied marks smoothly and reload immediately so updated blocks highlight.
						s.marks = {}
						if not s.loading then
							prepare(s, cx)
						end
					else
						cx:toast("info", "Агент завершился (" .. res .. ")")
					end
					dirty = true
				end
			end
		end

		if dirty then cx:render() end
		local fast = s.agent_job ~= nil or s.marking
		tern.timer(fast and 300 or 1500, tick)
	end
	tern.timer(300, tick)
end

-- One stat process for the whole graph. Never reread large media on idle ticks.
-- Compare with the CLI's actual sample, not a new baseline taken after prepare.
local function watch(s, cx)
	local function tick()
		if not alive(cx) then return end
		local post = s.post
		tern.timer(post and post.ok and 900 or 3500, tick)
		if not s.sleeping and tern.now() - s.active_at > 60000 and not s.pending and not s.gate
			and not s.checking and not s.notice and not s.verify_error and not s.agent_job
			and not s.voice and not s.marking and delivery.ready(s) then
			s.sleeping = true
			cx:render()
		end
		if s.loading or s.polling or (s.gate and s.gate.stage == "sending") then return end
		if not post then return end
		if s.media_error then prepare(s, cx); return end
		local args = { "/usr/bin/stat", "-L", "--printf=%s:%.9Y\\n", "--" }
		local deps = post.dependencies or {}
		for _, d in ipairs(deps) do table.insert(args, d.path) end
		if #deps == 0 then return end
		s.polling = true
		local started = pcall(tern.process.run, args, {timeout_ms = 3000}, function(res)
			s.polling = false
			if not alive(cx) or post ~= s.post or s.loading or (s.gate and s.gate.stage == "sending") then return end
			local n = 0
			for size, stamp in res.stdout:gmatch("(%d+):(%d+%.%d+)") do
				n = n + 1
				local d = deps[n]
				if not d or d.size ~= tonumber(size) or d.mtime_ns ~= tonumber((stamp:gsub("%.", ""))) then
					prepare(s, cx); cx:render(); return
				end
			end
			if n ~= #deps or res.status ~= 0 then prepare(s, cx); cx:render() end
		end)
		if not started then
			s.polling = false
			delivery.invalidate(s)
			s.notice = "Не удалось проверить зависимости"
			cx:render()
		end
	end
	tern.timer(900, tick)
end

local function history(s, cx)
	s.sheet, s.history, s.history_error = "history", nil, nil
	local generation = s.generation
	request(s, cx, "history", { operation_id = s.pending and s.pending.operation_id, limit = 12 }, function(r)
		if generation ~= s.generation or s.sheet ~= "history" then return end
		if not r.ok then s.history_error = "Не удалось загрузить историю"; return end
		s.history = r.items or {}
		for _, item in ipairs(s.history) do
			if delivery.settle(s, item.receipt) then s.sheet = nil; break end
			if delivery.matches(s.pending, item) and item.status == "rejected" then
				s.pending = nil
				s.notice = "Публикация отклонена"
			end
		end
	end)
end

local function submit_agent(s, cx)
	if s.block_copy or s.loading or not s.post or not s.marking then return end
	if s.voice then
		cx:toast("info", "Сначала остановите запись голоса")
		return
	end
	if s.agent_job then
		cx:toast("info", "Предыдущая правка ещё отправляется")
		return
	end
	if #(s.marks or {}) == 0 then
		cx:toast("info", "Выберите хотя бы один блок поста")
		return
	end
	if feedback.has_stale(s) then
		cx:toast("info", "Выберите изменённые фрагменты заново")
		return
	end
	local draft = trim(s.draft)
	if draft == "" then
		cx:toast("info", "Напишите или продиктуйте правку")
		return
	end
	sync_targets(s, cx)
	local target = current_target(s)
	if not target then
		cx:toast("info", "Активный агент не найден", "Откройте рядом AGY/OMP или нажмите Копировать")
		return
	end
	local message = feedback.format_prompt(s)
	if not message then return end

	s.send_seq = (s.send_seq or 0) + 1
	local id = tostring(math.floor(tern.now())) .. "-" .. tostring(s.send_seq)
	local payload = {
		id = id,
		block = cx.pane,
		target = target.pane,
		target_label = target.label,
		revision = s.post.revision,
		message = message,
	}
	local ok_write = pcall(tern.fs.write, OUTBOX_DIR .. "/" .. id .. ".json", tern.json.encode(payload))
	if not ok_write then
		cx:toast("error", "Не удалось записать запрос в outbox")
		return
	end

	s.agent_job = {
		id = id,
		target = target.pane,
		target_label = target.label,
		stage = "sending",
		sent_revision = s.post.revision,
		draft = draft,
		started_at = tern.now(),
	}
	s.draft, s.draft_cursor, s.draft_undo = "", 0, {}
	s.marking = false
	blur_composer(s, cx)
end

local function dispatch(s, cx, action, value)
	s.active_at, s.sleeping = tern.now(), false
	s.copied = nil
	if action ~= "ask" then s.ask = nil end
	if s.gate then
		if s.gate.stage == "sending" then return end
		if action == "cancel" then s.gate = nil; return end
		if action == "history" and s.gate.stage == "error" then s.gate = nil; history(s, cx); return end
		local args = delivery.confirm(s, action, value)
		if args then
			cx:save() -- Persist before starting a process that can outlive this VM.
			request(s, cx, "send", args, function(r) delivery.result(s, r) end)
		end
		return
	end
	local p = s.post
	local i = tonumber(value)
	if action == "cancel" then
		if s.voice then
			voice.cancel(s, cx)
			return
		end
		s.sheet, s.pocket, s.ask, s.marking = nil, nil, nil, false
		blur_composer(s, cx)
	elseif action == "history" then
		voice.cancel(s, cx)
		blur_composer(s, cx)
		s.pocket = nil
		history(s, cx)
	elseif s.sheet then return
	elseif action == "viewport" then s.viewport = s.viewport == "mobile" and "desktop" or "mobile"
	elseif action == "theme" then s.theme = s.theme == "dark" and "light" or "dark"
	elseif action == "fold" then s.show_fold = not s.show_fold
	elseif action == "spoiler" then s.reveal = not s.reveal
	elseif action == "copy" and s.copies[value] and not s.block_copy and not s.loading then
		cx:copy(s.copies[value]); cx:toast("success", "Скопировано")
	elseif action == "pocket" then
		if s.pocket == value then s.pocket = nil else s.pocket = value end
	elseif action == "lint" then s.pocket = "lint"
	elseif action == "reload" then prepare(s, cx)
	elseif action == "ask" and delivery.ready(s) then
		voice.cancel(s, cx)
		blur_composer(s, cx)
		s.pocket, s.notice = nil, nil
		if delivery.verified(s) and tern.now() - s.checked_at < 30000 then
			delivery.open(s)
		else
			s.ask = s.generation
			verify(s, cx)
		end
	elseif action == "topics" and not s.pending then
		local generation = s.generation
		s.pocket, s.topics = "topics", nil
		request(s, cx, "topics", {}, function(r)
			if generation ~= s.generation then return end
			s.topics = r.ok and r.topics or {}
		end)
	elseif action == "cycle_agent" then
		sync_targets(s, cx)
		cycle_target(s)
	elseif action == "voice_toggle" and feedback.composer_open(s) then
		voice.toggle(s, cx, alive, function(text)
			feedback.append_voice(s, text)
			focus_composer(s, cx)
		end)
	elseif action == "send_agent" then
		submit_agent(s, cx)
	elseif not p or s.loading then return
	elseif feedback.handle(s, cx, action, value) then
		if action == "mark" then
			sync_targets(s, cx)
		end
		if feedback.composer_open(s) then
			focus_composer(s, cx)
		else
			voice.cancel(s, cx)
			blur_composer(s, cx)
		end
		return
	elseif not s.pending then
		if action == "series" and p.series and p.series.items[i] then
			voice.cancel(s, cx)
			blur_composer(s, cx)
			s.path = p.series.items[i].source_path
			s.overrides, s.history, s.post, s.topics = {}, nil, nil, nil
			s.reveal, s.marking, s.marks, s.slides = false, false, {}, {}
			s.draft, s.draft_cursor, s.draft_undo, s.agent_job = "", 0, {}, nil
		elseif action == "topic" and s.topics and s.topics[i] then
			s.overrides.project = s.topics[i].project
			s.overrides.create_topic = s.topics[i].will_create_topic == true
			s.overrides.topic_title = s.topics[i].topic_title or ""
			s.topics = nil
		elseif action == "silent" then s.overrides.silent = not p.meta.silent
		elseif action == "privacy" then s.overrides.privacy = p.meta.privacy == "public" and "internal" or "public"
		elseif action == "reset" then s.overrides = {}
		else return end
		s.pocket = nil
		prepare(s, cx)
	end
end

local shortcuts = { m = "viewport", t = "theme", f = "fold", l = "lint", r = "reload" }
tern.block.define("preview", {
	font = "sans",
	features = { "edit", "undo" },
	init = function(cx, args, saved)
		local old = type(saved) == "table" and saved or {}
		local arg_origin = args and tonumber(args[2]) or nil
		local s = {
			path = old.path or (args and args[1]) or "",
			origin_pane = arg_origin or old.origin_pane,
			target_pane = arg_origin or old.target_pane or old.origin_pane,
			targets = {},
			viewport = old.viewport or "mobile",
			theme = old.theme or "dark",
			show_fold = old.show_fold ~= false,
			media = {},
			copies = {},
			overrides = old.overrides or {},
			generation = 0,
			pending = old.pending,
			wave = "a",
			marks = {},
			draft = "",
			draft_cursor = 0,
			draft_undo = {},
			composer_id = COMPOSER_ID,
			composer_focused = false,
			send_seq = 0,
			active_at = tern.now(),
			changed = {},
		}
		sync_targets(s, cx)
		poll_agent_bridge(s, cx)
		if s.path ~= "" then prepare(s, cx); watch(s, cx) else s.notice = "Выберите манифест через Telegram Post: Preview file" end
		return s
	end,
	title = function(s) return "TG · " .. (s.path:match("[^/]+$") or "Preview") end,
	save = function(s)
		return {
			path = s.path,
			origin_pane = s.origin_pane,
			target_pane = s.target_pane,
			viewport = s.viewport,
			theme = s.theme,
			show_fold = s.show_fold,
			overrides = s.overrides,
			pending = s.pending,
		}
	end,
	view = panel.view,
	key = function(s, key, cx)
		if key.name == "escape" or (key.name == "enter" and s.gate and s.gate.stage == "success") then
			dispatch(s, cx, "cancel")
			return true
		end
		if s.gate or s.sheet then return true end
		if feedback.composer_open(s) then
			s.active_at, s.sleeping = tern.now(), false
			local res = feedback.handle_key(s, key)
			if res == "submit" then
				submit_agent(s, cx)
			end
			return true
		end
		local act = shortcuts[key.name]
		if not act or key.ctrl or key.meta or key.alt then return false end
		dispatch(s, cx, act)
		return true
	end,
	event = function(s, ev, cx)
		if ev.ev == "action" then
			dispatch(s, cx, ev.act, ev.value)
		elseif ev.ev == "focus" and type(ev.id) == "string" and not s.gate and not s.sheet then
			if feedback.composer_open(s) and (ev.id == s.composer_id or ev.id:match("%.prompt$")) then
				s.composer_id = ev.id
				s.composer_focused = true
				cx:frame({ { "focus", ev.id } })
			end
		elseif ev.ev == "edit" and feedback.composer_open(s) and not s.gate and not s.sheet then
			s.active_at, s.sleeping = tern.now(), false
			feedback.apply_edit(s, ev)
		elseif ev.ev == "undo" and feedback.composer_open(s) and not s.gate and not s.sheet then
			s.active_at, s.sleeping = tern.now(), false
			feedback.undo(s)
		elseif ev.ev == "change" and ev.id and tonumber(ev.value) then
			local group = ev.id:match("slides_(%x+)$")
			if group and s.slides then s.slides[group] = tonumber(ev.value) + 1 end
		end
	end,
})
