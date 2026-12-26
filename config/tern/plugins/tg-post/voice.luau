--!nonstrict
-- Local voice dictation via PipeWire/ALSA raw 16kHz mono s16le -> GigaAM HTTP STT.
local M = {}

local DEFAULT_STT_URL = "http://127.0.0.1:7391/v1/stt"
local MAX_AUDIO_BYTES = 7 * 1024 * 1024
local SOFT_LIMIT_MS = 55000
local HARD_TIMEOUT_MS = 60000
local STT_TIMEOUT_MS = 35000

local RECORDER_SCRIPT = [[
set -eu
out="$1"
pidf="$2"
custom="${3:-}"
if [ -n "$custom" ]; then
  if [ -x "$custom" ] || command -v "$custom" >/dev/null 2>&1; then
    "$custom" --rate 16000 --channels 1 --format s16 --container raw "$out" >/dev/null 2>&1 &
  else
    exit 127
  fi
elif command -v pw-record >/dev/null 2>&1; then
  pw-record --rate 16000 --channels 1 --format s16 --container raw "$out" >/dev/null 2>&1 &
elif command -v arecord >/dev/null 2>&1; then
  arecord -q -t raw -f S16_LE -r 16000 -c 1 "$out" >/dev/null 2>&1 &
else
  exit 127
fi
rec=$!
printf '%s\n' "$rec" > "$pidf"
trap 'kill -TERM "$rec" 2>/dev/null || true' INT TERM
wait "$rec" 2>/dev/null || true
]]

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

local function stt_url()
	local env = tern.getenv("TG_POST_STT_URL")
	if type(env) == "string" and env:match("^https?://") then
		return env
	end
	return DEFAULT_STT_URL
end

local function cleanup_files(session)
	if not session then return end
	if session.pid_path then pcall(tern.fs.remove, session.pid_path) end
	if session.audio_path then pcall(tern.fs.remove, session.audio_path) end
end

local function read_pid(pid_path)
	if not pid_path or not tern.fs.exists(pid_path) then return nil end
	local ok, raw = pcall(tern.fs.read, pid_path, 64)
	if not ok or type(raw) ~= "string" then return nil end
	return raw:match("^(%d+)")
end

local function signal_recorder(session, attempt)
	if not session or session.ended then return end
	local pid = read_pid(session.pid_path)
	if pid then
		pcall(tern.process.run, { "/usr/bin/kill", "-TERM", pid }, { timeout_ms = 2000 }, function() end)
		return
	end
	local tries = attempt or 0
	if tries < 12 then
		tern.timer(40, function() signal_recorder(session, tries + 1) end)
	end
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
	if session.tick_timer then pcall(function() session.tick_timer:cancel() end) end
	if session.limit_timer then pcall(function() session.limit_timer:cancel() end) end
	if session.stage == "recording" then
		signal_recorder(session, 0)
	end
	s.voice = nil
	if cx and cx.pane then active_by_pane[cx.pane] = nil end
	if session.stage ~= "recording" then cleanup_files(session) end
end

