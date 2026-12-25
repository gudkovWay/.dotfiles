--!nonstrict
local delivery = require("./delivery")
local panel = require("./panel")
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
	if s.busy then return end
	args.protocol, args.op = 1, op
	if op ~= "topics" and not (op == "history" and args.operation_id) then args.source_path = s.path end
	if op ~= "history" and op ~= "topics" then args.overrides = s.overrides end
	s.busy = op
	local function finish(result)
		if not alive(cx) then return end
		s.busy = nil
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
	local opts = { cwd = root, stdin = tern.json.encode(args), timeout_ms = (op == "send" or op == "dry_run") and 205000 or 25000 }
	local started = pcall(tern.process.run, cli, opts, finish)
	if not started then
		s.busy = nil
		done({ ok = false, status = "rejected", code = "CLI_UNAVAILABLE", error = "Не удалось запустить " .. cli[1] })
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

local function prepare(s, cx)
	if s.busy then return end
	local old = s.post
	delivery.invalidate(s)
	s.notice = s.pending and "Доставка не подтверждена. Проверьте историю операции." or nil
	-- Keep the last frame mounted (scroll, folds, carousel index). While busy
	-- no action can send it; only the new response may restore readiness.
	s.changed = {}
	s.generation = s.generation + 1
	local generation = s.generation
	request(s, cx, "prepare", {}, function(p)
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
		if s.receipt and s.receipt.revision ~= p.revision then s.receipt = nil end
		loadMedia(s, cx, p)
		if old and old.revision ~= p.revision then
			local prev = {}
			for _, b in ipairs(old.blocks) do prev[b.key] = tern.json.encode(b) end
			for _, b in ipairs(p.blocks) do
				if prev[b.key] ~= tern.json.encode(b) then s.changed[b.key] = true end
			end
			if not s.pending then s.notice = "Версия изменилась · выполните dry-run заново" end
			s.wave = s.wave == "a" and "b" or "a"
			tern.timer(1550, function()
				if alive(cx) and generation == s.generation then s.changed = {}; cx:render() end
			end)
		end
	end)
end

