--!nonstrict
local delivery = require("./delivery")
local panel = require("./panel")
local feedback = require("./feedback")
local home = tern.getenv("HOME") or ""
local root = tern.getenv("REMOTE_AI_MANAGE_DIR") or (home .. "/dev/qol/workflow/remote-ai-manage")
local cli = { root .. "/.venv/bin/python", "-m", "remote.rich_post_cli" }

local function alive(cx)
	for _, pane in ipairs(tern.pane.list()) do
		if pane.pane == cx.pane then return true end
	end
	return false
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
			s.sleeping, s.active_at = false, tern.now()
			s.wave = s.wave == "a" and "b" or "a"
			tern.timer(1550, function()
				if alive(cx) and generation == s.generation then s.changed = {}; cx:render() end
			end)
		end
		verify(s, cx)
	end)
end

-- One stat process for the whole graph. Never reread large media on idle ticks.
-- Compare with the CLI's actual sample, not a new baseline taken after prepare.
local function watch(s, cx)
	local function tick()
		if not alive(cx) then return end
		local post = s.post
		tern.timer(post and post.ok and 900 or 3500, tick)
		if not s.sleeping and tern.now() - s.active_at > 60000 and not s.pending and not s.gate
			and not s.checking and not s.notice and not s.verify_error and delivery.ready(s) then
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
		s.sheet, s.pocket, s.ask, s.marking = nil, nil, nil, false
	elseif action == "history" then s.pocket = nil; history(s, cx)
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
	elseif not p or s.loading then return
	elseif feedback.handle(s, cx, action, value) then return
	elseif not s.pending then
		if action == "series" and p.series and p.series.items[i] then
			s.path = p.series.items[i].source_path
			s.overrides, s.history, s.post, s.topics = {}, nil, nil, nil
			s.reveal, s.marking, s.marks, s.slides = false, false, {}, {}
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
	init = function(cx, args, saved)
		local old = type(saved) == "table" and saved or {}
		local s = { path = old.path or args[1] or "", viewport = old.viewport or "mobile", theme = old.theme or "dark",
			show_fold = old.show_fold ~= false, media = {}, copies = {}, overrides = old.overrides or {},
			generation = 0, pending = old.pending, wave = "a", marks = {}, active_at = tern.now(), changed = {} }
		if s.path ~= "" then prepare(s, cx); watch(s, cx) else s.notice = "Выберите манифест через Telegram Post: Preview file" end
		return s
	end,
	title = function(s) return "TG · " .. (s.path:match("[^/]+$") or "Preview") end,
	save = function(s)
		return { path = s.path, viewport = s.viewport, theme = s.theme, show_fold = s.show_fold,
			overrides = s.overrides, pending = s.pending }
	end,
	view = panel.view,
	key = function(s, key, cx)
		if key.name == "escape" or (key.name == "enter" and s.gate and s.gate.stage == "success") then
			dispatch(s, cx, "cancel")
			return true
		end
		if s.gate or s.sheet then return true end
		local act = shortcuts[key.name]
		if not act or key.ctrl or key.meta or key.alt then return false end
		dispatch(s, cx, act)
		return true
	end,
	event = function(s, ev, cx)
		if ev.ev == "action" then dispatch(s, cx, ev.act, ev.value) end
		if ev.ev == "change" and ev.id and tonumber(ev.value) then
			local group = ev.id:match("slides_(%x+)$")
			if group and s.slides then s.slides[group] = tonumber(ev.value) + 1 end
		end
	end,
})