function M.stop(s, cx)
	local session = s.voice
	if not session or session.stage ~= "recording" or session.stopping then return end
	session.stopping = true
	if session.tick_timer then pcall(function() session.tick_timer:cancel() end) end
	if session.limit_timer then pcall(function() session.limit_timer:cancel() end) end
	signal_recorder(session, 0)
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
		stopping = false,
		cancelled = false,
		ended = false,
	}
	s.voice = session
	if cx.pane then active_by_pane[cx.pane] = session end

	local function schedule_tick()
		session.tick_timer = tern.timer(1000, function()
			if session.cancelled or session.ended or s.voice ~= session or not alive(cx) then return end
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

	local function fail_toast(level, title, detail)
		if alive(cx) then
			cx:toast(level, title, detail)
			cx:render()
		end
	end

	local custom_recorder = tern.getenv("TG_POST_RECORDER") or ""
	local ok_start = pcall(tern.process.run,
		{ "/bin/sh", "-c", RECORDER_SCRIPT, "tg-post-voice", session.audio_path, session.pid_path, custom_recorder },
		{ timeout_ms = HARD_TIMEOUT_MS },
		function(res)
			session.ended = true
			if session.tick_timer then pcall(function() session.tick_timer:cancel() end) end
			if session.limit_timer then pcall(function() session.limit_timer:cancel() end) end
			if session.pid_path then pcall(tern.fs.remove, session.pid_path) end

			local bytes = ""
			if session.audio_path and tern.fs.exists(session.audio_path) then
				local ok_read, data = pcall(tern.fs.read, session.audio_path, MAX_AUDIO_BYTES)
				if ok_read and type(data) == "string" then bytes = data end
				pcall(tern.fs.remove, session.audio_path)
			end

			if session.cancelled or not alive(cx) or s.voice ~= session then
				if cx.pane and active_by_pane[cx.pane] == session then active_by_pane[cx.pane] = nil end
				return
			end

			if res.status == 127 then
				s.voice = nil
				active_by_pane[cx.pane] = nil
				fail_toast("error", "Микрофон недоступен", "Не найден pw-record или arecord")
				return
			end

			if #bytes % 2 == 1 then bytes = bytes:sub(1, #bytes - 1) end
			if #bytes < 640 then
				s.voice = nil
				active_by_pane[cx.pane] = nil
				local detail = res.status ~= 0 and "Проверьте микрофон и PipeWire" or "Удерживайте запись чуть дольше"
				fail_toast("info", "Запись пуста", detail)
				return
			end

			session.stage = "transcribing"
			cx:render()

			local ok_fetch = pcall(tern.fetch, stt_url(), {
				method = "POST",
				headers = { ["Content-Type"] = "audio/pcm; rate=16000; channels=1" },
				body = bytes,
				timeout_ms = STT_TIMEOUT_MS,
			}, function(reply)
				if session.cancelled or not alive(cx) or s.voice ~= session then
					if cx.pane and active_by_pane[cx.pane] == session then active_by_pane[cx.pane] = nil end
					return
				end
				s.voice = nil
				active_by_pane[cx.pane] = nil

				if reply.error or reply.status == 0 then
					fail_toast("error", "Локальный STT недоступен", "Проверьте tern-companion-stt.service")
					return
				end

				local ok_json, payload = pcall(tern.json.decode, reply.body or "")
				if not ok_json or type(payload) ~= "table" then
					fail_toast("error", "Некорректный ответ STT", "HTTP " .. tostring(reply.status))
					return
				end

				if reply.status == 429 or payload.error == "stt_busy" then
					fail_toast("info", "Распознавание занято", "Повторите через пару секунд")
					return
				end

				if not payload.ok then
					fail_toast("error", "Ошибка распознавания", tostring(payload.error or reply.status))
					return
				end

				local text = trim(payload.text)
				if payload.noSpeech or text == "" then
					fail_toast("info", "Речь не распознана")
					return
				end

				on_text(text)
				cx:render()
			end)

			if not ok_fetch then
				s.voice = nil
				active_by_pane[cx.pane] = nil
				fail_toast("error", "Не удалось подключиться к STT")
			end
		end
	)

	if not ok_start then
		if session.tick_timer then pcall(function() session.tick_timer:cancel() end) end
		if session.limit_timer then pcall(function() session.limit_timer:cancel() end) end
		cleanup_files(session)
		s.voice = nil
		if cx.pane then active_by_pane[cx.pane] = nil end
		fail_toast("error", "Не удалось запустить запись голоса")
	end
end

function M.cleanup_all()
	for pane, session in pairs(active_by_pane) do
		session.cancelled = true
		if session.tick_timer then pcall(function() session.tick_timer:cancel() end) end
		if session.limit_timer then pcall(function() session.limit_timer:cancel() end) end
		if session.stage == "recording" then
			local pid = read_pid(session.pid_path)
			if pid then
				pcall(tern.process.run, { "/usr/bin/kill", "-TERM", pid }, { timeout_ms = 1000 }, function() end)
			end
		end
		cleanup_files(session)
		active_by_pane[pane] = nil
	end
end

return M
