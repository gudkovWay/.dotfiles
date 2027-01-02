-- Live Antigravity /swarm Mission Control host plugin for Tern (Desktop + Android).
-- Flipped Variant B: Sidebar Left (~42%) + Dark-Ember Hive Mission Control Right (~58%).
-- Reads ~/.gemini/antigravity-cli/brain/<id>/.system_generated/swarm/{swarm,plan,members}.json,
-- board.jsonl, and bounded member transcript.jsonl directly via tern.fs without external processes.

local ui = tern.ui
local bees = require("./bees")
local hive = require("./hive_render")

local HOME = tern.getenv("HOME") or ""
local BRAIN_DIR = HOME ~= "" and (HOME .. "/.gemini/antigravity-cli/brain") or ""

local ACTIVE_POLL_MS = 2000
local IDLE_POLL_MS = 5000
local BACKGROUND_POLL_MS = 15000
local PRIMARY_BOARD_FALLBACK_MS = 20000
local DISCOVERY_OPEN_MS = 15000
local DISCOVERY_IDLE_MS = 30000
local TRANSCRIPT_POLL_MS = 3000
local IDLE_TRANSCRIPT_POLL_MS = 12000
local REPLAY_STEP_MS = 1100

local MAX_FILE_BYTES = 4 * 1024 * 1024
local MAX_TRANSCRIPT_BYTES = 8 * 1024 * 1024
local MAX_IMAGE_BYTES = 8 * 1024 * 1024
local TAIL_SLICE_BYTES = 128 * 1024
local TRANSCRIPT_TAIL_BYTES = 48 * 1024
local MAX_STORED_MESSAGES = 80
local PREVIEW_CHARS = 340
local PREVIEW_LINES = 6
local TX_CACHE_MAX = 256
local FRAME_BLOB_MAX = 48
local HIVE_CACHE_MAX = 48
local ACTIVE_RECENCY_SEC = 6 * 3600
local COORD_ONLY_RECENCY_SEC = 2 * 3600
local LIGHT_PEEK_CREATED_SEC = 24 * 3600
local PICKER_MAX_VISIBLE = 40

local state = {
	initialized = false,
	swarms = {},
	by_id = {},
	cache = {},
	tx_cache = {},
	tx_cache_count = 0,
	last_discovery_ms = 0,
	last_refresh_ms = 0,
	error = nil,
	blocks = {},
	block_states = {},
	block_swarms = {},
	widget_swarm_ref = false,
	widget_sig = "",
	widget_view = nil,
}

local function now_ms()
	return tern.now()
end

local function trim(s)
	if type(s) ~= "string" or s == "" then return "" end
	local first = s:find("%S")
	if not first then return "" end
	local last = #s
	while last >= first do
		local b = s:byte(last)
		if b ~= 32 and b ~= 9 and b ~= 10 and b ~= 13 then
			break
		end
		last = last - 1
	end
	return s:sub(first, last)
end

local function str_field(v)
	if type(v) == "string" then return trim(v) end
	if type(v) == "number" or type(v) == "boolean" then return tostring(v) end
	return ""
end

