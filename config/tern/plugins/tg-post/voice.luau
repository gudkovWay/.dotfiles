--!nonstrict
-- Local voice dictation via tern-voice-dictate -> tern-companion (/v1/stt + /v1/rewrite).
-- Keeps bearer auth, recorder lifecycle, and companion HTTP strictly outside Luau.
local M = {}

local SOFT_LIMIT_MS = 55000
local HARD_TIMEOUT_MS = 60000
local START_TIMEOUT_MS = 5000
local STOP_TIMEOUT_MS = 5000
local TRANSCRIBE_TIMEOUT_MS = 65000

local active_by_pane = {}
local seq = 0

local function voice_dir()
	local dir = tern.plugin.data .. "/voice"
	pcall(tern.fs.mkdir, dir)
	return dir
end

local function trim(text)
	return (tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function voice_cli()
	local override = tern.getenv("TG_POST_VOICE_CLI")
	if type(override) == "string" and override ~= "" then
		return override
	end
	local home = tern.getenv("HOME") or ""
	return home .. "/.local/bin/tern-voice-dictate"
end

local function compact_utf8(text, max_chars)
	local clean = trim((tostring(text or ""):gsub("%s+", " ")))
	if clean == "" then return "" end
	local cut = utf8.offset(clean, max_chars + 1)
	if cut and cut <= #clean then
		return clean:sub(1, cut - 1) .. "…"
	end
	return clean
end

local function build_context(s)
	local p = s.post
	local repo = trim(p and p.meta and p.meta.project or "")
	local title = compact_utf8(p and p.title or "", 120)
	local parts = {}
	if title ~= "" then
		table.insert(parts, "Пост: " .. title)
	end
	local marks = s.marks or {}
	for i = 1, math.min(#marks, 3) do
		local label = compact_utf8(marks[i] and marks[i].label or "", 96)
		if label ~= "" then
			table.insert(parts, "[" .. tostring(i) .. "] " .. label)
		end
	end
	local context = compact_utf8(table.concat(parts, " | "), 360)
	return {
		repo = repo,
		pane_title = title,
		context = context,
	}
end

local function cancel_timers(session)
	if not session then return end
	if session.tick_timer then pcall(function() session.tick_timer:cancel() end) end
	if session.limit_timer then pcall(function() session.limit_timer:cancel() end) end
	if session.hard_timer then pcall(function() session.hard_timer:cancel() end) end
	session.tick_timer, session.limit_timer, session.hard_timer = nil, nil, nil
end

local function cleanup_files(session)
	if not session then return end
	if session.pid_path then pcall(tern.fs.remove, session.pid_path) end
	if session.audio_path then pcall(tern.fs.remove, session.audio_path) end
end

local function stop_and_cleanup(pid_path, audio_path)
	if pid_path and tern.fs.exists(pid_path) then
		local ok = pcall(tern.process.run, { voice_cli(), "stop", "--pid", pid_path }, { timeout_ms = 2500 }, function()
			if pid_path then pcall(tern.fs.remove, pid_path) end
			if audio_path then pcall(tern.fs.remove, audio_path) end
		end)
		if not ok then
			pcall(tern.fs.remove, pid_path)
			if audio_path then pcall(tern.fs.remove, audio_path) end
		end
	else
		if pid_path then pcall(tern.fs.remove, pid_path) end
		if audio_path then pcall(tern.fs.remove, audio_path) end
	end
end

local function decode_json(stdout)
	if type(stdout) ~= "string" or stdout == "" then return nil end
	local ok, data = pcall(tern.json.decode, stdout)
	if ok and type(data) == "table" then return data end
	return nil
end

function M.elapsed_label(session)
	if not session or session.stage ~= "recording" then return "" end
	local secs = math.max(0, math.floor((tern.now() - (session.started_at or tern.now())) / 1000))
	return string.format("%d:%02d", math.floor(secs / 60), secs % 60)
end

function M.cancel(s, cx)
	local session = s.voice
	if not session then return end
	session.cancelled = true
	cancel_timers(session)
	s.voice = nil
	if cx and cx.pane and active_by_pane[cx.pane] == session then
		active_by_pane[cx.pane] = nil
	end
	if session.started or (session.pid_path and tern.fs.exists(session.pid_path)) then
		stop_and_cleanup(session.pid_path, session.audio_path)
	elseif not session.starting then
		cleanup_files(session)
	end
end

function M.stop(s, cx)
	local session = s.voice
	if not session or session.stage ~= "recording" or session.stopping then return end
	session.stopping = true
	if session.tick_timer then pcall(function() session.tick_timer:cancel() end); session.tick_timer = nil end
	if session.limit_timer then pcall(function() session.limit_timer:cancel() end); session.limit_timer = nil end
	if session.started and type(session.finish_stop) == "function" then
		session.finish_stop()
	end
end

function M.toggle(s, cx, alive, on_text)
	if s.voice then
		if s.voice.stage == "recording" then
			M.stop(s, cx)
		end
		return
	end
	seq = seq + 1
	local dir = voice_dir()
	local id = tostring(cx.pane or 0) .. "-" .. tostring(math.floor(tern.now())) .. "-" .. tostring(seq)
	local session = {
		id = id,
		stage = "recording",
		started_at = tern.now(),
		audio_path = dir .. "/rec_" .. id .. ".pcm",
		pid_path = dir .. "/rec_" .. id .. ".pid",
		starting = true,
		started = false,
		stopping = false,
		stop_called = false,
		cancelled = false,
		ended = false,
	}
	s.voice = session
	if cx.pane then active_by_pane[cx.pane] = session end

	local function fail_toast(level, title, detail)
		if alive(cx) then
			cx:toast(level, title, detail)
			cx:render()
		end
	end

	local function clear_session()
		cancel_timers(session)
		if s.voice == session then s.voice = nil end
		if cx.pane and active_by_pane[cx.pane] == session then
			active_by_pane[cx.pane] = nil
		end
	end

	local function run_transcribe()
		if session.cancelled or not alive(cx) or s.voice ~= session then
			cleanup_files(session)
			if cx.pane and active_by_pane[cx.pane] == session then active_by_pane[cx.pane] = nil end
			return
		end

		local ctx = build_context(s)
		local args = {
			voice_cli(),
			"transcribe",
			"--pcm", session.audio_path,
			"--mode", "code_prompt",
			"--harness", "tg-post",
		}
		if ctx.repo ~= "" then
			table.insert(args, "--repo")
			table.insert(args, ctx.repo)
		end
		if ctx.pane_title ~= "" then
			table.insert(args, "--pane-title")
			table.insert(args, ctx.pane_title)
		end
		if ctx.context ~= "" then
			table.insert(args, "--context")
			table.insert(args, ctx.context)
		end

		local ok_tx = pcall(tern.process.run, args, { timeout_ms = TRANSCRIBE_TIMEOUT_MS }, function(res)
			session.ended = true
			cleanup_files(session)

			if session.cancelled or not alive(cx) or s.voice ~= session then
				if cx.pane and active_by_pane[cx.pane] == session then active_by_pane[cx.pane] = nil end
				return
			end
			clear_session()

			if res.timed_out then
				fail_toast("error", "Таймаут распознавания", "Проверьте tern-companion.service")
				return
			end

			local payload = decode_json(res.stdout)
			if not payload then
				fail_toast("error", "Некорректный ответ STT", "Код выхода " .. tostring(res.status))
				return
			end

			if not payload.ok then
				local err = tostring(payload.error or res.status)
				if err == "audio_too_short" or err == "pcm_not_found" then
					fail_toast("info", "Запись пуста", "Удерживайте запись чуть дольше")
				elseif err == "stt_busy" or err == "busy" or payload.status == 429 then
					fail_toast("info", "Распознавание занято", "Повторите через пару секунд")
				elseif err == "missing_token_file" or err == "empty_token_file" or err == "unauthorized" then
					fail_toast("error", "Нет доступа к tern-companion", "Проверьте ~/.config/tern-companion/token")
				elseif err == "unreachable" or err == "stt_unavailable" or err == "timeout" then
					fail_toast("error", "Локальный STT недоступен", "Проверьте tern-companion.service")
				else
					fail_toast("error", "Ошибка распознавания", err)
				end
				return
			end

			local text = trim(payload.text)
			if payload.noSpeech or text == "" then
				fail_toast("info", "Речь не распознана")
				return
			end

			on_text(text)
			if payload.rewriteError then
				cx:toast("info", "Вставлен сырой текст", "Улучшение недоступно (" .. tostring(payload.rewriteError) .. ")")
			end
			cx:render()
		end)

		if not ok_tx then
			cleanup_files(session)
			clear_session()
			fail_toast("error", "Не удалось запустить tern-voice-dictate")
		end
	end

	session.finish_stop = function()
		if session.stop_called or session.cancelled then return end
		session.stop_called = true
		session.stage = "transcribing"
		if alive(cx) then cx:render() end

		local ok_stop = pcall(tern.process.run,
			{ voice_cli(), "stop", "--pid", session.pid_path },
			{ timeout_ms = STOP_TIMEOUT_MS },
			function()
				if session.hard_timer then
					pcall(function() session.hard_timer:cancel() end)
					session.hard_timer = nil
				end
				run_transcribe()
			end
		)
		if not ok_stop then
			if session.hard_timer then
				pcall(function() session.hard_timer:cancel() end)
				session.hard_timer = nil
			end
			cleanup_files(session)
			clear_session()
			fail_toast("error", "Не удалось остановить запись голоса")
		end
	end

	local function schedule_tick()
		session.tick_timer = tern.timer(1000, function()
			if session.cancelled or session.ended or session.stage ~= "recording" or s.voice ~= session or not alive(cx) then return end
			cx:render()
			schedule_tick()
		end)
	end
	schedule_tick()

	session.limit_timer = tern.timer(SOFT_LIMIT_MS, function()
		if not session.cancelled and not session.ended and s.voice == session then
			M.stop(s, cx)
		end
	end)

	session.hard_timer = tern.timer(HARD_TIMEOUT_MS, function()
		if not session.cancelled and not session.ended and s.voice == session and session.stage == "recording" then
			M.cancel(s, cx)
			fail_toast("info", "Запись остановлена", "Превышен лимит 60 секунд")
		end
	end)

	local ok_start = pcall(tern.process.run,
		{ voice_cli(), "start", "--pcm", session.audio_path, "--pid", session.pid_path },
		{ timeout_ms = START_TIMEOUT_MS },
		function(res)
			session.starting = false
			local payload = decode_json(res.stdout)

			if session.cancelled or not alive(cx) or s.voice ~= session then
				stop_and_cleanup(session.pid_path, session.audio_path)
				if cx.pane and active_by_pane[cx.pane] == session then active_by_pane[cx.pane] = nil end
				return
			end

			if res.timed_out or not payload or not payload.ok then
				local err = payload and tostring(payload.error or "") or ""
				cleanup_files(session)
				clear_session()
				if res.status == 127 or err == "recorder_not_found" then
					fail_toast("error", "Микрофон недоступен", "Не найден pw-record или arecord")
				else
					fail_toast("error", "Не удалось запустить запись голоса", err ~= "" and err or nil)
				end
				return
			end

			session.started = true
			session.pid = payload.pid
			if session.stopping then
				session.finish_stop()
			else
				cx:render()
			end
		end
	)

	if not ok_start then
		session.starting = false
		cleanup_files(session)
		clear_session()
		fail_toast("error", "Не удалось запустить tern-voice-dictate")
	end
end

function M.cleanup_all()
	for pane, session in pairs(active_by_pane) do
		session.cancelled = true
		cancel_timers(session)
		stop_and_cleanup(session.pid_path, session.audio_path)
		active_by_pane[pane] = nil
	end
end

return M