-- One stat process for the whole graph. Never reread large media on idle ticks.
-- Compare with the CLI's actual sample, not a new baseline taken after prepare.
local function watch(s, cx)
	local function tick()
		if not alive(cx) then return end
		local post = s.post
		tern.timer(post and post.ok and 900 or 3500, tick)
		if s.busy or s.polling then return end
		if not post then return end
		if s.media_error then prepare(s, cx); return end
		local args = { "/usr/bin/stat", "-L", "--printf=%s:%.9Y\\n", "--" }
		local deps = post.dependencies or {}
		for _, d in ipairs(deps) do table.insert(args, d.path) end
		if #deps == 0 then return end
		s.polling = true
		local started = pcall(tern.process.run, args, {timeout_ms = 3000}, function(res)
			s.polling = false
			if not alive(cx) or post ~= s.post or s.busy then return end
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

local function editor(s, cx, path, line)
	if path ~= s.path and (not s.post or path ~= s.post.body_path and path ~= s.post.source_path) then return end
	if type(path) ~= "string" or path:sub(1,1) ~= "/" then return end
	local token = tern.sha256(path .. tostring(cx.pane) .. tostring(tern.now()))
	tern.kv.set("source:" .. tostring(cx.pane), {
		token = token, at = os.time(), path = path, line = math.max(1, math.floor(tonumber(line) or 1)),
	})
	cx:open("tg-post-source://" .. token)
end

local function verify(s, cx)
	if not delivery.ready(s) then return end
	s.verified, s.notice = nil, nil
	request(s, cx, "dry_run", {expected_revision = s.post.revision}, function(r)
		s.verified = r
		if r.already_sent and r.revision == s.post.revision then
			s.duplicate = r.revision
			s.receipt = r.existing_receipt or s.receipt
		end
		if not delivery.verified(s) then
			s.verified = nil
			s.notice = (r.code or "DRY_RUN_INVALID") .. " · " .. (r.error or "Демон не подтвердил ревизию и маршрут")
		end
	end)
end

local function history(s, cx)
	request(s, cx, "history", { operation_id = s.pending and s.pending.operation_id, limit = 12 }, function(r)
		if not r.ok then s.notice = r.error; return end
		s.show_history = true
		s.history = r.items or {}
		for _, item in ipairs(s.history) do
			if delivery.settle(s, item.receipt) then break end
			if delivery.matches(s.pending, item) and item.status == "rejected" then
				s.pending = nil
				s.notice = item.error or "Операция отклонена"
			end
		end
	end)
end

local function dispatch(s, cx, action, value)
	if s.busy then return end
	if s.gate then
		if action == "cancel" then s.gate = nil; return end
		local args = delivery.confirm(s, action, value)
		if args then
			-- A VM reload loses the callback, not the process. Preserve its identity first.
			cx:save()
			request(s, cx, "send", args, function(r) delivery.result(s, r) end)
		end
		return
	end
	local p = s.post
	local i = tonumber(value)
	if action == "editor" then editor(s, cx, p and p.body_path or s.path, 1)
	elseif action == "manifest" then editor(s, cx, s.path, 1)
	elseif action == "diag" and p and p.diagnostics[i] then
		local source = p.diagnostics[i].source or {}
		editor(s, cx, source.path or p.body_path, source.line)
	elseif action == "view" then s.view_open = not s.view_open
	elseif action == "fold" then s.show_fold = not s.show_fold
	elseif action == "viewport" then s.viewport = s.viewport == "mobile" and "desktop" or "mobile"
	elseif action == "theme" then
		s.theme = s.theme == "dark" and "light" or "dark"
		s.wipe = (s.wipe or 0) + 1
		local epoch = s.wipe
		tern.timer(560, function() if alive(cx) and s.wipe == epoch then s.wipe = nil; cx:render() end end)
	elseif action == "lint" then s.show_lint = not s.show_lint
	elseif action == "spoiler" then s.reveal = not s.reveal
	elseif action == "copy" and s.copies[value] then cx:copy(s.copies[value]); cx:toast("success", "Скопировано")
	elseif action == "history" then history(s, cx)
	elseif action == "hide_history" then s.show_history = false
	elseif action == "reload" then prepare(s, cx)
	elseif action == "dry" then verify(s, cx)
	elseif action == "ask" then delivery.open(s)
	elseif action == "topics" then
		if s.topics then s.topics = nil; return end
		request(s, cx, "topics", {}, function(r)
			if r.ok then s.topics = r.topics or {} else s.notice = r.error end
		end)
	elseif p and not s.pending then
		if action == "series" and p.series and p.series.items[i] then
			s.path = p.series.items[i].source_path
			s.overrides, s.history, s.receipt, s.post, s.topics = {}, nil, nil, nil, nil
			s.show_history, s.reveal = false, false
		elseif action == "topic" and s.topics and s.topics[i] then
			s.overrides.project = s.topics[i].project
			s.overrides.create_topic = s.topics[i].will_create_topic == true
			s.overrides.topic_title = s.topics[i].topic_title or ""
			s.topics = nil
		elseif action == "silent" then s.overrides.silent = not p.meta.silent
		elseif action == "privacy" then s.overrides.privacy = p.meta.privacy == "public" and "internal" or "public"
		elseif action == "reset" then s.overrides = {}
		else return end
		prepare(s, cx)
	end
end

local shortcuts = { e = "editor", m = "viewport", t = "theme", f = "fold", l = "lint", r = "reload", d = "dry" }
tern.block.define("preview", {
	font = "sans",
	init = function(cx, args, saved)
		local old = type(saved) == "table" and saved or {}
		local s = { path = old.path or args[1] or "", viewport = old.viewport or "mobile", theme = old.theme or "dark",
			show_fold = old.show_fold ~= false, media = {}, copies = {}, overrides = old.overrides or {},
			generation = 0, pending = old.pending, wave = "a" }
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
		if s.gate then
			if key.name == "escape" or (key.name == "enter" and s.gate.stage == "success") then dispatch(s, cx, "cancel") end
			return true
		end
		if key.name == "escape" then s.view_open, s.show_history, s.topics = false, false, nil; return true end
		local act = shortcuts[key.name]
		if not act or key.ctrl or key.meta or key.alt then return false end
		dispatch(s, cx, act)
		return true
	end,
	event = function(s, ev, cx)
		if ev.ev == "action" then dispatch(s, cx, ev.act, ev.value) end
	end,
})