local function utf8_prefix_bytes(s, max_chars)
	if type(s) ~= "string" or max_chars <= 0 then return "" end
	if #s <= max_chars then return s end
	if utf8 and utf8.offset then
		local ok, pos = pcall(utf8.offset, s, max_chars + 1)
		if ok then
			if not pos then return s end
			return s:sub(1, pos - 1)
		end
	end
	local n = math.min(#s, max_chars)
	while n > 0 do
		local b = s:byte(n)
		if b < 0x80 then
			break
		elseif b >= 0xC0 then
			n = n - 1
			break
		end
		n = n - 1
	end
	return s:sub(1, n)
end

local function truncate(s, max_chars)
	if type(s) ~= "string" or max_chars <= 0 then return "" end
	if #s <= max_chars then return s end
	if utf8 and utf8.offset then
		local ok, over = pcall(utf8.offset, s, max_chars + 1)
		if ok then
			if not over then return s end
			if max_chars == 1 then return "…" end
			local ok2, cut = pcall(utf8.offset, s, max_chars)
			if ok2 and cut then
				return s:sub(1, cut - 1) .. "…"
			end
		end
	end
	return utf8_prefix_bytes(s, math.max(1, max_chars - 1)) .. "…"
end

local function one_line(s, max_chars)
	if type(s) ~= "string" or s == "" or max_chars <= 0 then return "" end
	local first = s:find("%S")
	if not first then return "" end
	local head_limit = math.min(#s, first + max_chars * 6 + 64)
	local head = s:sub(first, head_limit)
	if head_limit < #s then
		local len = #head
		while len > 0 do
			local b = head:byte(len)
			if b < 0x80 then
				break
			elseif b >= 0xC0 then
				len = len - 1
				break
			end
			len = len - 1
		end
		head = head:sub(1, len)
	end
	local flat = trim(head:gsub("[\r\n\t]+", " "):gsub("  +", " "))
	return truncate(flat, max_chars)
end

local function short_model(m)
	if type(m) ~= "string" or m == "" then return "—" end
	local s = m
	s = s:gsub("^gemini%-4%-", "")
	s = s:gsub("^gemini%-", "")
	s = s:gsub("^openai%-codex/", "")
	s = s:gsub("^anthropic/", "")
	return s
end

local function short_time(t)
	if type(t) ~= "string" or t == "" then return "" end
	local hms = t:match("(%d%d:%d%d:%d%d)")
	if hms then return hms:sub(1, 5) end
	local hm = t:match("(%d%d:%d%d)")
	if hm then return hm end
	return truncate(t, 16)
end

local function parse_iso_seconds(ts)
	if type(ts) ~= "string" or ts == "" then return nil end
	local y, mo, d, h, mi, se = ts:match("(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
	if not y then return nil end
	-- Approximate monotonic epoch in seconds (sufficient for relative elapsed diffs).
	local days = (tonumber(y) - 2020) * 365 + (tonumber(mo) - 1) * 30 + (tonumber(d) - 1)
	return ((days * 24 + tonumber(h)) * 60 + tonumber(mi)) * 60 + tonumber(se)
end

local function now_epoch_sec()
	if os and os.time then
		local ok, t = pcall(os.time)
		if ok and type(t) == "number" then return t end
	end
	return 0
end

local function compute_tz_offset_sec()
	if not (os and os.time and os.date) then return 0 end
	local ok, off = pcall(function()
		local now_s = os.time()
		local utc = os.date("!*t", now_s)
		if type(utc) ~= "table" then return 0 end
		local as_local = os.time({
			year = utc.year,
			month = utc.month,
			day = utc.day,
			hour = utc.hour,
			min = utc.min,
			sec = utc.sec,
		})
		if type(as_local) ~= "number" then return 0 end
		return now_s - as_local
	end)
	return (ok and type(off) == "number") and off or 0
end

local TZ_OFFSET_SEC = compute_tz_offset_sec()

-- Parse either UTC ISO-8601 ("2027-01-02T00:20:08Z") or local board.jsonl time
-- ("2027-01-02 04:30:58") into Unix epoch seconds.
local function parse_timestamp_epoch(ts)
	if type(ts) ~= "string" or ts == "" then return nil end
	local y, mo, d, h, mi, se = ts:match("(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
	if not y then return nil end
	local is_utc = ts:sub(-1) == "Z" or ts:find("+00:00", 1, true) ~= nil
	if os and os.time then
		local ok, t = pcall(os.time, {
			year = tonumber(y),
			month = tonumber(mo),
			day = tonumber(d),
			hour = tonumber(h),
			min = tonumber(mi),
			sec = tonumber(se),
		})
		if ok and type(t) == "number" then
			return is_utc and (t + TZ_OFFSET_SEC) or t
		end
	end
	return parse_iso_seconds(ts)
end

local function format_relative_age(age_sec)
	if type(age_sec) ~= "number" or age_sec < 0 or age_sec > 365 * 10 * 86400 then
		return "—"
	end
	if age_sec < 60 then return "now" end
	if age_sec < 3600 then return tostring(math.floor(age_sec / 60)) .. "m" end
	if age_sec < 86400 then return tostring(math.floor(age_sec / 3600)) .. "h" end
	return tostring(math.floor(age_sec / 86400)) .. "d"
end

local function swarm_age_sec(sw, now_s)
	if not sw or not sw.last_activity_ts or sw.last_activity_ts <= 0 then
		return 99999999
	end
	local diff = now_s - sw.last_activity_ts
	return diff < 0 and 0 or diff
end

local function is_swarm_needs_you(sw, now_s)
	if not sw then return false end
	local age = swarm_age_sec(sw, now_s)
	if age > ACTIVE_RECENCY_SEC then return false end
	return (sw.needs_you_count or 0) > 0 or sw.attention ~= nil
end

local function is_swarm_active(sw, now_s)
	if not sw then return false end
	local age = swarm_age_sec(sw, now_s)
	if age > ACTIVE_RECENCY_SEC then return false end
	if is_swarm_needs_you(sw, now_s) then return true end
	if (sw.working or 0) > 0 then return true end
	if (sw.live_workers or 0) > 0 then return true end
	if age <= COORD_ONLY_RECENCY_SEC and (sw.non_killed_all or 0) > 0 then
		return true
	end
	return false
end

local function format_elapsed(sec)
	if not sec or sec < 0 then return "" end
	if sec < 60 then return string.format("%ds", math.floor(sec)) end
	local m = math.floor(sec / 60)
	local s = math.floor(sec % 60)
	if m < 60 then return string.format("%dm %02ds", m, s) end
	local h = math.floor(m / 60)
	return string.format("%dh %02dm", h, m % 60)
end

local function safe_read(path, limit)
	local ok, content = pcall(tern.fs.read, path, limit or MAX_FILE_BYTES)
	if not ok or type(content) ~= "string" then
		return nil
	end
	return content
end

local function safe_json(text)
	if type(text) ~= "string" or text == "" then return nil end
	local ok, data = pcall(tern.json.decode, text)
	if ok and type(data) == "table" then
		return data
	end
	return nil
end

local function image_mime_for_path(path)
	if type(path) ~= "string" or path == "" then return nil end
	if BRAIN_DIR == "" then return nil end
	if path:sub(1, #BRAIN_DIR + 1) ~= (BRAIN_DIR .. "/") then return nil end
	if path:find("..", 1, true) then return nil end
	local lower = path:lower()
	if lower:sub(-4) == ".png" then return "image/png" end
	if lower:sub(-4) == ".jpg" or lower:sub(-5) == ".jpeg" then return "image/jpeg" end
	if lower:sub(-5) == ".webp" then return "image/webp" end
	return nil
end

-- Bug 2 fix: derive working vs waiting accurately from phase + wake_mode.
local function normalize_member_state(m)
	if type(m) ~= "table" then return "waiting" end
	if m.killed == true then return "killed" end
	local phase = string.upper(tostring(m.phase or ""))
	local desired = string.upper(tostring(m.desired_state or ""))
	if phase == "KILLED" or desired == "KILLED" then return "killed" end
	if phase == "STOPPED" then return "stopped" end
	local wake = string.lower(tostring(m.wake_mode or ""))
	if phase == "WORKING" then
		return "working"
	end
	if phase == "RUNNING" then
		if wake == "working" then
			return "working"
		end
		return "waiting"
	end
	return "waiting"
end

local STATE_ORDER = {
	needs_you = 0,
	working = 1,
	waiting = 2,
	stopped = 3,
	killed = 4,
}

-- Bounded tail read of a non-killed member's transcript.jsonl to extract live activity,
-- step count, and elapsed time. Strictly throttled & cached per conversation_id.
local function read_member_transcript(conv_id, now_t, fallback_start_ts, poll_ms)
	if type(conv_id) ~= "string" or conv_id == "" or BRAIN_DIR == "" then
		return nil
	end
	local cached = state.tx_cache[conv_id]
	local ttl = poll_ms or TRANSCRIPT_POLL_MS
	if cached and (now_t - cached.checked_ms) < ttl then
		return cached.info
	end
	local path = BRAIN_DIR .. "/" .. conv_id .. "/.system_generated/logs/transcript.jsonl"
	local raw = safe_read(path, MAX_TRANSCRIPT_BYTES)
	if not raw or raw == "" then
		if not state.tx_cache[conv_id] then
			if state.tx_cache_count >= TX_CACHE_MAX then
				state.tx_cache = {}
				state.tx_cache_count = 0
			end
			state.tx_cache_count = state.tx_cache_count + 1
		end
		state.tx_cache[conv_id] = { checked_ms = now_t, len = 0, tail = "", info = nil }
		return nil
	end
	local len = #raw
	local tail_sig = len > 96 and raw:sub(-96) or raw
	if cached and cached.len == len and cached.tail == tail_sig then
		cached.checked_ms = now_t
		return cached.info
	end

	-- Grab first timestamp from head line for elapsed calculation.
	local first_nl = raw:find("\n", 1, true)
	local first_line = first_nl and raw:sub(1, first_nl - 1) or raw
	local first_ts = first_line:match('"created_at"%s*:%s*"([^"]+)"') or fallback_start_ts

	local slice = raw
	if len > TRANSCRIPT_TAIL_BYTES then
		slice = raw:sub(-TRANSCRIPT_TAIL_BYTES)
		local nl = slice:find("\n", 1, true)
		if nl then slice = slice:sub(nl + 1) end
	end

	local lines = {}
	for line in slice:gmatch("[^\r\n]+") do
		if line:sub(1, 1) == "{" then
			lines[#lines + 1] = line
		end
	end

	local steps = 0
	local last_ts = nil
	local activity = ""
	local activity_kind = "idle"

	for i = #lines, 1, -1 do
		local item = safe_json(lines[i])
		if item then
			local si = tonumber(item.step_index)
			if si and si > steps then steps = si end
			if not last_ts and type(item.created_at) == "string" then
				last_ts = item.created_at
			end
			if activity == "" and type(item.tool_calls) == "table" and #item.tool_calls > 0 then
				local tc = item.tool_calls[#item.tool_calls]
				if type(tc) == "table" then
					local args = type(tc.args) == "table" and tc.args or {}
					local summary = str_field(args.toolSummary)
					local tname = str_field(tc.name)
					if summary ~= "" then
						activity = summary
					elseif tname ~= "" then
						local p = str_field(args.Path)
						if p ~= "" then
							local base = p:match("[^/]+$") or p
							activity = tname .. " · " .. base
						else
							activity = tname
						end
					end
					if activity ~= "" then
						activity_kind = "tool"
					end
				end
			end
			if activity == "" and type(item.thinking) == "string" and trim(item.thinking) ~= "" then
				local first_sentence = trim(item.thinking):match("^([^\n%.!?]+)") or item.thinking
				activity = one_line(first_sentence, 72)
				activity_kind = "thinking"
			end
			if steps > 0 and activity ~= "" and last_ts then
				break
			end
		end
	end

	if steps == 0 then steps = #lines end
	local elapsed_str = ""
	local t0 = parse_iso_seconds(first_ts)
	local t1 = parse_iso_seconds(last_ts)
	if t0 and t1 and t1 >= t0 then
		elapsed_str = format_elapsed(t1 - t0)
	end

	local info = {
		steps = steps,
		elapsed = elapsed_str,
		activity = one_line(activity, 84),
		activity_kind = activity_kind,
		last_ts = last_ts or "",
	}
	if not state.tx_cache[conv_id] then
		if state.tx_cache_count >= TX_CACHE_MAX then
			state.tx_cache = {}
			state.tx_cache_count = 0
		end
		state.tx_cache_count = state.tx_cache_count + 1
	end
	state.tx_cache[conv_id] = { checked_ms = now_t, len = len, tail = tail_sig, info = info }
	return info
end

-- Extract @mentions, #seq citations, Screenshot: lines, and post kind from board.jsonl.
local function parse_message_enrich(seq, agent, text, time_str, member_names)
	local mentions = {}
	local mention_seen = {}
	for m in text:gmatch("@([%w_%-]+)") do
		if m ~= agent and not mention_seen[m] then
			if m == "all" or m == "coordinator" or member_names[m] then
				mention_seen[m] = true
				mentions[#mentions + 1] = m
			end
		end
	end

	local cites = {}
	local cite_seen = {}
	for num in text:gmatch("#(%d+)") do
		local n = tonumber(num)
		if n and n > 0 and n < seq and not cite_seen[n] then
			cite_seen[n] = true
			cites[#cites + 1] = n
			if #cites >= 4 then break end
		end
	end

	-- Extract Screenshot: <abs_path> | <caption?> lines and strip them from clean body.
	local screenshots = {}
	local body_lines = {}
	for line in (text .. "\n"):gmatch("(.-)\n") do
		local rest = line:match("^%s*[Ss][Cc][Rr][Ee][Ee][Nn][Ss][Hh][Oo][Tt]%s*:%s*(.+)$")
		if rest then
			local raw_path, cap = rest:match("^([^|]+)|(.*)$")
			if not raw_path then
				raw_path = rest
				cap = ""
			end
			raw_path = trim(raw_path):gsub("^`", ""):gsub("`$", "")
			cap = trim(cap)
			local mime = image_mime_for_path(raw_path)
			if mime then
				local fname = raw_path:match("[^/]+$") or "frame"
				screenshots[#screenshots + 1] = {
					seq = seq,
					agent = agent,
					time = time_str,
					path = raw_path,
					mime = mime,
					caption = cap ~= "" and cap or fname,
					filename = fname,
				}
			else
				body_lines[#body_lines + 1] = line
			end
		else
			body_lines[#body_lines + 1] = line
		end
	end
	local clean_text = trim(table.concat(body_lines, "\n"))
	if clean_text == "" and #screenshots > 0 then
		clean_text = screenshots[1].caption
	end

	local lower = clean_text:lower()
	local is_stall = lower:find("%[stall%]") ~= nil or lower:find("%[blocked%]") ~= nil
		or lower:find("needs[_%-%s]you") ~= nil
	local is_done = lower:match("^%s*@[%w_%-%s]+%[done%]") ~= nil
		or lower:match("^%s*%*?%*?%[done%]") ~= nil
		or lower:find("%[done%]") ~= nil
	local is_brief = (agent == "coordinator") and (#mentions > 0) and (not is_done) and (#clean_text >= 80)

	local kind = "post"
	if is_stall then
		kind = "needs"
	elseif is_done then
		kind = "done"
	elseif is_brief then
		kind = "brief"
	end

	return {
		seq = seq,
		agent = agent,
		text = text,
		clean_text = clean_text,
		time = time_str,
		mentions = mentions,
		cites = cites,
		screenshots = screenshots,
		kind = kind,
		is_done = is_done,
		is_stall = is_stall,
		is_brief = is_brief,
		thread_id = nil,
	}
end

local function parse_board_tail(raw, member_names)
	if type(raw) ~= "string" or raw == "" then
		return {}, 0, "", {}, {}
	end
	local slice = raw
	if #slice > TAIL_SLICE_BYTES then
		slice = slice:sub(-TAIL_SLICE_BYTES)
		local nl = slice:find("\n", 1, true)
		if nl then
			slice = slice:sub(nl + 1)
		end
	end

	local msgs = {}
	for line in slice:gmatch("[^\r\n]+") do
		if line:sub(1, 1) == "{" then
			local item = safe_json(line)
			if item and item.seq ~= nil then
				local seq = tonumber(item.seq) or 0
				local agent = tostring(item.agent or "?")
				local text = tostring(item.text or "")
				local tm = tostring(item.time or "")
				msgs[#msgs + 1] = parse_message_enrich(seq, agent, text, tm, member_names)
			end
		end
	end

	-- Preserve evidence preceding the first seekable post in the bounded
	-- tail. A later message must not make a delivered worker start flying.
	local earlier = {}
	if #msgs > MAX_STORED_MESSAGES then
		local trimmed = {}
		local start = #msgs - MAX_STORED_MESSAGES + 1
		for i = 1, start - 1 do
			local msg = msgs[i]
			if msg.is_done then earlier[msg.agent] = msg.seq end
		end
		for i = start, #msgs do
			trimmed[#trimmed + 1] = msgs[i]
		end
		msgs = trimmed
	end

	local frames = {}
	for _, m in ipairs(msgs) do
		for _, sc in ipairs(m.screenshots) do
			frames[#frames + 1] = sc
		end
	end
	for i, f in ipairs(frames) do
		if #frames >= 3 and i == 1 then
			f.label = "Before #" .. tostring(f.seq)
		elseif #frames >= 3 and i == #frames then
			f.label = "Now #" .. tostring(f.seq)
		elseif #frames == 2 and i == 1 then
			f.label = "Before #" .. tostring(f.seq)
		elseif #frames == 2 and i == 2 then
			f.label = "Now #" .. tostring(f.seq)
		else
			f.label = "#" .. tostring(f.seq) .. " (" .. tostring(i) .. ")"
		end
	end

	local head = 0
	local last_time = ""
	if #msgs > 0 then
		head = msgs[#msgs].seq
		last_time = msgs[#msgs].time
	end
	return msgs, head, last_time, frames, earlier
end

-- Bug 1 fix: parse BOTH modern { goal: { title, line }, tasks: { [agent]: str }, threads: [...] }
-- AND legacy { goal: str, groups: [...] } cleanly without ever emitting "table: 0x...".
local function parse_plan(plan_doc, messages, earlier)
	local out = {
		goal_title = "",
		goal_line = "",
		tasks = {},
		threads = {},
		task_total = 0,
		task_done = 0,
	}
	if type(plan_doc) ~= "table" then
		return out
	end

	-- Goal: table { title, line } or plain string.
	if type(plan_doc.goal) == "table" then
		out.goal_title = str_field(plan_doc.goal.title)
		out.goal_line = str_field(plan_doc.goal.line)
	elseif type(plan_doc.goal) == "string" then
		out.goal_title = trim(plan_doc.goal)
	end

	-- Track agents that have posted [done].
	local done_agents = table.clone(earlier)
	for _, msg in ipairs(messages) do
		if msg.is_done then
			done_agents[msg.agent] = true
		end
	end

	-- Modern tasks map: { [agent_name] = description }
	if type(plan_doc.tasks) == "table" then
		for agent, desc in pairs(plan_doc.tasks) do
			local a = str_field(agent)
			if a ~= "" then
				out.tasks[a] = str_field(desc)
			end
		end
	end

	-- Modern threads array
	if type(plan_doc.threads) == "table" and #plan_doc.threads > 0 then
		for i, th in ipairs(plan_doc.threads) do
			if type(th) == "table" then
				local tid = str_field(th.id)
				if tid == "" then tid = "t-" .. tostring(i) end
				local ttitle = str_field(th.title)
				if ttitle == "" then ttitle = tid end
				local tgoal = str_field(th.goal)
				local task_list = {}
				if type(th.tasks) == "table" then
					for _, tn in ipairs(th.tasks) do
						local s = str_field(tn)
						if s ~= "" then
							task_list[#task_list + 1] = s
						end
					end
				end
				local done_n = 0
				for _, tn in ipairs(task_list) do
					if done_agents[tn] then
						done_n = done_n + 1
					end
				end
				out.threads[#out.threads + 1] = {
					id = tid,
					title = ttitle,
					goal = tgoal,
					tasks = task_list,
					done = done_n,
					total = #task_list,
				}
				out.task_total = out.task_total + #task_list
				out.task_done = out.task_done + done_n
			end
		end
	elseif type(plan_doc.groups) == "table" and #plan_doc.groups > 0 then
		-- Legacy groups schema
		for i, g in ipairs(plan_doc.groups) do
			if type(g) == "table" then
				local gname = str_field(g.name)
				if gname == "" then gname = "Group " .. tostring(i) end
				local owner = str_field(g.owner)
				local status = str_field(g.status)
				local task_list = {}
				if type(g.tasks) == "table" then
					for _, tn in ipairs(g.tasks) do
						local s = str_field(tn)
						if s ~= "" then
							local maybe_agent = s:match("^([%w_%-]+)%s*:")
							task_list[#task_list + 1] = maybe_agent or s
						end
					end
				elseif owner ~= "" and owner ~= "—" then
					task_list[1] = owner
				end
				local is_done = (status == "done")
				local total_n = math.max(1, #task_list)
				local done_n = is_done and total_n or 0
				if not is_done and #task_list > 0 then
					for _, tn in ipairs(task_list) do
						if done_agents[tn] then
							done_n = done_n + 1
						end
					end
				end
				out.threads[#out.threads + 1] = {
					id = "g-" .. tostring(i),
					title = gname,
					goal = str_field(g.summary),
					tasks = task_list,
					done = done_n,
					total = total_n,
					status = status,
				}
				out.task_total = out.task_total + total_n
				out.task_done = out.task_done + done_n
			end
		end
	end

	return out
end

local function parse_and_cache_swarm(conv_id, swarm_meta, members_raw, plan_raw, board_raw, t, read_tx)
	local members_doc = safe_json(members_raw) or {}
	local plan_doc = safe_json(plan_raw)

	local raw_members = type(members_doc.members) == "table" and members_doc.members or {}
	local member_names = {}
	for name in pairs(raw_members) do
		member_names[tostring(name)] = true
	end

	local messages, head, last_post_time, frames, earlier = parse_board_tail(board_raw, member_names)

	local created_at = tostring(swarm_meta.created_at or "")
	local members = {}
	local members_by_name = {}
	local working, waiting, stopped, killed = 0, 0, 0, 0
	local coord_last_read = head

	for name, info in pairs(raw_members) do
		local n = tostring(name)
		local st = normalize_member_state(info)
		if st == "working" then
			working = working + 1
		elseif st == "waiting" then
			waiting = waiting + 1
		elseif st == "stopped" then
			stopped = stopped + 1
		else
			killed = killed + 1
		end
		local role = tostring((type(info) == "table" and info.role) or (n == "coordinator" and "coordinator" or "worker"))
		local model = type(info) == "table" and (info.applied_model or info.model or info.desired_model) or ""
		local ws = type(info) == "table" and tostring(info.workspace_mode or "inherit") or "inherit"
		local last_read = type(info) == "table" and (tonumber(info.last_read_seq) or 0) or 0
		local m_conv_id = type(info) == "table" and str_field(info.conversation_id) or ""
		if n == "coordinator" then
			coord_last_read = last_read
		end
		local tx = nil
		if read_tx and st ~= "killed" and m_conv_id ~= "" then
			local is_hot = (st == "working") or (n == "coordinator")
			local tx_ttl = is_hot and TRANSCRIPT_POLL_MS or IDLE_TRANSCRIPT_POLL_MS
			tx = read_member_transcript(m_conv_id, t, created_at, tx_ttl)
		elseif st ~= "killed" and m_conv_id ~= "" and state.tx_cache[m_conv_id] then
			tx = state.tx_cache[m_conv_id].info
		end
		local mem = {
			name = n,
			role = role,
			state = st,
			is_needs = false,
			model = tostring(model or ""),
			short_model = short_model(tostring(model or "")),
			workspace = ws,
			last_read_seq = last_read,
			unread = math.max(0, head - last_read),
			conversation_id = m_conv_id,
			steps = tx and tx.steps or 0,
			elapsed = tx and tx.elapsed or "",
			activity = tx and tx.activity or "",
			activity_kind = tx and tx.activity_kind or "idle",
			thread_id = nil,
		}
		members[#members + 1] = mem
		members_by_name[n] = mem
	end

	-- Detect live attention / needs_you items:
	-- 1. Any message with kind=="needs" ([stall]/[blocked]) from a live member without a later coordinator reply.
	-- 2. Or a recent question directed at @coordinator from a non-killed worker without a later coordinator reply.
	local last_coord_seq = 0
	for _, msg in ipairs(messages) do
		if msg.agent == "coordinator" then
			last_coord_seq = msg.seq
		end
	end
	local attention = nil
	for i = #messages, 1, -1 do
		local msg = messages[i]
		local mem = members_by_name[msg.agent]
		if msg.seq > last_coord_seq and msg.agent ~= "coordinator" and mem and mem.state ~= "killed" then
			local mentions_coord = false
			for _, mt in ipairs(msg.mentions) do
				if mt == "coordinator" then mentions_coord = true; break end
			end
			local asks_q = mentions_coord and not msg.is_done and msg.clean_text:find("?", 1, true) ~= nil
			if msg.is_stall or asks_q then
				msg.kind = "needs"
				mem.is_needs = true
				if not attention then
					attention = {
						seq = msg.seq,
						agent = msg.agent,
						summary = one_line(msg.clean_text, 64),
					}
				end
			end
		end
	end

	local plan = parse_plan(plan_doc, messages, earlier)

	-- Map each member & message to its thread_id.
	local agent_thread = {}
	for _, th in ipairs(plan.threads) do
		for _, tn in ipairs(th.tasks) do
			if not agent_thread[tn] then
				agent_thread[tn] = th.id
			end
		end
	end
	for _, mem in ipairs(members) do
		mem.thread_id = agent_thread[mem.name]
	end
	for _, msg in ipairs(messages) do
		if agent_thread[msg.agent] then
			msg.thread_id = agent_thread[msg.agent]
		else
			for _, mt in ipairs(msg.mentions) do
				if agent_thread[mt] then
					msg.thread_id = agent_thread[mt]
					break
				end
			end
		end
	end

	-- Fallback activity strings when transcript is unavailable.
	for _, mem in ipairs(members) do
		if mem.activity == "" then
			if mem.is_needs and attention and attention.agent == mem.name then
				mem.activity = "Waiting on @coordinator (#" .. tostring(attention.seq) .. ")"
			elseif plan.tasks[mem.name] and plan.tasks[mem.name] ~= "" then
				mem.activity = one_line(plan.tasks[mem.name], 72)
			elseif mem.name == "coordinator" then
				mem.activity = mem.unread > 0
					and ("Standing by · " .. tostring(mem.unread) .. " unread")
					or "Coordinating swarm"
			elseif mem.state == "killed" then
				mem.activity = "Retired"
			elseif mem.state == "working" then
				mem.activity = "Working…"
			else
				mem.activity = "Standing by"
			end
		end
	end

	table.sort(members, function(a, b)
		local ka = a.is_needs and 0 or (STATE_ORDER[a.state] or 9)
		local kb = b.is_needs and 0 or (STATE_ORDER[b.state] or 9)
		if ka ~= kb then return ka < kb end
		if a.role ~= b.role then
			if a.role == "coordinator" then return true end
			if b.role == "coordinator" then return false end
		end
		if a.last_read_seq ~= b.last_read_seq then
			return a.last_read_seq > b.last_read_seq
		end
		return a.name < b.name
	end)

	local title = trim(tostring(members_doc.title or ""))
	if title == "" and plan.goal_title ~= "" then
		title = plan.goal_title
	end
	if title == "" then
		title = "Swarm " .. conv_id:sub(1, 8)
	end

	local sort_time = last_post_time ~= "" and last_post_time or created_at:gsub("T", " "):gsub("Z$", "")
	local created_ts = parse_timestamp_epoch(created_at) or 0
	local last_post_ts = parse_timestamp_epoch(last_post_time) or 0
	local last_activity_ts = math.max(created_ts, last_post_ts)

	local alive_workers = 0
	local live_workers = 0
	local non_killed_all = 0
	local needs_you_count = 0
	for _, m in ipairs(members) do
		if m.state ~= "killed" then
			non_killed_all = non_killed_all + 1
			if m.role ~= "coordinator" then
				alive_workers = alive_workers + 1
				if m.name ~= "monitor" then
					live_workers = live_workers + 1
				end
			end
			if m.is_needs then
				needs_you_count = needs_you_count + 1
			end
		end
	end
	if needs_you_count == 0 and attention ~= nil then
		needs_you_count = 1
	end

	local board_len = #board_raw
	local board_tail = board_len > 128 and board_raw:sub(-128) or board_raw
	-- Equal counters do not imply the same assignments or titles.
	local previous = state.cache[conv_id]
	local unchanged = previous and previous.is_full and previous.members_raw == members_raw
		and previous.plan_raw == plan_raw and previous.board_len == board_len and previous.board_tail == board_tail
	if not unchanged then state.revision = (state.revision or 0) + 1 end
	local etag = unchanged and previous.data.etag or conv_id .. ":" .. tostring(state.revision)

	local data = {
		id = conv_id,
		short_id = conv_id:sub(1, 8),
		is_full = true,
		etag = etag,
		title = title,
		created_at = created_at,
		last_post_time = last_post_time,
		last_activity_ts = last_activity_ts,
		sort_time = sort_time,
		head = head,
		coord_last_read = coord_last_read,
		coord_unread = math.max(0, head - coord_last_read),
		members = members,
		members_by_name = members_by_name,
		working = working,
		waiting = waiting,
		stopped = stopped,
		killed = killed,
		alive_workers = alive_workers,
		live_workers = live_workers,
		non_killed_all = non_killed_all,
		needs_you_count = needs_you_count,
		attention = attention,
		plan = plan,
		messages = messages,
		earlier = earlier,
		frames = frames,
	}

	state.cache[conv_id] = {
		swarm_meta = swarm_meta,
		is_full = true,
		members_raw = members_raw,
		plan_raw = plan_raw,
		board_len = board_len,
		board_tail = board_tail,
		last_checked_ms = t,
		last_board_ms = t,
		last_tx_ms = read_tx and t or 0,
		data = data,
	}
	return data
end

-- Fast reverse-scan of the tail of board.jsonl for lightweight candidate swarms
-- (extracts true head, last_post_time, and unresolved attention without full parse).
local function peek_board_tail(board_raw, members_by_name)
	if type(board_raw) ~= "string" or board_raw == "" then
		return 0, "", nil
	end
	local slice = board_raw
	if #slice > 32768 then
		slice = slice:sub(-32768)
		local nl = slice:find("\n", 1, true)
		if nl then slice = slice:sub(nl + 1) end
	end
	local lines = {}
	for line in slice:gmatch("[^\r\n]+") do
		if line:sub(1, 1) == "{" then
			lines[#lines + 1] = line
		end
	end
	if #lines == 0 then
		return 0, "", nil
	end
	local head = 0
	local last_time = ""
	local attention = nil
	for i = #lines, 1, -1 do
		local item = safe_json(lines[i])
		if item and item.seq ~= nil then
			local seq = tonumber(item.seq) or 0
			local agent = tostring(item.agent or "")
			local tm = tostring(item.time or "")
			if head == 0 then
				head = seq
				last_time = tm
			end
			if agent == "coordinator" then
				break
			end
			local mem = members_by_name[agent]
			if not attention and mem and mem.state ~= "killed" then
				local text = tostring(item.text or "")
				local lower = text:lower()
				local is_stall = lower:find("%[stall%]") ~= nil or lower:find("%[blocked%]") ~= nil
					or lower:find("needs[_%-%s]you") ~= nil
				local is_done = lower:match("^%s*@[%w_%-%s]+%[done%]") ~= nil
					or lower:match("^%s*%*?%*?%[done%]") ~= nil
					or lower:find("%[done%]") ~= nil
				local mentions_coord = text:find("@coordinator", 1, true) ~= nil
				local asks_q = mentions_coord and not is_done and text:find("?", 1, true) ~= nil
				if is_stall or asks_q then
					attention = {
						seq = seq,
						agent = agent,
						summary = one_line(text, 64),
					}
				end
			end
		end
	end
	return head, last_time, attention
end

-- Lightweight metadata-only parse (swarm.json + members.json, plus tail peek when candidate)
-- for non-open historical swarms. Avoids full-parsing 60+ dead boards so ticks stay < 50 ms.
local function parse_and_cache_light(conv_id, swarm_meta, members_raw, board_peek_fn, t)
	local members_doc = safe_json(members_raw) or {}
	local raw_members = type(members_doc.members) == "table" and members_doc.members or {}
	local created_at = tostring(swarm_meta.created_at or "")
	local members = {}
	local members_by_name = {}
	local working, waiting, stopped, killed = 0, 0, 0, 0
	local head_hint = 0
	local coord_last_read = 0

	for name, info in pairs(raw_members) do
		local n = tostring(name)
		local st = normalize_member_state(info)
		if st == "working" then
			working = working + 1
		elseif st == "waiting" then
			waiting = waiting + 1
		elseif st == "stopped" then
			stopped = stopped + 1
		else
			killed = killed + 1
		end
		local role = tostring((type(info) == "table" and info.role) or (n == "coordinator" and "coordinator" or "worker"))
		local model = type(info) == "table" and (info.applied_model or info.model or info.desired_model) or ""
		local last_read = type(info) == "table" and (tonumber(info.last_read_seq) or 0) or 0
		if last_read > head_hint then head_hint = last_read end
		if n == "coordinator" then coord_last_read = last_read end
		local m_conv_id = type(info) == "table" and str_field(info.conversation_id) or ""
		local mem = {
			name = n,
			role = role,
			state = st,
			is_needs = false,
			model = tostring(model or ""),
			short_model = short_model(tostring(model or "")),
			workspace = type(info) == "table" and tostring(info.workspace_mode or "inherit") or "inherit",
			last_read_seq = last_read,
			unread = 0,
			conversation_id = m_conv_id,
			steps = 0,
			elapsed = "",
			activity = st == "killed" and "Retired" or (st == "working" and "Working…" or "Standing by"),
			activity_kind = "idle",
			thread_id = nil,
		}
		members[#members + 1] = mem
		members_by_name[n] = mem
	end

	local alive_workers = 0
	local live_workers = 0
	local non_killed_all = 0
	for _, m in ipairs(members) do
		if m.state ~= "killed" then
			non_killed_all = non_killed_all + 1
			if m.role ~= "coordinator" then
				alive_workers = alive_workers + 1
				if m.name ~= "monitor" then
					live_workers = live_workers + 1
				end
			end
		end
	end

	local peek_head, last_post_time, attention = 0, "", nil
	local board_raw = board_peek_fn and board_peek_fn(working, live_workers) or nil
	if type(board_raw) == "string" and board_raw ~= "" then
		peek_head, last_post_time, attention = peek_board_tail(board_raw, members_by_name)
	end
	local head = math.max(head_hint, peek_head)
	local needs_you_count = attention and 1 or 0
	if attention and members_by_name[attention.agent] then
		members_by_name[attention.agent].is_needs = true
	end

	local title = trim(tostring(members_doc.title or ""))
	if title == "" then title = "Swarm " .. conv_id:sub(1, 8) end
	local sort_time = last_post_time ~= "" and last_post_time or created_at:gsub("T", " "):gsub("Z$", "")
	local created_ts = parse_timestamp_epoch(created_at) or 0
	local last_post_ts = parse_timestamp_epoch(last_post_time) or 0
	local last_activity_ts = math.max(created_ts, last_post_ts)

	local data = {
		id = conv_id,
		short_id = conv_id:sub(1, 8),
		is_full = false,
		etag = conv_id .. ":light:" .. tostring(head) .. ":" .. tostring(working) .. ":" .. tostring(waiting) .. ":" .. tostring(killed) .. ":" .. tostring(needs_you_count),
		title = title,
		created_at = created_at,
		last_post_time = last_post_time,
		last_activity_ts = last_activity_ts,
		sort_time = sort_time,
		head = head,
		coord_last_read = coord_last_read,
		coord_unread = math.max(0, head - coord_last_read),
		members = members,
		members_by_name = members_by_name,
		working = working,
		waiting = waiting,
		stopped = stopped,
		killed = killed,
		alive_workers = alive_workers,
		live_workers = live_workers,
		non_killed_all = non_killed_all,
		needs_you_count = needs_you_count,
		attention = attention,
		plan = { goal_title = "", goal_line = "", tasks = {}, threads = {}, task_total = 0, task_done = 0 },
		messages = {},
		frames = {},
	}

	state.cache[conv_id] = {
		swarm_meta = swarm_meta,
		is_full = false,
		members_raw = members_raw,
		plan_raw = "",
		board_len = 0,
		board_tail = "",
		last_checked_ms = t,
		last_board_ms = 0,
		last_tx_ms = 0,
		data = data,
	}
	return data
end

local function load_swarm(conv_id, opts)
	local dir = BRAIN_DIR .. "/" .. conv_id .. "/.system_generated/swarm"
	local cached = state.cache[conv_id]
	local force = opts and opts.force == true
	local is_open = opts and opts.is_open == true
	local is_primary = opts and opts.is_primary == true
	local want_full = (opts and opts.full == true) or is_open or is_primary
	local t = (opts and opts.now) or now_ms()
	local now_s = (opts and opts.now_s) or now_epoch_sec()
	local read_tx = is_open or (is_primary and opts and opts.any_open)

	-- Fast path for non-full historical swarms: only check swarm.json + members.json,
	-- and peek board.jsonl tail ONLY when recently created, members changed, or live/working workers exist.
	if not want_full then
		if cached and not force and (t - cached.last_checked_ms) < BACKGROUND_POLL_MS then
			return cached.data, false
		end
		local swarm_meta = cached and cached.swarm_meta or nil
		if not swarm_meta then
			local swarm_raw = safe_read(dir .. "/swarm.json")
			if not swarm_raw then return nil, false end
			swarm_meta = safe_json(swarm_raw) or {}
		end
		local members_raw = safe_read(dir .. "/members.json") or ""
		if cached and cached.members_raw == members_raw then
			cached.last_checked_ms = t
			return cached.data, false
		end
		local created_ts = parse_timestamp_epoch(tostring(swarm_meta.created_at or "")) or 0
		local recently_created = (created_ts > 0 and (now_s - created_ts) <= LIGHT_PEEK_CREATED_SEC)
		local members_changed = (cached ~= nil and cached.members_raw ~= members_raw)
		local function maybe_peek_board(working_n, live_workers_n)
			if recently_created or members_changed or working_n > 0 or live_workers_n > 0 then
				return safe_read(dir .. "/board.jsonl")
			end
			return nil
		end
		return parse_and_cache_light(conv_id, swarm_meta, members_raw, maybe_peek_board, t), true
	end

	-- Full path for active / primary / open swarms.
	if cached and cached.is_full and not force then
		local members_raw = safe_read(dir .. "/members.json") or ""
		local plan_raw = safe_read(dir .. "/plan.json") or ""
		cached.last_checked_ms = t

		local meta_changed = (members_raw ~= cached.members_raw) or (plan_raw ~= cached.plan_raw)
		local tx_due = read_tx and ((t - (cached.last_tx_ms or 0)) >= TRANSCRIPT_POLL_MS)
		local need_board = meta_changed or ((t - cached.last_board_ms) >= PRIMARY_BOARD_FALLBACK_MS)
		if not need_board and not tx_due then
			return cached.data, false
		end

		local board_raw = safe_read(dir .. "/board.jsonl") or ""
		cached.last_board_ms = t
		local board_len = #board_raw
		local board_tail = board_len > 128 and board_raw:sub(-128) or board_raw
		if not meta_changed and not tx_due and board_len == cached.board_len and board_tail == cached.board_tail then
			return cached.data, false
		end
		return parse_and_cache_swarm(conv_id, cached.swarm_meta, members_raw, plan_raw, board_raw, t, read_tx), true
	end

	local swarm_meta = cached and cached.swarm_meta or nil
	if not swarm_meta then
		local swarm_raw = safe_read(dir .. "/swarm.json")
		if not swarm_raw then return nil, false end
		swarm_meta = safe_json(swarm_raw) or {}
	end

	local members_raw = safe_read(dir .. "/members.json") or ""
	local plan_raw = safe_read(dir .. "/plan.json") or ""
	local board_raw = safe_read(dir .. "/board.jsonl") or ""

	local board_len = #board_raw
	local board_tail = board_len > 128 and board_raw:sub(-128) or board_raw

	if cached
		and cached.is_full
		and not read_tx
		and cached.members_raw == members_raw
		and cached.plan_raw == plan_raw
		and cached.board_len == board_len
		and cached.board_tail == board_tail
	then
		cached.last_checked_ms = t
		cached.last_board_ms = t
		return cached.data, false
	end

	return parse_and_cache_swarm(conv_id, swarm_meta, members_raw, plan_raw, board_raw, t, read_tx), true
end

local function has_open_blocks()
	local alive = {}
	local ok, panes = pcall(tern.pane.list)
	if ok and type(panes) == "table" then
		for _, p in ipairs(panes) do
			alive[p.pane] = true
		end
	end
	local any = false
	for id, block_cx in pairs(state.blocks) do
		if block_cx and (not ok or alive[block_cx.pane]) then
			any = true
		else
			state.blocks[id] = nil
			state.block_states[id] = nil
			state.block_swarms[id] = nil
		end
	end
	return any
end

local function primary_swarm()
	return state.swarms[1]
end

local function classify_swarms(now_s)
	local active_list = {}
	local needs_list = {}
	for _, s in ipairs(state.swarms) do
		if is_swarm_active(s, now_s) then
			active_list[#active_list + 1] = s
		end
		if is_swarm_needs_you(s, now_s) then
			needs_list[#needs_list + 1] = s
		end
	end
	return active_list, needs_list
end

local function effective_board_filter(bstate, active_count)
	if bstate.board_filter == "active" or bstate.board_filter == "needs_you" or bstate.board_filter == "all" then
		return bstate.board_filter
	end
	return active_count > 0 and "active" or "all"
end

local function filter_boards(filter_mode, search_query, now_s)
	local active_list, needs_list = classify_swarms(now_s)
	local base_list
	if filter_mode == "active" then
		base_list = active_list
	elseif filter_mode == "needs_you" then
		base_list = needs_list
	else
		base_list = state.swarms
	end
	local q = trim(search_query or ""):lower()
	if q == "" then
		return base_list, active_list, needs_list
	end
	local out = {}
	for _, s in ipairs(base_list) do
		local hay = (s.title .. " " .. s.id .. " " .. s.short_id):lower()
		if hay:find(q, 1, true) then
			out[#out + 1] = s
		end
	end
	return out, active_list, needs_list
end

local function widget_summary(now_s)
	local sw = primary_swarm()
	if not sw then
		return "Swarm · —", "muted", 0
	end
	local active_list, needs_list = classify_swarms(now_s)
	local active_n = #active_list
	if active_n >= 2 then
		local total_w = 0
		for _, s in ipairs(active_list) do
			total_w = total_w + (s.working or 0)
		end
		if #needs_list > 0 then
			return string.format("Swarm · %d active · !%d", active_n, #needs_list), "warn", 1
		end
		if total_w > 0 then
			return string.format("Swarm · %d swarms · %dw", active_n, total_w), "accent", 1
		end
		return string.format("Swarm · %d active · #%d", active_n, sw.head), "muted", 0.5
	end
	if is_swarm_needs_you(sw, now_s) and sw.attention then
		return string.format("Swarm · !@%s · #%d", sw.attention.agent, sw.head), "warn", 1
	end
	if is_swarm_active(sw, now_s) and sw.working > 0 then
		return string.format("Swarm · %d run · #%d", sw.working, sw.head), "accent", 1
	end
	if is_swarm_active(sw, now_s) and sw.live_workers > 0 then
		return string.format("Swarm · %d wait · #%d", sw.live_workers, sw.head), "muted", 0.5
	end
	return string.format("Swarm · #%d", sw.head), "muted", 0
end

local function build_widget_card(now_s)
	local rows = {}
	local sw = primary_swarm()
	if not sw then
		rows[#rows + 1] = { heading = true, text = "Antigravity Swarm" }
		rows[#rows + 1] = { text = "Активных роёв пока нет", tone = "muted" }
		rows[#rows + 1] = {
			id = "ctrl",
			label = "Alt+S · клик по виджету",
			text = "",
			tone = "muted",
			actions = {
				{ id = "refresh", label = "Обновить" },
			},
		}
		return rows
	end

	local active_list, needs_list = classify_swarms(now_s)
	local hdr_lbl = "#" .. tostring(sw.head)
	if #active_list >= 2 then
		hdr_lbl = "+" .. tostring(#active_list - 1) .. " active · " .. hdr_lbl
	end
	rows[#rows + 1] = {
		heading = true,
		text = truncate(sw.title, 42),
		label = hdr_lbl,
	}

	if #active_list >= 2 then
		local sum_w = 0
		for _, s in ipairs(active_list) do
			sum_w = sum_w + (s.working or 0)
		end
		rows[#rows + 1] = {
			label = "Активные рои",
			text = string.format("%d active · %d run%s", #active_list, sum_w, #needs_list > 0 and (" · !" .. tostring(#needs_list)) or ""),
			tone = #needs_list > 0 and "warn" or (sum_w > 0 and "accent" or "muted"),
		}
		for i = 1, math.min(4, #active_list) do
			local s = active_list[i]
			local nds = is_swarm_needs_you(s, now_s)
			local age_s = format_relative_age(swarm_age_sec(s, now_s))
			local meta = string.format("%dw/%dwt · #%d · %s", s.working, s.waiting, s.head, age_s)
			if nds then meta = "! · " .. meta end
			rows[#rows + 1] = {
				label = truncate(s.title, 38),
				text = meta,
				tone = nds and "warn" or (s.working > 0 and "accent" or "muted"),
			}
		end
	end

	local status_str = string.format("%d run · %d wait · %d retired", sw.working, sw.waiting, sw.killed)
	rows[#rows + 1] = {
		label = "Ростер",
		text = status_str,
		tone = sw.working > 0 and "accent" or "muted",
	}

	if sw.plan.task_total > 0 then
		local frac = sw.plan.task_done / sw.plan.task_total
		rows[#rows + 1] = {
			label = "План",
			text = string.format("%d/%d задач", sw.plan.task_done, sw.plan.task_total),
			meter = frac,
			tone = sw.plan.task_done == sw.plan.task_total and "accent" or nil,
		}
	end

	if sw.attention then
		rows[#rows + 1] = {
			label = "! @" .. sw.attention.agent,
			text = truncate(sw.attention.summary, 48),
			tone = "warn",
		}
	end

	local shown_members = 0
	for _, m in ipairs(sw.members) do
		local include = m.state ~= "killed" or (sw.working == 0 and sw.waiting == 0 and shown_members < 4)
		if include and #rows < 22 then
			local detail = m.activity ~= "" and one_line(m.activity, 34) or (m.state .. " · #" .. tostring(m.last_read_seq))
			rows[#rows + 1] = {
				label = truncate("@" .. m.name .. " · " .. m.short_model, 52),
				text = detail,
				tone = m.is_needs and "warn" or (m.state == "working" and "accent" or "muted"),
			}
			shown_members = shown_members + 1
			if shown_members >= 6 then break end
		end
	end

	if #sw.messages > 0 and #rows < 27 then
		rows[#rows + 1] = { heading = true, text = "Последние сигналы" }
		local from = math.max(1, #sw.messages - 2)
		for i = #sw.messages, from, -1 do
			if #rows >= 30 then break end
			local msg = sw.messages[i]
			rows[#rows + 1] = {
				label = truncate("#" .. tostring(msg.seq) .. " · @" .. msg.agent, 48),
				text = one_line(msg.clean_text, 54),
				tone = msg.kind == "needs" and "warn" or "muted",
			}
		end
	end

	local time_label = short_time(sw.last_post_time)
	rows[#rows + 1] = {
		id = "ctrl",
		label = "Alt+S · " .. (time_label ~= "" and time_label or sw.short_id),
		text = "",
		tone = "muted",
		actions = {
			{ id = "refresh", label = "Обновить" },
		},
	}
	return rows
end

local function build_widget_view(now_s)
	local t_s = now_s or now_epoch_sec()
	local text, tone, val = widget_summary(t_s)
	return {
		text = text,
		tone = tone,
		value = val,
		command = "plugin.swarm-board.open",
		card = build_widget_card(t_s),
	}
end

local function notify_views(swarms_changed, force)
	local now_s = now_epoch_sec()
	local new_primary = primary_swarm()
	local primary_ref = new_primary or false
	local active_list, needs_list = classify_swarms(now_s)
	local active_parts = { tostring(#active_list), tostring(#needs_list) }
	for i = 1, math.min(4, #active_list) do
		active_parts[#active_parts + 1] = active_list[i].etag
	end
	local sig = table.concat(active_parts, "|")
	if force or state.widget_view == nil or primary_ref ~= state.widget_swarm_ref or sig ~= state.widget_sig then
		state.widget_swarm_ref = primary_ref
		state.widget_sig = sig
		state.widget_view = build_widget_view(now_s)
		tern.chrome.refresh()
	end
	if force or swarms_changed then
		for id, block_cx in pairs(state.blocks) do
			local bstate = state.block_states[id]
			if block_cx then
				-- Avoid interrupting active replay playback unless forced.
				if force or not (bstate and bstate.playing) then
					local ok = pcall(function() block_cx:render() end)
					if not ok then
						state.blocks[id] = nil
						state.block_states[id] = nil
						state.block_swarms[id] = nil
					end
				end
			else
				state.blocks[id] = nil
				state.block_states[id] = nil
				state.block_swarms[id] = nil
			end
		end
	end
end

local function swarm_sort_rank(sw, now_s)
	if not is_swarm_active(sw, now_s) then return 5 end
	local w = (sw.working or 0) > 0
	local nds = is_swarm_needs_you(sw, now_s)
	if w and nds then return 0 end
	if w then return 1 end
	if nds then return 2 end
	if (sw.live_workers or 0) > 0 then return 3 end
	return 4
end

local function sort_swarms(list, now_s)
	local t_s = now_s or now_epoch_sec()
	table.sort(list, function(a, b)
		local ra = swarm_sort_rank(a, t_s)
		local rb = swarm_sort_rank(b, t_s)
		if ra ~= rb then return ra < rb end
		local ta = a.last_activity_ts or 0
		local tb = b.last_activity_ts or 0
		if ta ~= tb then return ta > tb end
		return a.id > b.id
	end)
end

local function refresh_swarms(force_discovery)
	if BRAIN_DIR == "" then
		state.error = "HOME не задан"
		return
	end
	local t = now_ms()
	local now_s = now_epoch_sec()
	local open_swarm_ids = {}
	local any_open = false
	for id, sid in pairs(state.block_swarms) do
		if state.blocks[id] then
			any_open = true
			if sid then open_swarm_ids[sid] = true end
		else
			state.block_swarms[id] = nil
		end
	end
	local discovery_min = any_open and DISCOVERY_OPEN_MS or DISCOVERY_IDLE_MS
	local need_discovery = force_discovery or #state.swarms == 0 or (t - state.last_discovery_ms >= discovery_min)

	local ids = {}
	if need_discovery then
		state.last_discovery_ms = t
		local ok, entries = pcall(tern.fs.list, BRAIN_DIR)
		if not ok or type(entries) ~= "table" then
			local had_swarms = #state.swarms > 0
			state.error = nil
			state.swarms = {}
			state.by_id = {}
			state.initialized = true
			state.last_refresh_ms = t
			notify_views(had_swarms, force_discovery)
			return
		end
		for _, entry in ipairs(entries) do
			if tern.fs.exists(BRAIN_DIR .. "/" .. entry .. "/.system_generated/swarm/swarm.json") then
				ids[#ids + 1] = entry
			end
		end
	else
		for _, s in ipairs(state.swarms) do
			ids[#ids + 1] = s.id
		end
	end

	local list = {}
	local by_id = {}
	local any_changed = false
	-- Pass 1: fast lightweight metadata for all swarms (< 20 ms steady-state across 60+ swarms).
	for _, conv_id in ipairs(ids) do
		local sw, changed = load_swarm(conv_id, {
			force = force_discovery,
			full = false,
			now = t,
			now_s = now_s,
		})
		if sw then
			list[#list + 1] = sw
			by_id[conv_id] = sw
			if changed then any_changed = true end
		end
	end
	sort_swarms(list, now_s)

	-- Pass 2: full parse (plan.json + 128 KiB board.jsonl + transcripts) ONLY for
	-- the primary swarm, any open pane's swarm, and up to 6 active swarms.
	local hot_ids = {}
	if list[1] then hot_ids[list[1].id] = true end
	for sid in pairs(open_swarm_ids) do
		if by_id[sid] then hot_ids[sid] = true end
	end
	local extra_active = 0
	for _, sw in ipairs(list) do
		if is_swarm_active(sw, now_s) and not hot_ids[sw.id] then
			hot_ids[sw.id] = true
			extra_active = extra_active + 1
			if extra_active >= 6 then break end
		end
	end
	local upgraded = false
	for i, sw in ipairs(list) do
		if hot_ids[sw.id] then
			local full_sw, changed = load_swarm(sw.id, {
				force = force_discovery,
				full = true,
				is_open = open_swarm_ids[sw.id] == true,
				is_primary = (i == 1),
				any_open = any_open,
				now = t,
				now_s = now_s,
			})
			if full_sw then
				list[i] = full_sw
				by_id[sw.id] = full_sw
				if changed then
					any_changed = true
					upgraded = true
				end
			end
		end
	end
	if upgraded then
		sort_swarms(list, now_s)
	end

	if need_discovery then
		local live_cids = {}
		for _, sw in ipairs(list) do
			for _, m in ipairs(sw.members) do
				if m.conversation_id ~= "" then
					live_cids[m.conversation_id] = true
				end
			end
		end
		for conv_id in pairs(state.cache) do
			if not by_id[conv_id] then
				state.cache[conv_id] = nil
				any_changed = true
			end
		end
		local tx_kept = 0
		for cid in pairs(state.tx_cache) do
			if not live_cids[cid] then
				state.tx_cache[cid] = nil
			else
				tx_kept = tx_kept + 1
			end
		end
		state.tx_cache_count = tx_kept
	end

	if not any_changed then
		if #list ~= #state.swarms then
			any_changed = true
		else
			for i = 1, #list do
				if list[i] ~= state.swarms[i] then
					any_changed = true
					break
				end
			end
		end
	end

	state.swarms = list
	state.by_id = by_id
	state.initialized = true
	state.error = nil
	state.last_refresh_ms = t
	notify_views(any_changed, force_discovery)
end

-- Prebuild initial widget view so render() is strictly O(1).
state.widget_view = build_widget_view()

tern.chrome.widget("swarm", {
	name = "Swarm Board",
	description = "Живой статус Antigravity /swarm: Hive, воркеры, план и сигналы борды",
	icon = "layers",
	styles = { "text", "ring" },
	render = function()
		return state.widget_view
	end,
})

tern.on("widget_action", function(ev)
	if ev.widget ~= "swarm" then return false end
	if ev.act == "refresh" then
		refresh_swarms(true)
		return true
	end
	return false
end)

-- ---------- Block Helpers ----------

-- Upgrade a lightweight historical swarm to full parse on demand (when viewed or switched to).
local function ensure_swarm_full(conv_id, read_tx)
	if not conv_id then return nil end
	local cur = state.by_id[conv_id]
	if cur and cur.is_full then return cur end
	local sw = load_swarm(conv_id, {
		force = true,
		full = true,
		is_open = true,
		any_open = read_tx == true,
		now = now_ms(),
	})
	if sw then
		state.by_id[conv_id] = sw
		for i, s in ipairs(state.swarms) do
			if s.id == conv_id then
				state.swarms[i] = sw
				break
			end
		end
		return sw
	end
	return cur
end

local function resolve_swarm(bstate, allow_sync_upgrade)
	if bstate.swarm_id and state.by_id[bstate.swarm_id] then
		state.block_swarms[bstate.id] = bstate.swarm_id
		local cur = state.by_id[bstate.swarm_id]
		if cur.is_full or bstate.loading_swarm_id == bstate.swarm_id or not allow_sync_upgrade then
			return cur
		end
		return ensure_swarm_full(bstate.swarm_id, false)
	end
	local sw = state.swarms[1]
	if sw then
		bstate.swarm_id = sw.id
		state.block_swarms[bstate.id] = sw.id
		if sw.is_full or not allow_sync_upgrade then
			return sw
		end
		return ensure_swarm_full(sw.id, false)
	end
	return nil
end

local function first_post(sw)
	return sw.messages[1] and sw.messages[1].seq or sw.head
end

-- Sequence numbers can have gaps; step through actual posts, not integers.
local function step_post(sw, seq, direction)
	local count = #sw.messages
	for i = 1, count do
		local msg = sw.messages[direction > 0 and i or count + 1 - i]
		if (msg.seq - seq) * direction > 0 then return msg.seq end
	end
	return direction > 0 and sw.head or first_post(sw)
end

local function effective_replay_seq(bstate, sw)
	if not sw or sw.head <= 0 then return 0 end
	if bstate.is_live or not bstate.replay_seq then
		return sw.head
	end
	if bstate.replay_seq < first_post(sw) then return first_post(sw) end
	if bstate.replay_seq > sw.head then return sw.head end
	return bstate.replay_seq
end

local function truncate_message_body(text)
	local lines = {}
	local total = 0
	for line in (text .. "\n"):gmatch("(.-)\n") do
		total = total + 1
		if total <= PREVIEW_LINES then
			lines[#lines + 1] = line
		else
			break
		end
	end
	local joined = table.concat(lines, "\n")
	local char_len = #joined
	if utf8 and utf8.len then
		local ok, n = pcall(utf8.len, joined)
		if ok and n then char_len = n end
	end
	local cut = total > PREVIEW_LINES or char_len > PREVIEW_CHARS
	if char_len > PREVIEW_CHARS then
		joined = truncate(joined, PREVIEW_CHARS + 1)
	elseif total > PREVIEW_LINES then
		joined = joined .. "\n…"
	end
	return joined, cut
end

local function get_frame_blob(bstate, cx, frame)
	if not cx or not cx.blob or not frame or not frame.path then return nil end
	bstate.frame_blobs = bstate.frame_blobs or {}
	local hit = bstate.frame_blobs[frame.path]
	if hit ~= nil then
		return hit or nil
	end
	if (bstate.frame_blobs_count or 0) >= FRAME_BLOB_MAX then
		bstate.frame_blobs = {}
		bstate.frame_blobs_count = 0
	end
	local bytes = safe_read(frame.path, MAX_IMAGE_BYTES)
	if not bytes or #bytes == 0 then
		bstate.frame_blobs[frame.path] = false
		bstate.frame_blobs_count = (bstate.frame_blobs_count or 0) + 1
		return nil
	end
	local ok, id = pcall(function()
		return cx:blob(bytes, frame.mime)
	end)
	if ok and id then
		bstate.frame_blobs[frame.path] = id
		bstate.frame_blobs_count = (bstate.frame_blobs_count or 0) + 1
		return id
	end
	bstate.frame_blobs[frame.path] = false
	bstate.frame_blobs_count = (bstate.frame_blobs_count or 0) + 1
	return nil
end

local function bee_image_node(bstate, cx, name, art_state, scale, click_act)
	local blob, w, h = bees.get_bee_blob(bstate, cx, name, art_state, scale)
	if not blob then
		return ui.el("span", { class = "sb-seq-tag", text = "@" .. tostring(name):sub(1, 3) })
	end
	local props = {
		blob = blob,
		w = w,
		h = h,
		alt = "@" .. tostring(name),
		actions = { click = click_act or "noop" },
	}
	return ui.el("div", { class = "sb-bee-img s" .. tostring(scale) }, {
		ui.node("image", props),
	})
end

local function bee_tile_node(bstate, cx, name, art_state, scale, click_act)
	local cls = "sb-bee-tile s" .. tostring(scale) .. " " .. bees.tile_class(name)
	if art_state == "killed" then
		cls = cls .. " retired"
	end
	return ui.el("div", { class = cls }, {
		bee_image_node(bstate, cx, name, art_state, scale, click_act),
	})
end

local function btn(text, act, extra_cls, title, disabled, key)
	local cls = "sb-btn"
	if extra_cls and extra_cls ~= "" then cls = cls .. " " .. extra_cls end
	if disabled then cls = cls .. " disabled" end
	local props = {
		class = cls,
		text = text,
		title = title,
		key = key,
	}
	if not disabled and act then
		props.actions = { click = act }
	end
	return ui.el("button", props)
end

-- During replay only events up to the playhead are evidence. In particular
-- members.json is a live snapshot, not a history of when workers arrived.
local function build_hive_model(bstate, sw, seq)
	local live = bstate.is_live
	local mentions = bstate.graph_mode == "mentions"
	local arrived, done, blocked = table.clone(sw.earlier), table.clone(sw.earlier), {}
	local active_msg, attention
	local mention_counts = {}
	local mention_edges_map = {}

	for _, msg in ipairs(sw.messages) do
		if msg.seq <= seq then
			active_msg = msg
			arrived[msg.agent] = arrived[msg.agent] or msg.seq
			if msg.agent == "coordinator" then
				attention = nil
				table.clear(blocked)
			elseif msg.is_stall or (not msg.is_done and msg.clean_text:find("@coordinator", 1, true) and msg.clean_text:find("?", 1, true)) then
				attention = msg
				blocked[msg.agent] = true
			end
			if msg.is_done then done[msg.agent] = msg.seq end
			for _, mt in ipairs(msg.mentions) do
				if mt ~= "all" and sw.members_by_name[mt] then
					arrived[mt] = arrived[mt] or msg.seq
					if not mentions then continue end
					local key = msg.agent .. "\0" .. mt
					local e = mention_edges_map[key]
					if not e then
						e = { from_name = msg.agent, to_name = mt, weight = 0, last_seq = 0, kind = "mention" }
						mention_edges_map[key] = e
					end
					e.weight = e.weight + 1
					e.last_seq = msg.seq
					if msg.kind == "needs" then
						e.kind = "wait"
					end
					mention_counts[msg.agent] = (mention_counts[msg.agent] or 0) + 1
					mention_counts[mt] = (mention_counts[mt] or 0) + 1
				end
			end
		end
	end

	if live then attention = sw.attention end
	local function needs(m)
		if live then return m.is_needs end
		return blocked[m.name] == true
	end
	local function member_art_at(m)
		if live then return bees.art_state(m.name, m.state, m.is_needs) end
		if needs(m) then return "needs_you" end
		if m.name == "coordinator" then return "landed" end
		return done[m.name] and "parked" or "working"
	end

	local cells, assigned, workers = {}, {}, {}
	local function add_cell(id, title, names, finished, total, first, kind)
		if #cells >= 6 then return end
		local visible, working, warn, fresh, stopped = {}, false, false, false, false
		for _, name in ipairs(names) do
			local m = sw.members_by_name[name]
			local art = member_art_at(m)
			local active = not done[name] and art == "working"
			if active then working = true end
			if done[name] == seq then fresh = true end
			if live and not done[name] and (m.state == "killed" or m.state == "stopped") then stopped = true end
			if needs(m) then warn = true end
			if #visible < 2 then
				visible[#visible + 1] = {
					name = name, art_state = art, is_needs = needs(m),
					active = active, delivered = done[name] ~= nil,
					file = active and (sw.plan.tasks[name] or ""):match("([%w_%-]+%.[%a][%w]+)") or nil,
					label = "@" .. truncate(name, #names > 1 and 9 or 14),
				}
			end
		end
		local sub = string.format("%d/%d", finished, total)
		if kind == "retired" then
			sub = tostring(#names) .. " retired"
		elseif warn then
			kind, sub = "warn", "needs you"
		elseif finished == total and total > 0 then
			kind, sub = "done", sub .. " sealed"
		elseif stopped then
			kind, sub = "warn", sub .. " stopped"
		elseif working then
			kind, sub = "active", sub .. " active"
		else
			kind, sub = "idle", sub .. " waiting"
		end
		cells[#cells + 1] = {
			id = id, title = title, sub = sub, kind = kind, fresh = fresh,
			prog = total > 0 and finished / total or 0,
			selected = bstate.thread_filter == id,
			bees = visible, overflow = #names - #visible,
			building = first == seq and kind == "active",
		}
	end

	local total, finished, started = sw.plan.task_total, 0, 0
	for _, th in ipairs(sw.plan.threads) do
		local names, first, count = {}, nil, 0
		for _, name in ipairs(th.tasks) do
			local m = sw.members_by_name[name]
			assigned[name] = true
			if done[name] then count = count + 1 end
			if arrived[name] then first = math.min(first or seq, arrived[name]) end
			if m and m.role ~= "coordinator" and (live or arrived[name]) then
				names[#names + 1] = name
			end
		end
		if live then count = th.done end
		finished = finished + count
		if first or (live and (#names > 0 or count > 0 or #th.tasks == 0)) then
			started = started + 1
			add_cell(th.id, th.title, names, count, th.total, first)
		end
	end

	local unassigned, retired = {}, {}
	for _, m in ipairs(sw.members) do
		if m.role ~= "coordinator" and (live or arrived[m.name]) then
			workers[#workers + 1] = m
			if not assigned[m.name] then
				local group = live and m.state == "killed" and retired or unassigned
				group[#group + 1] = m.name
			end
		end
	end
	-- Groups outside the six visible slots still contribute to progress.
	if #unassigned > 0 then
		local count = 0
		for _, name in ipairs(unassigned) do
			if done[name] then count = count + 1 end
		end
		add_cell("_active", "Workers", unassigned, count, #unassigned)
		if total == 0 then total, finished = #unassigned, count end
	end
	if #retired > 0 then add_cell("_retired", "Retired", retired, 0, 0, nil, "retired") end

	local planned = #sw.plan.threads
	local complete = total > 0 and finished == total and not attention
	for _, name in ipairs(unassigned) do
		if not done[name] then complete = false end
	end
	for _, cell in ipairs(cells) do
		if cell.kind ~= "done" and cell.kind ~= "retired" then complete = false end
	end
	local phase, caption = 1, sw.plan.goal_line
	if attention then
		phase, caption = 3, "Waiting on @coordinator · @" .. attention.agent
	elseif complete then
		if (not live and active_msg and active_msg.is_done) or (live and bstate.returning == sw.etag) then
			phase, caption = 5, "Returning to the queen"
		else
			phase, caption = 6, string.format("Mission complete · %d/%d done", finished, total)
		end
	elseif #cells == 0 then
		caption = "Coordinator is planning the mission"
	elseif finished > 0 and started == planned and finished * 2 >= total then
		phase, caption = 4, "Collecting findings from the last agents"
	elseif finished == 0 and started < planned and (not active_msg or active_msg.agent == "coordinator") then
		phase, caption = 2, "Building the hive"
	else
		phase, caption = 3, "Collecting findings"
	end
	if phase >= 2 and phase <= 4 and not attention and active_msg then
		local agent = active_msg.agent
		if agent == "coordinator" and #active_msg.mentions > 0 then
			caption = "Delegating to @" .. table.concat(active_msg.mentions, ", @")
		elseif agent ~= "coordinator" then
			caption = "@" .. agent .. " · " .. one_line(active_msg.clean_text, 64)
		end
	end
	local coord = sw.members_by_name.coordinator
	local center = {
		id = "all", title = "Coordinator",
		sub = total > 0 and string.format("%d/%d done", finished, total) or ("#" .. tostring(seq)),
		sub_tone = attention and "warn" or "muted",
		prog = total > 0 and finished / total or 0,
		selected = bstate.agent_filter == "coordinator",
		bee = {
			name = "coordinator", art_state = coord and member_art_at(coord) or "landed",
			is_needs = attention ~= nil, label = "@coordinator",
		},
	}

	-- Mentions graph nodes & edges
	local mentions_nodes = {}
	for _, m in ipairs(workers) do
		if not mentions then break end
		mentions_nodes[#mentions_nodes + 1] = {
			name = m.name,
			art_state = member_art_at(m),
			is_needs = needs(m),
			selected = bstate.agent_filter == m.name,
			count = mention_counts[m.name] or 0,
		}
	end
	local mentions_edges = {}
	for _, e in pairs(mention_edges_map) do
		local kind = e.kind
		if active_msg and e.last_seq == active_msg.seq and kind ~= "wait" then
			kind = "beam"
		end
		mentions_edges[#mentions_edges + 1] = {
			from_name = e.from_name,
			to_name = e.to_name,
			kind = kind,
			weight = e.weight,
		}
	end
	table.sort(mentions_edges, function(a, b)
		if a.from_name ~= b.from_name then return a.from_name < b.from_name end
		return a.to_name < b.to_name
	end)

	if mentions and not attention then
		caption = string.format("Mentions · %d %s · %d %s", #mentions_edges, #mentions_edges == 1 and "link" or "links",
			#workers, #workers == 1 and "agent" or "agents")
	end
	local start = sw.messages[1] and parse_timestamp_epoch(sw.messages[1].time)
	local current = active_msg and parse_timestamp_epoch(active_msg.time)
	local elapsed = start and current and current >= start and current - start
	return {
		mode = bstate.graph_mode, swarm = sw.id,
		moving = not live or sw.working > 0,
		clock = elapsed and string.format("%02d:%02d", math.floor(elapsed / 60), elapsed % 60) or nil,
		center = center,
		cells = cells,
		phase = phase, caption = caption,
		agents = #workers, started = planned > 0 and started or #cells,
		planned = planned > 0 and planned or #cells,
		done = finished, total = total,
		mentions_nodes = mentions_nodes,
		mentions_edges = mentions_edges,
	}
end

-- Generate and cache Hive/Mentions vector SVG blobs in a bounded 48-entry cache
-- so switching boards, toggling Hive<->Mentions, and scrubbing Replay stay instant.
local function get_hive_rendered(bstate, cx, sw, seq)
	local last = bstate.hive_cache and bstate.hive_cache.mission
	-- A live board can end on the last worker report, with no subsequent
	-- coordinator post. Settle once, without polling or replaying on reopen.
	if bstate.is_live and last and last.swarm == sw.id and last.phase < 5
		and sw.plan.task_total > 0 and sw.plan.task_done == sw.plan.task_total
		and not sw.attention and bstate.returning ~= sw.etag then
		local revision, id = sw.etag, sw.id
		bstate.returning = revision
		tern.timer(1050, function()
			if state.block_states[bstate.id] ~= bstate or bstate.returning ~= revision then return end
			bstate.returning = nil
			if bstate.swarm_id == id and bstate.is_live then bstate.cx:render() end
		end)
	end
	local cache_key = table.concat({
		sw.etag,
		tostring(seq),
		bstate.graph_mode,
		tostring(bstate.thread_filter or ""),
		tostring(bstate.agent_filter or ""),
		tostring(bstate.is_live), tostring(bstate.returning == sw.etag),
	}, "|")

	bstate.hive_cache_map = bstate.hive_cache_map or {}
	bstate.hive_cache_order = bstate.hive_cache_order or {}
	local hit = bstate.hive_cache_map[cache_key]
	if hit then
		bstate.hive_cache = hit
		return hit
	end

	local model = build_hive_model(bstate, sw, seq)
	local res = hive.render(model)
	-- Each flight is its own content-addressed image. Another worker's
	-- message must not remount this bee and reset its animation to frame 0.
	for _, layer in ipairs(res.flights or {}) do
		layer.blob = cx:blob(layer.svg, res.mime)
		layer.svg = nil
	end
	local entry = {
		blob = cx:blob(res.svg, res.mime),
		flights = res.flights,
		width = res.width,
		height = res.height,
		slots = res.slots,
		mission = model,
	}
	if #bstate.hive_cache_order >= HIVE_CACHE_MAX then
		local oldest = table.remove(bstate.hive_cache_order, 1)
		if oldest then
			bstate.hive_cache_map[oldest] = nil
		end
	end
	bstate.hive_cache_map[cache_key] = entry
	bstate.hive_cache_order[#bstate.hive_cache_order + 1] = cache_key
	bstate.hive_cache = entry
	return entry
end

-- Choose the member shown in the pinned live telemetry strip.
local function pick_telemetry_member(bstate, sw)
	if bstate.focused_bee and sw.members_by_name[bstate.focused_bee] then
		return sw.members_by_name[bstate.focused_bee]
	end
	if sw.attention and sw.members_by_name[sw.attention.agent] then
		return sw.members_by_name[sw.attention.agent]
	end
	for _, m in ipairs(sw.members) do
		if m.state == "working" then return m end
	end
	return sw.members[1]
end

-- ---------- View Builders ----------

local function build_signals_tab(bstate, cx, sw, seq)
	local q = trim(bstate.query or ""):lower()
	local filtered = {}
	for _, m in ipairs(sw.messages) do
		local ok = (m.seq <= seq)
		if ok and bstate.thread_filter and m.thread_id ~= bstate.thread_filter then
			ok = false
		end
		if ok and bstate.agent_filter then
			local match_a = (m.agent == bstate.agent_filter)
			if not match_a then
				for _, mt in ipairs(m.mentions) do
					if mt == bstate.agent_filter then match_a = true; break end
				end
			end
			if not match_a then ok = false end
		end
		if ok and bstate.kind_filter == "brief" and m.kind ~= "brief" then ok = false end
		if ok and bstate.kind_filter == "done" and not m.is_done then ok = false end
		if ok and bstate.kind_filter == "media" and #m.screenshots == 0 then ok = false end
		if ok and q ~= "" then
			local hay = ("#" .. tostring(m.seq) .. " @" .. m.agent .. " " .. table.concat(m.mentions, " ") .. " " .. m.clean_text):lower()
			if not hay:find(q, 1, true) then ok = false end
		end
		if ok then
			filtered[#filtered + 1] = m
		end
	end

	local has_filter = (bstate.thread_filter ~= nil) or (bstate.agent_filter ~= nil)
		or (bstate.kind_filter ~= "all") or (q ~= "")

	-- Search & quick filter chips
	local search_row_children = {
		ui.el("input", {
			type = "search",
			key = "wire_search",
			class = "sb-search-input",
			value = bstate.query or "",
			placeholder = "Filter #seq, @agent, text…",
		}),
	}
	if has_filter then
		search_row_children[#search_row_children + 1] = btn("Reset", "filter:clear", "xs", "Clear all filters (0)")
	end

	local chips = {
		btn("All", "kind:all", "xs" .. (bstate.kind_filter == "all" and " active" or "")),
		btn("Briefs", "kind:brief", "xs" .. (bstate.kind_filter == "brief" and " active" or "")),
		btn("[done]", "kind:done", "xs" .. (bstate.kind_filter == "done" and " active" or "")),
		btn("Media (" .. tostring(#sw.frames) .. ")", "kind:media", "xs" .. (bstate.kind_filter == "media" and " active" or "")),
	}

	local filter_box_children = {
		ui.el("div", { class = "sb-search-row" }, search_row_children),
		ui.el("div", { class = "sb-chips-row" }, chips),
	}

	if bstate.thread_filter or bstate.agent_filter then
		local desc = "Showing " .. tostring(#filtered) .. " signals"
		if bstate.thread_filter then desc = desc .. " · #" .. bstate.thread_filter end
		if bstate.agent_filter then desc = desc .. " · @" .. bstate.agent_filter end
		filter_box_children[#filter_box_children + 1] = ui.el("div", { class = "sb-active-filter" }, {
			ui.el("span", { text = desc }),
			btn("× Clear", "filter:clear", "xs quiet"),
		})
	end

	-- Order & slice messages
	local limit = bstate.msg_limit or 40
	local start_i = math.max(1, #filtered - limit + 1)
	local display = {}
	if bstate.newest_first then
		for i = #filtered, start_i, -1 do
			display[#display + 1] = filtered[i]
		end
	else
		for i = start_i, #filtered do
			display[#display + 1] = filtered[i]
		end
	end

	local feed_nodes = {}
	if #display == 0 then
		feed_nodes[#feed_nodes + 1] = ui.el("div", { class = "sb-empty" }, {
			ui.el("div", { class = "sb-empty-title", text = "No matching signals" }),
			ui.el("div", { text = "Clear filters or step Replay forward to inspect board posts." }),
		})
	else
		local unread_drawn = false
		for idx, m in ipairs(display) do
			if bstate.newest_first and not unread_drawn and sw.coord_unread > 0 and idx > 1 then
				local prev = display[idx - 1]
				if prev.seq > sw.coord_last_read and m.seq <= sw.coord_last_read then
					unread_drawn = true
					feed_nodes[#feed_nodes + 1] = ui.el("div", { class = "sb-unread-div" }, {
						ui.el("span", { class = "sb-unread-line" }),
						ui.el("span", { text = "New above · " .. tostring(sw.coord_unread) .. " unread since #" .. tostring(sw.coord_last_read) }),
						ui.el("span", { class = "sb-unread-line" }),
					})
				end
			end

			local mem = sw.members_by_name[m.agent]
			local art = mem and (mem.state == "killed" and "killed" or "landed") or "landed"
			local head_left = {
				bee_tile_node(bstate, cx, m.agent, art, 1, "bee:" .. m.agent),
				ui.el("span", { class = "sb-seq-tag", text = "#" .. tostring(m.seq) }),
				ui.el("span", {
					class = "sb-author" .. (m.agent == "coordinator" and " queen" or ""),
					text = "@" .. m.agent,
				}),
			}
			if #m.mentions > 0 then
				local mt_parts = {}
				for i = 1, math.min(2, #m.mentions) do
					mt_parts[#mt_parts + 1] = "@" .. m.mentions[i]
				end
				if #m.mentions > 2 then mt_parts[#mt_parts + 1] = "+" .. tostring(#m.mentions - 2) end
				head_left[#head_left + 1] = ui.el("span", {
					class = "sb-target",
					text = "→ " .. table.concat(mt_parts, " "),
				})
			end
			if m.thread_id then
				head_left[#head_left + 1] = ui.el("span", {
					class = "sb-thread-pill",
					text = "#" .. m.thread_id,
					actions = { click = "thread:" .. m.thread_id },
				})
			end
			if m.kind == "needs" then
				head_left[#head_left + 1] = ui.el("span", { class = "sb-kind needs", text = "needs-you" })
			elseif m.kind == "done" then
				head_left[#head_left + 1] = ui.el("span", { class = "sb-kind done", text = "[done]" })
			elseif m.kind == "brief" then
				head_left[#head_left + 1] = ui.el("span", { class = "sb-kind brief", text = "brief" })
			end

			local expanded = bstate.expanded[m.seq] == true
			local body_text = m.clean_text
			local was_cut = false
			if not expanded then
				body_text, was_cut = truncate_message_body(m.clean_text)
			end

			local card_cls = "sb-sig-card"
			if m.kind == "needs" then card_cls = card_cls .. " blocker" end
			if not bstate.is_live and m.seq == seq then card_cls = card_cls .. " replay-head" end
			if bstate.jump_seq == m.seq then card_cls = card_cls .. " focused-jump" end

			local card_children = {
				ui.el("div", { class = "sb-sig-head" }, {
					ui.el("div", { class = "sb-sig-left" }, head_left),
					ui.el("span", { class = "sb-sig-time", text = short_time(m.time) }),
				}),
				ui.el("div", { class = "sb-sig-body", text = body_text }),
			}

			-- Inline Screenshot: media chips (native click-to-zoom lightbox + Reel jump)
			if #m.screenshots > 0 then
				local media_nodes = {}
				for _, sc in ipairs(m.screenshots) do
					local fblob = get_frame_blob(bstate, cx, sc)
					local chip_children = {}
					if fblob then
						-- No click action on image -> Tern native lightbox zoom on click!
						chip_children[#chip_children + 1] = ui.el("div", { class = "sb-media-thumb" }, {
							ui.node("image", { blob = fblob, alt = sc.caption }),
						})
					end
					chip_children[#chip_children + 1] = ui.el("div", { class = "sb-media-meta" }, {
						ui.el("span", { class = "sb-media-cap", text = sc.caption }),
						ui.el("span", { class = "sb-media-sub", text = sc.filename .. (fblob and " · click preview to zoom" or " · unreadable") }),
					})
					-- Find frame index in sw.frames for Reel jump
					local f_idx = 1
					for fi, fr in ipairs(sw.frames) do
						if fr.path == sc.path and fr.seq == sc.seq then f_idx = fi; break end
					end
					chip_children[#chip_children + 1] = btn("Reel →", "reel:" .. tostring(f_idx), "xs")
					media_nodes[#media_nodes + 1] = ui.el("div", { class = "sb-media-chip" }, chip_children)
				end
				card_children[#card_children + 1] = ui.el("div", { class = "sb-media-strip" }, media_nodes)
			end

			-- Footer: Fold/Expand + clickable #seq jump pills
			local foot_nodes = {}
			if was_cut or expanded then
				foot_nodes[#foot_nodes + 1] = btn(expanded and "Fold" or "Expand", "msg:" .. tostring(m.seq), "xs quiet")
			end
			for _, cseq in ipairs(m.cites) do
				foot_nodes[#foot_nodes + 1] = btn("#" .. tostring(cseq), "jump:" .. tostring(cseq), "xs quiet", "Jump replay to #" .. tostring(cseq))
			end
			if #foot_nodes > 0 then
				card_children[#card_children + 1] = ui.el("div", { class = "sb-sig-foot" }, foot_nodes)
			end

			feed_nodes[#feed_nodes + 1] = ui.el("article", { class = card_cls, key = "sig_" .. tostring(m.seq) }, card_children)
		end

		if #filtered > limit then
			feed_nodes[#feed_nodes + 1] = btn(
				"Show more (" .. tostring(#filtered - limit) .. " older)",
				"toggle:limit",
				"xs quiet"
			)
		end
	end

	return {
		ui.el("div", { class = "sb-filter-box" }, filter_box_children),
		ui.el("div", { class = "sb-feed", key = "feed" }, feed_nodes),
	}
end

local function build_reel_tab(bstate, cx, sw)
	local frames = sw.frames or {}
	if #frames == 0 then
		return {
			ui.el("div", { class = "sb-tab-pad" }, {
				ui.el("div", { class = "sb-empty" }, {
					ui.el("div", { class = "sb-empty-title", text = "No media frames yet" }),
					ui.el("div", { text = "Post a line starting with `Screenshot: <abs_path_in_brain> | <caption>` to inspect visual checkpoints here with native lightbox zoom." }),
				}),
			}),
		}
	end

	local idx = bstate.reel_index or #frames
	if idx < 1 then idx = 1 end
	if idx > #frames then idx = #frames end
	local cur = frames[idx]
	local prev = idx > 1 and frames[idx - 1] or frames[1]

	local frame_btns = {}
	for i, f in ipairs(frames) do
		frame_btns[#frame_btns + 1] = btn(
			f.label,
			"reel:" .. tostring(i),
			"xs" .. (i == idx and " active" or "")
		)
	end

	local head_right = {}
	if #frames >= 2 then
		head_right[#head_right + 1] = btn(
			bstate.reel_compare and "Single" or "Compare Prev/Now",
			"toggle:compare",
			"xs" .. (bstate.reel_compare and " active" or "")
		)
	end

	local card_body
	if bstate.reel_compare and #frames >= 2 then
		local prev_blob = get_frame_blob(bstate, cx, prev)
		local cur_blob = get_frame_blob(bstate, cx, cur)
		card_body = ui.el("div", { class = "sb-reel-compare" }, {
			ui.el("div", { class = "sb-reel-pane" }, {
				ui.el("span", { class = "sb-reel-pane-lbl", text = "Prev · " .. prev.label }),
				prev_blob and ui.node("image", { blob = prev_blob, alt = prev.caption })
					or ui.el("div", { class = "sb-empty", text = "Unavailable" }),
			}),
			ui.el("div", { class = "sb-reel-pane" }, {
				ui.el("span", { class = "sb-reel-pane-lbl now", text = "Now · " .. cur.label }),
				cur_blob and ui.node("image", { blob = cur_blob, alt = cur.caption })
					or ui.el("div", { class = "sb-empty", text = "Unavailable" }),
			}),
		})
	else
		local cur_blob = get_frame_blob(bstate, cx, cur)
		card_body = ui.el("div", { class = "sb-reel-img-box" }, {
			cur_blob and ui.node("image", { blob = cur_blob, alt = cur.caption })
				or ui.el("div", { class = "sb-empty", text = "Image not accessible under brain/" }),
		})
	end

	return {
		ui.el("div", { class = "sb-tab-pad" }, {
			ui.el("div", { class = "sb-reel-head" }, {
				ui.el("div", { class = "sb-reel-frames" }, frame_btns),
				ui.el("div", { class = "sb-reel-frames" }, head_right),
			}),
			ui.el("div", { class = "sb-reel-card" }, {
				card_body,
				ui.el("div", { class = "sb-reel-caption" }, {
					ui.el("div", { class = "sb-author", text = cur.caption }),
					ui.el("div", {
						class = "sb-roster-sub",
						text = "@" .. cur.agent .. " · #" .. tostring(cur.seq) .. " · " .. short_time(cur.time) .. " · click image to zoom",
					}),
				}),
			}),
		}),
	}
end

local function build_roster_tab(bstate, cx, sw)
	local buckets = {
		needs = {},
		working = {},
		waiting = {},
		retired = {},
	}
	for _, m in ipairs(sw.members) do
		if m.is_needs then
			buckets.needs[#buckets.needs + 1] = m
		elseif m.state == "working" then
			buckets.working[#buckets.working + 1] = m
		elseif m.state == "killed" then
			buckets.retired[#buckets.retired + 1] = m
		else
			buckets.waiting[#buckets.waiting + 1] = m
		end
	end

	local nodes = {}
	local function add_section(label, tone_cls, list, is_retired)
		if #list == 0 then return end
		local hdr_children = {
			ui.el("span", { text = label .. " (" .. tostring(#list) .. ")" }),
		}
		if is_retired then
			hdr_children[#hdr_children + 1] = btn(
				bstate.show_killed and "Hide (k)" or "Show (k)",
				"toggle:killed",
				"xs quiet"
			)
		end
		nodes[#nodes + 1] = ui.el("div", { class = "sb-section-hdr " .. (tone_cls or "") }, hdr_children)
		if is_retired and not bstate.show_killed then
			return
		end
		for _, m in ipairs(list) do
			local art = bees.art_state(m.name, m.state, m.is_needs)
			local cls = "sb-roster-card"
			if m.is_needs then cls = cls .. " warn" end
			if is_retired then cls = cls .. " retired" end
			if bstate.agent_filter == m.name then cls = cls .. " selected" end

			local right_badge
			if m.unread > 0 and not is_retired then
				right_badge = ui.el("span", { class = "sb-unread-pill", text = tostring(m.unread) })
			else
				right_badge = ui.el("span", { class = "sb-roster-sub", text = m.is_needs and "needs-you" or m.state })
			end

			local sub_parts = { m.short_model }
			if m.steps > 0 then sub_parts[#sub_parts + 1] = tostring(m.steps) .. " steps" end
			if m.elapsed ~= "" then sub_parts[#sub_parts + 1] = m.elapsed end
			sub_parts[#sub_parts + 1] = "#" .. tostring(m.last_read_seq)

			local act_cls = "sb-roster-act" .. (m.is_needs and " warn" or (m.state == "working" and " working" or ""))

			nodes[#nodes + 1] = ui.el("div", {
				class = cls,
				key = "ros_" .. m.name,
				actions = { click = "bee:" .. m.name },
			}, {
				bee_tile_node(bstate, cx, m.name, art, 2, "bee:" .. m.name),
				ui.el("div", { class = "sb-roster-info" }, {
					ui.el("div", { class = "sb-roster-top" }, {
						ui.el("span", { class = "sb-roster-name", text = "@" .. m.name }),
						right_badge,
					}),
					ui.el("div", { class = act_cls, text = m.activity }),
					ui.el("div", { class = "sb-roster-sub", text = table.concat(sub_parts, " · ") }),
				}),
			})
		end
	end

	add_section("Needs You", "warn", buckets.needs, false)
	add_section("Working", "cyan", buckets.working, false)
	add_section("Standing By", "", buckets.waiting, false)
	add_section("Retired", "", buckets.retired, true)

	return { ui.el("div", { class = "sb-tab-pad" }, nodes) }
end

local function status_dot_class(sw, now_s)
	if is_swarm_needs_you(sw, now_s) then return "sb-status-dot warn" end
	if is_swarm_active(sw, now_s) then
		if (sw.working or 0) > 0 then return "sb-status-dot working" end
		return "sb-status-dot active"
	end
	return "sb-status-dot archived"
end

local function build_live_strip(active_list, current_id, loading_id, now_s)
	if #active_list < 2 then return nil end
	local children = {
		ui.el("span", { class = "sb-strip-kicker", text = "LIVE · " .. tostring(#active_list) }),
	}
	for _, s in ipairs(active_list) do
		local is_sel = (s.id == current_id)
		local is_nds = is_swarm_needs_you(s, now_s)
		local cls = "sb-strip-pill"
		if is_sel then cls = cls .. " selected" end
		if is_nds then cls = cls .. " needs" end
		if loading_id == s.id then cls = cls .. " loading" end

		local pill_children = {
			ui.el("span", { class = status_dot_class(s, now_s) }),
			ui.el("span", { class = "sb-strip-title", text = truncate(s.title, 26) }),
		}
		if (s.working or 0) > 0 then
			pill_children[#pill_children + 1] = ui.el("span", {
				class = "sb-strip-meta working",
				text = tostring(s.working) .. "w",
			})
		end
		if is_nds then
			pill_children[#pill_children + 1] = ui.el("span", {
				class = "sb-strip-bang",
				text = "!",
			})
		end
		pill_children[#pill_children + 1] = ui.el("span", {
			class = "sb-strip-meta",
			text = "#" .. tostring(s.head),
		})

		children[#children + 1] = ui.el("button", {
			class = cls,
			key = "strip_" .. s.short_id,
			title = s.title .. " (" .. s.short_id .. ")",
			actions = { click = "swarm:select:" .. s.id },
		}, pill_children)
	end
	return ui.el("div", { class = "sb-board-strip", key = "board_strip" }, children)
end

local function build_board_picker(bstate, current_id, mode, active_list, needs_list, now_s)
	if not bstate.picker_open then return nil end
	local matched = filter_boards(mode, bstate.board_search, now_s)
	local total_n = #state.swarms
	local active_n = #active_list
	local needs_n = #needs_list

	local filter_btns = {
		btn("Active (" .. tostring(active_n) .. ")", "picker:filter:active", "xs" .. (mode == "active" and " active" or "")),
		btn("Needs You (" .. tostring(needs_n) .. ")", "picker:filter:needs_you", "xs" .. (mode == "needs_you" and " warn" or "")),
		btn("All (" .. tostring(total_n) .. ")", "picker:filter:all", "xs" .. (mode == "all" and " active" or "")),
	}

	local search_wrap = {
		ui.el("input", {
			type = "search",
			key = "board_search",
			class = "sb-picker-input",
			value = bstate.board_search or "",
			placeholder = "Filter boards by title or id…",
		}),
	}
	if trim(bstate.board_search or "") ~= "" then
		search_wrap[#search_wrap + 1] = btn("×", "picker:clear_search", "xs quiet", "Clear search")
	end
	search_wrap[#search_wrap + 1] = btn("Close", "picker:close", "xs quiet", "Close picker (Esc / b)")

	local rows = {}
	if #matched == 0 then
		local empty_children = {
			ui.el("span", { text = "No matching boards" }),
		}
		if trim(bstate.board_search or "") ~= "" then
			empty_children[#empty_children + 1] = btn("Clear search", "picker:clear_search", "xs")
		end
		if mode ~= "all" and total_n > 0 then
			empty_children[#empty_children + 1] = btn("Show All (" .. tostring(total_n) .. ")", "picker:filter:all", "xs")
		end
		rows[#rows + 1] = ui.el("div", { class = "sb-picker-empty" }, empty_children)
	else
		local cap = math.min(#matched, PICKER_MAX_VISIBLE)
		for i = 1, cap do
			local s = matched[i]
			local is_sel = (s.id == current_id)
			local is_act = is_swarm_active(s, now_s)
			local is_nds = is_swarm_needs_you(s, now_s)
			local cls = "sb-picker-row"
			if is_sel then cls = cls .. " selected" end
			if is_nds then cls = cls .. " needs" end
			if not is_act then cls = cls .. " archived" end

			local right_nodes = {}
			if is_nds then
				local nds_txt = (s.attention and s.attention.agent) and ("! @" .. truncate(s.attention.agent, 12)) or "! needs you"
				right_nodes[#right_nodes + 1] = ui.el("span", { class = "sb-strip-bang", text = nds_txt })
			end
			local stat_txt = string.format("%dw/%dwt/%dd", s.working or 0, s.waiting or 0, s.killed or 0)
			right_nodes[#right_nodes + 1] = ui.el("span", {
				class = "sb-picker-stat" .. ((s.working or 0) > 0 and is_act and " working" or ""),
				text = stat_txt,
			})
			right_nodes[#right_nodes + 1] = ui.el("span", {
				class = "sb-picker-stat",
				text = "#" .. tostring(s.head or 0),
			})
			right_nodes[#right_nodes + 1] = ui.el("span", {
				class = "sb-picker-age",
				text = format_relative_age(swarm_age_sec(s, now_s)),
			})
			right_nodes[#right_nodes + 1] = ui.el("span", {
				class = "sb-picker-id",
				text = s.short_id,
			})

			rows[#rows + 1] = ui.el("div", {
				class = cls,
				key = "pick_" .. s.short_id,
				actions = { click = "swarm:select:" .. s.id },
			}, {
				ui.el("div", { class = "sb-picker-left" }, {
					ui.el("span", { class = status_dot_class(s, now_s) }),
					ui.el("span", { class = "sb-picker-title", text = s.title }),
				}),
				ui.el("div", { class = "sb-picker-right" }, right_nodes),
			})
		end
		if #matched > cap then
			rows[#rows + 1] = ui.el("div", {
				class = "sb-picker-empty",
				text = string.format("Showing %d of %d — type to narrow results", cap, #matched),
			})
		end
	end

	return ui.el("div", { class = "sb-picker", key = "board_picker" }, {
		ui.el("div", { class = "sb-picker-bar" }, {
			ui.el("div", { class = "sb-picker-filters" }, filter_btns),
			ui.el("div", { class = "sb-picker-search-wrap" }, search_wrap),
		}),
		ui.el("div", { class = "sb-picker-list", key = "picker_list" }, rows),
	})
end

local function build_loading_feed(title)
	local cards = {
		ui.el("div", { class = "sb-loading-banner" }, {
			ui.el("span", { class = "sb-spinner" }),
			ui.el("span", { text = "Loading " .. truncate(title or "board", 34) .. "…" }),
		}),
	}
	for i = 1, 4 do
		cards[#cards + 1] = ui.el("div", { class = "sb-skel-card", key = "skel_" .. tostring(i) }, {
			ui.el("div", { class = "sb-skel-row" }, {
				ui.el("span", { class = "sb-skel-bar w30" }),
				ui.el("span", { class = "sb-skel-bar w18" }),
			}),
			ui.el("div", { class = "sb-skel-bar w92" }),
			ui.el("div", { class = "sb-skel-bar w68" }),
		})
	end
	return {
		ui.el("div", { class = "sb-feed", key = "feed_loading" }, cards),
	}
end

local function build_board_view(bstate, cx)
	local sw = resolve_swarm(bstate, false)

	if not sw then
		local booting = not state.initialized
		return {
			main = ui.el("div", { class = "sb-root" }, {
				ui.el("div", { class = "sb-island" }, {
					ui.el("div", { class = "sb-topbar" }, {
						ui.el("div", { class = "sb-top-left" }, {
							bee_tile_node(bstate, cx, "coordinator", "landed", 1, "noop"),
							ui.el("span", { class = "sb-title", text = "Antigravity Swarm Board" }),
						}),
						ui.el("div", { class = "sb-top-right" }, {
							btn(bstate.refreshing and "↻…" or "↻ Refresh", "refresh", "xs" .. (bstate.refreshing and " loading" or "")),
							btn("×", "close", "xs quiet"),
						}),
					}),
					booting and ui.el("div", { class = "sb-empty sb-empty-fill" }, {
						ui.el("span", { class = "sb-spinner lg" }),
						ui.el("div", { class = "sb-empty-title", text = "Scanning Antigravity swarms…" }),
						ui.el("div", { text = "Loading active boards from ~/.gemini/antigravity-cli/brain" }),
					}) or ui.el("div", { class = "sb-empty sb-empty-fill" }, {
						ui.el("div", { class = "sb-empty-title", text = "Ожидание /swarm" }),
						ui.el("div", { text = "Запусти /swarm в AGY — Hive подхватит его автоматически из ~/.gemini/antigravity-cli/brain." }),
					}),
				}),
			}),
		}
	end

	local is_loading = (bstate.loading_swarm_id == sw.id) or (not sw.is_full)
	local now_s = now_epoch_sec()
	local seq = effective_replay_seq(bstate, sw)
	local rendered = not is_loading and get_hive_rendered(bstate, cx, sw, seq) or nil
	local mission = rendered and rendered.mission
	local active_list, needs_list = classify_swarms(now_s)
	local active_n = #active_list
	local total_n = #state.swarms
	local board_mode = effective_board_filter(bstate, active_n)
	local scoped_boards = filter_boards(board_mode, "", now_s)
	local scoped_idx = nil
	for i, s in ipairs(scoped_boards) do
		if s.id == sw.id then scoped_idx = i; break end
	end

	-- 1. Top Bar
	local top_left = {
		ui.el("div", { class = "sb-brand" }, {
			bee_tile_node(bstate, cx, "coordinator", "landed", 1, "filter:clear"),
			ui.el("span", { class = "sb-title", text = sw.title }),
		}),
	}
	if total_n > 0 then
		local boards_lbl
		if active_n > 0 then
			boards_lbl = string.format("Boards · %d active / %d %s", active_n, total_n, bstate.picker_open and "▴" or "▾")
		else
			boards_lbl = string.format("Boards · %d %s", total_n, bstate.picker_open and "▴" or "▾")
		end
		top_left[#top_left + 1] = ui.el("button", {
			class = "sb-boards-btn" .. (bstate.picker_open and " active" or ""),
			text = boards_lbl,
			title = "Open board picker (b)",
			actions = { click = "picker:toggle" },
		})
	end
	if total_n > 1 then
		local scoped_n = #scoped_boards
		local count_txt = scoped_idx and (tostring(scoped_idx) .. "/" .. tostring(scoped_n)) or ("—/" .. tostring(scoped_n))
		local prev_disabled = (scoped_n == 0) or (scoped_idx ~= nil and scoped_idx <= 1)
		local next_disabled = (scoped_n == 0) or (scoped_idx ~= nil and scoped_idx >= scoped_n)
		top_left[#top_left + 1] = ui.el("div", { class = "sb-switcher" }, {
			btn("◀", "swarm:prev", "xs quiet", "Previous board in filter ([)", prev_disabled),
			ui.el("span", { class = "sb-switcher-count", text = count_txt }),
			btn("▶", "swarm:next", "xs quiet", "Next board in filter (])", next_disabled),
		})
	end

	local done_str = mission and mission.total > 0
		and string.format("%d/%d done · head #%d", mission.done, mission.total, sw.head)
		or string.format("%d run · %d wait · #%d", sw.working, sw.waiting, sw.head)

	local top_right = {}
	if is_loading or bstate.refreshing then
		top_right[#top_right + 1] = ui.el("span", { class = "sb-live-pill loading" }, {
			ui.el("span", { class = "sb-spinner sm" }),
			ui.el("span", { text = is_loading and "Loading…" or "Syncing…" }),
		})
	else
		top_right[#top_right + 1] = ui.el("span", { class = "sb-live-pill" .. (bstate.is_live and "" or " replay") }, {
			ui.el("span", { class = "sb-live-dot" }),
			ui.el("span", { text = bstate.is_live and "Live" or ("Replay #" .. tostring(seq)) }),
		})
	end
	top_right[#top_right + 1] = ui.el("span", { class = "sb-meta-chip", text = done_str })
	if sw.attention then
		top_right[#top_right + 1] = btn(
			"! @" .. sw.attention.agent .. " #" .. tostring(sw.attention.seq),
			"jump:attention",
			"xs warn",
			"Jump to attention item"
		)
	end
	top_right[#top_right + 1] = btn("↻", "refresh", "xs quiet" .. (bstate.refreshing and " loading" or ""), "Refresh (r)")
	top_right[#top_right + 1] = btn("×", "close", "xs quiet", "Close (q / Esc)")

	local topbar = ui.el("header", { class = "sb-topbar" }, {
		ui.el("div", { class = "sb-top-left" }, top_left),
		ui.el("div", { class = "sb-top-right" }, top_right),
	})

	local live_strip = build_live_strip(active_list, sw.id, bstate.loading_swarm_id, now_s)
	local board_picker = build_board_picker(bstate, sw.id, board_mode, active_list, needs_list, now_s)

	-- 2. LEFT SIDEBAR (~42%): Tabs + Telemetry + Signals/Reel/Roster
	local tabs_bar = ui.el("div", { class = "sb-tabs-bar" }, {
		ui.el("div", { class = "sb-seg" }, {
			ui.el("button", {
				class = "sb-seg-btn" .. (bstate.tab == "signals" and " active" or ""),
				text = "Signals (" .. tostring(#sw.messages) .. ")",
				actions = { click = "tab:signals" },
			}),
			ui.el("button", {
				class = "sb-seg-btn" .. (bstate.tab == "reel" and " active" or ""),
				text = "Reel (" .. tostring(#sw.frames) .. ")",
				actions = { click = "tab:reel" },
			}),
			ui.el("button", {
				class = "sb-seg-btn" .. (bstate.tab == "roster" and " active" or ""),
				text = "Roster (" .. tostring(#sw.members) .. ")",
				actions = { click = "tab:roster" },
			}),
		}),
		btn(
			bstate.newest_first and "Newest ↓" or "Oldest ↑",
			"toggle:order",
			"xs",
			"Toggle order (f)"
		),
	})

	-- Pinned live telemetry card
	local fm = pick_telemetry_member(bstate, sw)
	local tx_strip = nil
	if fm then
		local f_art = bees.art_state(fm.name, fm.state, fm.is_needs)
		local step_txt = {}
		if fm.steps > 0 then step_txt[#step_txt + 1] = tostring(fm.steps) .. " steps" end
		if fm.elapsed ~= "" then step_txt[#step_txt + 1] = fm.elapsed end
		if #step_txt == 0 then step_txt[1] = fm.state end

		local live_node
		if fm.state == "working" and not fm.is_needs then
			live_node = ui.el("div", { class = "sb-tx-live" }, {
				ui.node("shimmer", { text = fm.activity }),
			})
		else
			live_node = ui.el("div", {
				class = "sb-tx-live" .. (fm.is_needs and " warn" or " muted"),
				text = fm.activity,
			})
		end

		tx_strip = ui.el("div", {
			class = "sb-tx-strip" .. (fm.is_needs and " warn" or ""),
			actions = { click = "bee:" .. fm.name },
		}, {
			bee_tile_node(bstate, cx, fm.name, f_art, 2, "bee:" .. fm.name),
			ui.el("div", { class = "sb-tx-meta" }, {
				ui.el("div", { class = "sb-tx-top" }, {
					ui.el("span", { class = "sb-tx-who", text = "@" .. fm.name .. " · " .. fm.short_model }),
					ui.el("span", { class = "sb-tx-steps", text = table.concat(step_txt, " · ") }),
				}),
				live_node,
			}),
		})
	end

	local sidebar_children = { tabs_bar }
	if tx_strip then sidebar_children[#sidebar_children + 1] = tx_strip end

	local tab_nodes
	if is_loading then
		tab_nodes = build_loading_feed(sw.title)
	elseif bstate.tab == "reel" then
		tab_nodes = build_reel_tab(bstate, cx, sw)
	elseif bstate.tab == "roster" then
		tab_nodes = build_roster_tab(bstate, cx, sw)
	else
		tab_nodes = build_signals_tab(bstate, cx, sw, seq)
	end
	for _, n in ipairs(tab_nodes) do
		sidebar_children[#sidebar_children + 1] = n
	end

	local sidebar = ui.el("aside", { class = "sb-sidebar" }, sidebar_children)

	-- Mission header, cells and phase rail share one playhead snapshot.
	local phase = mission and mission.phase or 1
	local summary = mission and string.format("Mission · %s%d %s · %d/%d %s",
		mission.total > 0 and string.format("%d/%d done · ", mission.done, mission.total) or "",
		mission.agents, mission.agents == 1 and "agent" or "agents",
		mission.started, mission.planned, mission.planned == 1 and "cell" or "cells") or "Mission"
	local goal_left_children = {
		ui.el("div", { class = "sb-kicker", text = summary }),
		ui.el("div", {
			class = "sb-goal-title",
			text = sw.plan.goal_title ~= "" and sw.plan.goal_title or sw.title,
			title = sw.plan.goal_line,
		}),
		ui.el("div", {
			class = "sb-goal-line",
			text = mission and mission.caption or sw.plan.goal_line,
			title = sw.plan.goal_line,
		}),
	}

	local goal_strip = ui.el("div", { class = "sb-goal-strip" .. (phase == 6 and " complete" or "") }, {
		ui.el("div", { class = "sb-goal-left" }, goal_left_children),
		ui.el("div", { class = "sb-seg" }, {
			ui.el("button", {
				class = "sb-seg-btn" .. (bstate.graph_mode == "hive" and " active" or ""),
				text = "Hive",
				actions = { click = "gmode:hive" },
			}),
			ui.el("button", {
				class = "sb-seg-btn" .. (bstate.graph_mode == "mentions" and " active" or ""),
				text = "Mentions",
				actions = { click = "gmode:mentions" },
			}),
		}),
	})

	-- Vector SVG Hive/Mentions + overlaid interactive hex & pixel-bee buttons
	local hive_canvas
	if is_loading then
		hive_canvas = ui.el("div", { class = "sb-hive-loading" }, {
			ui.el("span", { class = "sb-spinner lg" }),
			ui.el("div", { class = "sb-empty-title", text = "Loading Hive topology…" }),
			ui.el("div", { class = "sb-goal-line", text = truncate(sw.title, 48) }),
		})
	else
		local overlay_nodes = {}
		for _, layer in ipairs(rendered.flights or {}) do
			overlay_nodes[#overlay_nodes + 1] = ui.el("div", {
				class = layer.building and "sb-route launching" or "sb-route", key = "route_" .. layer.id,
			}, {
				ui.node("image", { blob = layer.blob, w = rendered.width, h = rendered.height, alt = "@" .. layer.name }),
			})
		end
		for _, slot in ipairs(rendered.slots) do
			local slot_cls = (slot.is_mentions and "sb-ment-slot " or "sb-hex-slot ") .. slot.slot_class
			local bee_scale = slot.is_queen and 3 or 2
			if slot.kind then slot_cls = slot_cls .. " " .. slot.kind end
			if not slot.is_mentions and phase >= 5 then slot_cls = slot_cls .. " returned" end
			local bees_row = {}
			for _, b in ipairs(slot.bees) do
				local click_act = "bee:" .. b.name
				local hit_cls = "sb-bee-hit" .. (bstate.focused_bee == b.name and " focused" or "")
				local hit_children = {}
				if slot.is_mentions then
					hit_children[1] = bee_image_node(bstate, cx, b.name, b.art_state, bee_scale, click_act)
				end
				if not slot.is_queen or slot.is_mentions then
					hit_children[#hit_children + 1] = ui.el("span", {
						class = "sb-bee-lbl" .. (b.is_needs and " warn" or ""),
						text = b.label or ("@" .. b.name),
					})
				end
				bees_row[#bees_row + 1] = ui.el("div", {
					class = hit_cls,
					title = "@" .. b.name,
					actions = { click = click_act },
				}, hit_children)
			end
			if (slot.overflow or 0) > 0 then
				bees_row[#bees_row + 1] = ui.el("span", {
					class = "sb-bee-more",
					text = "+" .. tostring(slot.overflow),
				})
			end

			local slot_children = {}
			if slot.is_mentions then
				-- Mentions orbit: bee + label (plus count subtitle if non-zero)
				for _, bn in ipairs(bees_row) do slot_children[#slot_children + 1] = bn end
				if slot.sub and slot.sub ~= "" and not slot.is_queen then
					slot_children[#slot_children + 1] = ui.el("span", { class = "sb-hex-sub", text = slot.sub })
				end
			elseif slot.is_queen then
				-- Keep hits separate from moving artwork: labels never chase a bee.
				slot_children[#slot_children + 1] = ui.el("div", { class = "sb-hex-bees" }, bees_row)
				slot_children[#slot_children + 1] = ui.el("div", {
					class = "sb-hex-head",
					actions = { click = "filter:clear" },
				}, {
					ui.el("span", { class = "sb-hex-title", text = phase == 6 and "COMPLETE" or slot.title }),
					ui.el("span", { class = "sb-hex-sub " .. (slot.sub_tone or ""), text = slot.sub }),
				})
			else
				-- Worker/Thread hex: Title + status on top, up to 2 crisp 2x bees + +N below
				local hex_act = (slot.id == "_retired" or slot.id == "_active") and "tab:roster" or ("thread:" .. slot.id)
				slot_children[#slot_children + 1] = ui.el("div", {
					class = "sb-hex-head",
					title = slot.title,
					actions = { click = hex_act },
				}, {
					ui.el("span", { class = "sb-hex-title", text = truncate(slot.title, 16) }),
					ui.el("span", { class = "sb-hex-sub " .. (slot.sub_tone or ""), text = slot.sub }),
				})
				slot_children[#slot_children + 1] = ui.el("div", { class = "sb-hex-bees" }, bees_row)
			end

			overlay_nodes[#overlay_nodes + 1] = ui.el("div", {
				class = slot_cls,
				key = "slot_" .. slot.slot_class .. "_" .. tostring(slot.id),
				title = slot.title .. " · " .. slot.sub,
			}, slot_children)
		end

		if rendered.blob then
			local motion = (not bstate.is_live and not bstate.playing) and " paused" or ""
			if bstate.playing then motion = bstate.replay_speed == 2 and " fast" or (bstate.replay_speed == 0.5 and " slow" or "") end
			hive_canvas = ui.el("div", { class = "sb-hive-frame " .. bstate.graph_mode .. motion, key = "hive_" .. sw.short_id .. "_" .. bstate.graph_mode }, {
				ui.node("image", {
					blob = rendered.blob,
					w = rendered.width,
					h = rendered.height,
					alt = "Swarm Hive topology",
					actions = { click = "filter:clear" },
				}, overlay_nodes),
			})
		else
			hive_canvas = ui.el("div", { class = "sb-empty", text = "Rendering Hive…" })
		end
	end

	local steps = {}
	for i, name in ipairs({ "Plan", "Build", "Forage", "Seal", "Return", "Complete" }) do
		if i > 1 then steps[#steps + 1] = ui.el("span", { class = "sb-phase-link" }) end
		steps[#steps + 1] = ui.el("span", {
			class = "sb-phase" .. (i == phase and " current" or (i < phase and " passed" or "")),
			text = (i <= phase and "⬢ " or "⬡ ") .. name,
		})
	end
	local legend_strip = ui.el("div", { class = "sb-legend" }, steps)

	-- Bottom Replay Transport Bar
	local first, head = first_post(sw), sw.head
	local replay_frac = head > first and (seq - first) / (head - first) or 1
	local spd = bstate.replay_speed or 1
	local spd_lbl = (spd == 0.5) and "0.5×" or (tostring(spd) .. "×")
	local replay_bar = ui.el("div", { class = "sb-replay-bar" }, {
		ui.el("div", { class = "sb-tr-group" }, {
			btn("|◀", "replay:first", "xs", "First available post", is_loading or seq <= first),
			btn("◀", "replay:prev", "xs", "Previous post (,)", is_loading or seq <= first),
			btn(bstate.playing and "❚❚" or "▶", "replay:play", "xs" .. (bstate.playing and " active" or ""), "Play / Pause (p)", is_loading or head <= first),
			btn("▶", "replay:next", "xs", "Next post (.)", is_loading or seq >= head),
			btn(spd_lbl, "replay:speed", "xs quiet", "Replay speed (s)", is_loading),
		}),
		ui.el("div", { class = "sb-tr-progress" }, {
			ui.el("span", { text = "#" .. tostring(seq) }),
			ui.el("div", { class = "sb-tr-meter" }, { ui.progress(replay_frac, "") }),
			ui.el("span", { text = mission and mission.clock or ("/" .. tostring(sw.head)), title = "#" .. tostring(sw.head) }),
		}),
		btn(phase == 6 and bstate.is_live and "● Done" or "● Live", "replay:live",
			"xs" .. (bstate.is_live and (phase == 6 and " complete" or " active") or ""), "Jump to latest (l)", is_loading),
	})

	local stage = ui.el("section", { class = "sb-stage" }, {
		goal_strip,
		ui.el("div", { class = "sb-hive-wrap" }, { hive_canvas }),
		legend_strip,
		replay_bar,
	})

	-- Flipped Variant B order: LEFT Sidebar (~42%) + RIGHT Hero Hive (~58%)
	local island_children = { topbar }
	if live_strip then island_children[#island_children + 1] = live_strip end
	if board_picker then island_children[#island_children + 1] = board_picker end
	island_children[#island_children + 1] = ui.el("div", { class = "sb-grid", key = "grid" }, {
		stage,
		sidebar,
	})

	return {
		main = ui.el("div", { class = "sb-root" }, {
			ui.el("div", { class = "sb-island" }, island_children),
		}),
	}
end

-- ---------- Playback & Action Handling ----------

local function stop_replay(bstate)
	bstate.playing = false
	if bstate.play_timer then
		pcall(function() bstate.play_timer:cancel() end)
		bstate.play_timer = nil
	end
end

local function schedule_replay_step(bstate)
	if not bstate.playing then return end
	local speed = bstate.replay_speed or 1
	local delay = math.max(180, math.floor(REPLAY_STEP_MS / speed + 0.5))
	bstate.play_timer = tern.timer(delay, function()
		bstate.play_timer = nil
		if not bstate.playing or not state.blocks[bstate.id] then return end
		local sw = resolve_swarm(bstate, false)
		if not sw or sw.head <= 0 then
			stop_replay(bstate)
			return
		end
		local nxt = step_post(sw, bstate.replay_seq or 0, 1)
		if nxt >= sw.head then
			bstate.replay_seq = sw.head
			bstate.is_live = true
			stop_replay(bstate)
		else
			bstate.replay_seq = nxt
			bstate.is_live = false
			schedule_replay_step(bstate)
		end
		if bstate.cx then
			pcall(function() bstate.cx:render() end)
		end
	end)
end

local function schedule_deferred_hydrate(bstate, target_id, need_full)
	bstate.load_seq = (bstate.load_seq or 0) + 1
	local token = bstate.load_seq
	local delay = need_full and 16 or 60
	tern.timer(delay, function()
		if not state.blocks[bstate.id] or bstate.load_seq ~= token or bstate.swarm_id ~= target_id then
			return
		end
		if need_full then
			ensure_swarm_full(target_id, false)
			if bstate.load_seq ~= token or bstate.swarm_id ~= target_id then return end
			bstate.loading_swarm_id = nil
			if bstate.cx then
				pcall(function() bstate.cx:render() end)
			end
			-- Hydrate live transcripts asynchronously after the board is already painted.
			tern.timer(80, function()
				if not state.blocks[bstate.id] or bstate.load_seq ~= token or bstate.swarm_id ~= target_id or bstate.playing then
					return
				end
				local sw = state.by_id[target_id]
				if sw and (sw.working > 0 or sw.waiting > 0) then
					local updated, changed = load_swarm(target_id, {
						force = false,
						full = true,
						is_open = true,
						any_open = true,
						now = now_ms(),
					})
					if updated and changed then
						state.by_id[target_id] = updated
						for i, s in ipairs(state.swarms) do
							if s.id == target_id then state.swarms[i] = updated; break end
						end
						if bstate.cx then
							pcall(function() bstate.cx:render() end)
						end
					end
				end
			end)
		else
			if bstate.playing then return end
			local updated, changed = load_swarm(target_id, {
				force = false,
				full = true,
				is_open = true,
				any_open = true,
				now = now_ms(),
			})
			if updated and changed and bstate.swarm_id == target_id then
				state.by_id[target_id] = updated
				for i, s in ipairs(state.swarms) do
					if s.id == target_id then state.swarms[i] = updated; break end
				end
				if bstate.cx then
					pcall(function() bstate.cx:render() end)
				end
			end
		end
	end)
end

local function select_swarm(bstate, target_id, close_picker)
	if not target_id or not state.by_id[target_id] then return false end
	local changed = (bstate.swarm_id ~= target_id)
	if close_picker then
		bstate.picker_open = false
	end
	local cur = state.by_id[target_id]
	if not changed then
		if cur and not cur.is_full then
			bstate.loading_swarm_id = target_id
			schedule_deferred_hydrate(bstate, target_id, true)
		end
		return true
	end
	stop_replay(bstate)
	bstate.swarm_id = target_id
	bstate.returning = nil
	state.block_swarms[bstate.id] = target_id
	bstate.thread_filter = nil
	bstate.agent_filter = nil
	bstate.kind_filter = "all"
	bstate.query = ""
	bstate.focused_bee = nil
	bstate.expanded = {}
	bstate.is_live = true
	bstate.replay_seq = nil
	bstate.reel_index = nil
	bstate.jump_seq = nil
	-- Preserve bee_blobs and hive_cache_map across board switches for O(1) instant return.
	if cur and cur.is_full then
		bstate.loading_swarm_id = nil
		schedule_deferred_hydrate(bstate, target_id, false)
	else
		bstate.loading_swarm_id = target_id
		schedule_deferred_hydrate(bstate, target_id, true)
	end
	return true
end

local function handle_action(bstate, act, cx)
	if act == "noop" then
		return false
	elseif act == "refresh" then
		bstate.refreshing = true
		tern.timer(16, function()
			refresh_swarms(true)
			bstate.refreshing = false
			if state.blocks[bstate.id] and bstate.cx then
				pcall(function() bstate.cx:render() end)
			end
		end)
		return true
	elseif act == "close" then
		stop_replay(bstate)
		if cx and cx.exit then
			cx:exit(0)
		end
		return true
	elseif act == "tab:signals" then
		bstate.tab = "signals"
		return true
	elseif act == "tab:reel" then
		bstate.tab = "reel"
		return true
	elseif act == "tab:roster" then
		bstate.tab = "roster"
		return true
	elseif act == "gmode:hive" then
		bstate.graph_mode = "hive"
		return true
	elseif act == "gmode:mentions" then
		bstate.graph_mode = "mentions"
		return true
	elseif act == "toggle:killed" then
		bstate.show_killed = not bstate.show_killed
		return true
	elseif act == "toggle:order" then
		bstate.newest_first = not bstate.newest_first
		return true
	elseif act == "toggle:limit" then
		bstate.msg_limit = (bstate.msg_limit or 40) + 40
		return true
	elseif act == "toggle:compare" then
		bstate.reel_compare = not bstate.reel_compare
		return true
	elseif act == "filter:clear" then
		bstate.thread_filter = nil
		bstate.agent_filter = nil
		bstate.kind_filter = "all"
		bstate.query = ""
		bstate.jump_seq = nil
		return true
	elseif act:sub(1, 5) == "kind:" then
		bstate.kind_filter = act:sub(6)
		return true
	elseif act:sub(1, 7) == "thread:" then
		local tid = act:sub(8)
		if bstate.thread_filter == tid then
			bstate.thread_filter = nil
		else
			bstate.thread_filter = tid
			bstate.agent_filter = nil
			bstate.tab = "signals"
		end
		return true
	elseif act:sub(1, 4) == "bee:" then
		local name = act:sub(5)
		bstate.focused_bee = name
		if bstate.agent_filter == name then
			bstate.agent_filter = nil
		else
			bstate.agent_filter = name
			bstate.thread_filter = nil
			if bstate.tab == "roster" then
				bstate.tab = "signals"
			end
		end
		return true
	elseif act:sub(1, 4) == "msg:" then
		local s = tonumber(act:sub(5))
		if s then bstate.expanded[s] = not bstate.expanded[s] end
		return true
	elseif act:sub(1, 5) == "reel:" then
		local fi = tonumber(act:sub(6))
		if fi then
			bstate.reel_index = fi
			bstate.tab = "reel"
		end
		return true
	elseif act == "jump:attention" then
		local sw = resolve_swarm(bstate)
		if sw and sw.attention then
			stop_replay(bstate)
			bstate.is_live = true
			bstate.replay_seq = sw.head
			bstate.focused_bee = sw.attention.agent
			bstate.agent_filter = nil
			bstate.thread_filter = nil
			bstate.kind_filter = "all"
			bstate.query = ""
			bstate.jump_seq = sw.attention.seq
			bstate.tab = "signals"
		end
		return true
	elseif act:sub(1, 5) == "jump:" then
		local target_seq = tonumber(act:sub(6))
		local sw = resolve_swarm(bstate)
		if target_seq and sw and sw.head > 0 then
			stop_replay(bstate)
			bstate.replay_seq = step_post(sw, target_seq - 1, 1)
			bstate.is_live = (bstate.replay_seq >= sw.head)
			bstate.jump_seq = bstate.replay_seq
			bstate.expanded[bstate.replay_seq] = true
			bstate.tab = "signals"
		end
		return true
	elseif act == "replay:first" then
		local sw = resolve_swarm(bstate)
		if sw and sw.head > 0 then
			stop_replay(bstate)
			bstate.replay_seq = first_post(sw)
			bstate.is_live = (sw.head <= bstate.replay_seq)
		end
		return true
	elseif act == "replay:prev" then
		local sw = resolve_swarm(bstate)
		if sw and sw.head > 0 then
			stop_replay(bstate)
			local cur = effective_replay_seq(bstate, sw)
			bstate.replay_seq = step_post(sw, cur, -1)
			bstate.is_live = (bstate.replay_seq >= sw.head)
		end
		return true
	elseif act == "replay:next" then
		local sw = resolve_swarm(bstate)
		if sw and sw.head > 0 then
			stop_replay(bstate)
			local cur = effective_replay_seq(bstate, sw)
			bstate.replay_seq = step_post(sw, cur, 1)
			bstate.is_live = (bstate.replay_seq >= sw.head)
		end
		return true
	elseif act == "replay:live" then
		local sw = resolve_swarm(bstate)
		stop_replay(bstate)
		bstate.is_live = true
		if sw then bstate.replay_seq = sw.head end
		return true
	elseif act == "replay:play" then
		local sw = resolve_swarm(bstate, false)
		if not sw or sw.head <= first_post(sw) then return false end
		if bstate.playing then
			stop_replay(bstate)
		else
			local cur = effective_replay_seq(bstate, sw)
			if cur >= sw.head then
				bstate.replay_seq = first_post(sw)
			else
				bstate.replay_seq = cur
			end
			bstate.is_live = false
			bstate.playing = true
			schedule_replay_step(bstate)
		end
		return true
	elseif act == "replay:speed" then
		local cur = bstate.replay_speed or 1
		if cur == 1 then
			bstate.replay_speed = 2
		elseif cur == 2 then
			bstate.replay_speed = 0.5
		else
			bstate.replay_speed = 1
		end
		return true
	elseif act == "picker:toggle" then
		bstate.picker_open = not bstate.picker_open
		return true
	elseif act == "picker:close" then
		bstate.picker_open = false
		return true
	elseif act == "picker:clear_search" then
		bstate.board_search = ""
		return true
	elseif act:sub(1, 14) == "picker:filter:" then
		local mode = act:sub(15)
		if mode == "active" or mode == "needs_you" or mode == "all" then
			bstate.board_filter = mode
			return true
		end
		return false
	elseif act:sub(1, 13) == "swarm:select:" then
		local target_id = act:sub(14)
		return select_swarm(bstate, target_id, true)
	elseif act == "swarm:next" or act == "swarm:prev" then
		local now_s = now_epoch_sec()
		local active_list = classify_swarms(now_s)
		local mode = effective_board_filter(bstate, #active_list)
		local scoped = filter_boards(mode, "", now_s)
		if #scoped == 0 then return false end
		local cur_i = nil
		for i, s in ipairs(scoped) do
			if s.id == bstate.swarm_id then cur_i = i; break end
		end
		local target_i
		if not cur_i then
			target_i = 1
		elseif act == "swarm:next" then
			target_i = math.min(#scoped, cur_i + 1)
		else
			target_i = math.max(1, cur_i - 1)
		end
		return select_swarm(bstate, scoped[target_i].id, false)
	end
	return false
end

tern.block.define("board", {
	init = function(cx)
		local id = tostring(cx.pane or cx)
		state.blocks[id] = cx
		local bstate = {
			id = id,
			cx = cx,
			swarm_id = state.swarms[1] and state.swarms[1].id or nil,
			picker_open = false,
			board_filter = nil,
			board_search = "",
			tab = "signals",
			graph_mode = "hive",
			show_killed = false,
			newest_first = true,
			msg_limit = 40,
			thread_filter = nil,
			agent_filter = nil,
			kind_filter = "all",
			query = "",
			focused_bee = nil,
			expanded = {},
			is_live = true,
			replay_seq = nil,
			replay_speed = 1,
			playing = false,
			play_timer = nil,
			loading_swarm_id = nil,
			refreshing = false,
			load_seq = 0,
			reel_index = nil,
			reel_compare = false,
			jump_seq = nil,
			bee_blobs = {},
			bee_blobs_count = 0,
			frame_blobs = {},
			frame_blobs_count = 0,
			hive_cache = nil,
			hive_cache_map = {},
			hive_cache_order = {},
		}
		state.block_states[id] = bstate
		if bstate.swarm_id then
			state.block_swarms[id] = bstate.swarm_id
			local sw = state.by_id[bstate.swarm_id]
			if sw and not sw.is_full then
				bstate.loading_swarm_id = bstate.swarm_id
				schedule_deferred_hydrate(bstate, bstate.swarm_id, true)
			end
		elseif state.initialized then
			refresh_swarms(true)
		end
		return bstate
	end,

	unmount = function(bstate)
		stop_replay(bstate)
		state.blocks[bstate.id] = nil
		state.block_states[bstate.id] = nil
		state.block_swarms[bstate.id] = nil
	end,

	title = function(bstate)
		local sw = bstate and bstate.swarm_id and state.by_id[bstate.swarm_id] or primary_swarm()
		if sw then
			if sw.working > 0 then
				return string.format("Swarm (%d run · #%d)", sw.working, sw.head)
			end
			return string.format("Swarm (#%d) · %s", sw.head, truncate(sw.title, 28))
		end
		return "Swarm Board"
	end,

	font = "sans",

	event = function(bstate, ev, cx)
		if type(ev) ~= "table" then return false end
		if ev.ev == "action" and type(ev.act) == "string" then
			if ev.act == "escape" or ev.act == "submit" then
				local is_board_search = type(ev.id) == "string" and ev.id:find("board_search", 1, true) ~= nil
				if is_board_search then
					if ev.act == "escape" then
						bstate.picker_open = false
					elseif ev.act == "submit" and trim(bstate.board_search or "") ~= "" then
						local now_s = now_epoch_sec()
						local active_list = classify_swarms(now_s)
						local mode = effective_board_filter(bstate, #active_list)
						local matched = filter_boards(mode, bstate.board_search, now_s)
						if matched[1] then
							select_swarm(bstate, matched[1].id, true)
						end
					end
				elseif ev.act == "escape" then
					bstate.query = ""
				end
				if cx and cx.frame then
					pcall(function() cx:frame({ { "focus", tern.json.null } }) end)
				end
				return true
			end
			return handle_action(bstate, ev.act, cx or bstate.cx)
		elseif ev.ev == "change" and type(ev.id) == "string" then
			if ev.id:find("board_search", 1, true) then
				bstate.board_search = tostring(ev.value or "")
				return true
			elseif ev.id:find("wire_search", 1, true) then
				bstate.query = tostring(ev.value or "")
				return true
			end
		end
		return false
	end,

	key = function(bstate, key, cx)
		if type(key) ~= "table" or key.ctrl or key.alt or key.meta then return false end
		local name = key.name
		if name == "r" then
			return handle_action(bstate, "refresh", cx or bstate.cx)
		elseif name == "b" then
			bstate.picker_open = not bstate.picker_open
			return true
		elseif name == "1" then
			bstate.tab = "signals"
			return true
		elseif name == "2" then
			bstate.tab = "reel"
			return true
		elseif name == "3" then
			bstate.tab = "roster"
			return true
		elseif name == "h" then
			bstate.graph_mode = (bstate.graph_mode == "hive") and "mentions" or "hive"
			return true
		elseif name == "k" then
			bstate.show_killed = not bstate.show_killed
			return true
		elseif name == "f" then
			bstate.newest_first = not bstate.newest_first
			return true
		elseif name == "0" then
			return handle_action(bstate, "filter:clear", cx or bstate.cx)
		elseif name == "[" then
			return handle_action(bstate, "swarm:prev", cx or bstate.cx)
		elseif name == "]" then
			return handle_action(bstate, "swarm:next", cx or bstate.cx)
		elseif name == "," or name == "left" then
			return handle_action(bstate, "replay:prev", cx or bstate.cx)
		elseif name == "." or name == "right" then
			return handle_action(bstate, "replay:next", cx or bstate.cx)
		elseif name == "p" or name == "space" then
			return handle_action(bstate, "replay:play", cx or bstate.cx)
		elseif name == "s" then
			return handle_action(bstate, "replay:speed", cx or bstate.cx)
		elseif name == "l" then
			return handle_action(bstate, "replay:live", cx or bstate.cx)
		elseif name == "q" then
			return handle_action(bstate, "close", cx or bstate.cx)
		elseif name == "escape" then
			if bstate.picker_open then
				bstate.picker_open = false
				return true
			end
			if bstate.thread_filter or bstate.agent_filter or bstate.kind_filter ~= "all" or (bstate.query and bstate.query ~= "") then
				return handle_action(bstate, "filter:clear", cx or bstate.cx)
			end
			return handle_action(bstate, "close", cx or bstate.cx)
		end
		return false
	end,

	view = function(bstate, cx)
		bstate.cx = cx
		state.blocks[bstate.id] = cx
		state.block_states[bstate.id] = bstate
		local ok, result = pcall(build_board_view, bstate, cx)
		if ok then return result end
		tern.log.error("swarm-board", "board.view failed", tostring(result))
		return { main = ui.text(ui.span("Swarm Board error: " .. tostring(result), "error")) }
	end,
})

local function tick()
	refresh_swarms(false)
	local interval = has_open_blocks() and ACTIVE_POLL_MS or IDLE_POLL_MS
	tern.timer(interval, tick)
end

-- Defer initial discovery off module load so `tern plugin check` (<250ms) and `load` (<2000ms)
-- finish in < 5 ms with zero synchronous disk I/O.
local function initial_tick()
	refresh_swarms(true)
	local interval = has_open_blocks() and ACTIVE_POLL_MS or IDLE_POLL_MS
	tern.timer(interval, tick)
end

tern.timer(50, initial_tick)
