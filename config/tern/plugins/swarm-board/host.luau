-- Live Antigravity /swarm board host plugin for Tern (Desktop + Android).
-- Reads ~/.gemini/antigravity-cli/brain/<id>/.system_generated/swarm/{swarm,plan,members}.json
-- and board.jsonl directly via tern.fs without spawning external processes.

local ui = tern.ui

local HOME = tern.getenv("HOME") or ""
local BRAIN_DIR = HOME ~= "" and (HOME .. "/.gemini/antigravity-cli/brain") or ""

local ACTIVE_POLL_MS = 2000
local IDLE_POLL_MS = 5000
local BACKGROUND_POLL_MS = 15000
local PRIMARY_BOARD_FALLBACK_MS = 20000
local DISCOVERY_OPEN_MS = 15000
local DISCOVERY_IDLE_MS = 30000
local MAX_FILE_BYTES = 4 * 1024 * 1024
local TAIL_SLICE_BYTES = 256 * 1024
local MAX_STORED_MESSAGES = 80
local PREVIEW_CHARS = 420
local PREVIEW_LINES = 8

local state = {
	swarms = {},
	by_id = {},
	cache = {},
	last_discovery_ms = 0,
	last_refresh_ms = 0,
	error = nil,
	blocks = {},
	block_swarms = {},
	widget_swarm_ref = false,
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
		last -= 1
	end
	return s:sub(first, last)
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
			n -= 1
			break
		end
		n -= 1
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
	-- Bound slice before whitespace collapsing so multi-KB messages stay O(max_chars).
	local head_limit = math.min(#s, first + max_chars * 6 + 64)
	local head = s:sub(first, head_limit)
	if head_limit < #s then
		local len = #head
		while len > 0 do
			local b = head:byte(len)
			if b < 0x80 then
				break
			elseif b >= 0xC0 then
				len -= 1
				break
			end
			len -= 1
		end
		head = head:sub(1, len)
	end
	local flat = trim(head:gsub("[\r\n\t]+", " "):gsub("  +", " "))
	if head_limit < #s and utf8 and utf8.len then
		local ok, nchars = pcall(utf8.len, flat)
		if ok and nchars and nchars <= max_chars then
			if nchars == max_chars then
				return truncate(flat, max_chars)
			end
			return flat .. "…"
		end
	end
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
	if hms then return hms end
	local iso = t:match("T(%d%d:%d%d:%d%d)")
	if iso then return iso end
	return truncate(t, 19)
end

local function safe_read(path)
	local ok, content = pcall(tern.fs.read, path, MAX_FILE_BYTES)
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

local function normalize_member_state(m)
	if type(m) ~= "table" then return "waiting" end
	if m.killed == true then return "killed" end
	local phase = string.upper(tostring(m.phase or ""))
	local desired = string.upper(tostring(m.desired_state or ""))
	if phase == "KILLED" or desired == "KILLED" then return "killed" end
	if phase == "WORKING" or phase == "RUNNING" or m.wake_mode == "working" and phase ~= "WAITING" and phase ~= "STOPPED" then
		if phase == "WORKING" or phase == "RUNNING" then
			return "working"
		end
	end
	if phase == "STOPPED" then return "stopped" end
	return "waiting"
end

local STATE_ORDER = {
	working = 1,
	waiting = 2,
	stopped = 3,
	killed = 4,
}

local function state_tone(st)
	if st == "working" then return "accent" end
	if st == "waiting" then return "info" end
	if st == "stopped" then return "warning" end
	return "muted"
end

local function state_dot(st)
	if st == "working" then return "success" end
	if st == "waiting" then return "accent" end
	if st == "stopped" then return "warning" end
	return "muted"
end

local function group_tone(st)
	if st == "done" then return "success" end
	if st == "in_progress" then return "accent" end
	if st == "failed" then return "error" end
	if st == "skipped" then return "muted" end
	return "warning"
end

local function group_dot(st)
	if st == "done" then return "success" end
	if st == "in_progress" then return "accent" end
	if st == "failed" then return "error" end
	return "muted"
end

local function parse_board_tail(raw)
	if type(raw) ~= "string" or raw == "" then
		return {}, 0, ""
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
				msgs[#msgs + 1] = {
					seq = tonumber(item.seq) or 0,
					agent = tostring(item.agent or "?"),
					text = tostring(item.text or ""),
					time = tostring(item.time or ""),
				}
			end
		end
	end

	if #msgs > MAX_STORED_MESSAGES then
		local trimmed = {}
		local start = #msgs - MAX_STORED_MESSAGES + 1
		for i = start, #msgs do
			trimmed[#trimmed + 1] = msgs[i]
		end
		msgs = trimmed
	end

	local head = 0
	local last_time = ""
	if #msgs > 0 then
		head = msgs[#msgs].seq
		last_time = msgs[#msgs].time
	end
	return msgs, head, last_time
end

local function parse_and_cache_swarm(conv_id, swarm_meta, members_raw, plan_raw, board_raw, t)
	local members_doc = safe_json(members_raw) or {}
	local plan_doc = safe_json(plan_raw)
	local messages, head, last_post_time = parse_board_tail(board_raw)

	local members = {}
	local working, waiting, stopped, killed = 0, 0, 0, 0
	local raw_members = type(members_doc.members) == "table" and members_doc.members or {}
	for name, info in pairs(raw_members) do
		local st = normalize_member_state(info)
		if st == "working" then
			working += 1
		elseif st == "waiting" then
			waiting += 1
		elseif st == "stopped" then
			stopped += 1
		else
			killed += 1
		end
		local role = tostring((type(info) == "table" and info.role) or "worker")
		local model = type(info) == "table" and (info.applied_model or info.model or info.desired_model) or ""
		local ws = type(info) == "table" and tostring(info.workspace_mode or "inherit") or "inherit"
		local last_read = type(info) == "table" and (tonumber(info.last_read_seq) or 0) or 0
		members[#members + 1] = {
			name = tostring(name),
			role = role,
			state = st,
			model = tostring(model or ""),
			short_model = short_model(tostring(model or "")),
			workspace = ws,
			last_read_seq = last_read,
		}
	end

	table.sort(members, function(a, b)
		local oa = STATE_ORDER[a.state] or 9
		local ob = STATE_ORDER[b.state] or 9
		if oa ~= ob then return oa < ob end
		if a.role ~= b.role then
			if a.role == "coordinator" then return true end
			if b.role == "coordinator" then return false end
		end
		if a.last_read_seq ~= b.last_read_seq then
			return a.last_read_seq > b.last_read_seq
		end
		return a.name < b.name
	end)

	local groups = {}
	local groups_done = 0
	if type(plan_doc) == "table" and type(plan_doc.groups) == "table" then
		for _, g in ipairs(plan_doc.groups) do
			if type(g) == "table" then
				local gst = tostring(g.status or "pending")
				if gst == "done" then groups_done += 1 end
				groups[#groups + 1] = {
					name = tostring(g.name or "—"),
					owner = tostring(g.owner or "—"),
					status = gst,
					summary = tostring(g.summary or ""),
				}
			end
		end
	end

	local title = trim(tostring(members_doc.title or ""))
	if title == "" then
		title = "Swarm " .. conv_id:sub(1, 8)
	end

	local created_at = tostring(swarm_meta.created_at or "")
	local sort_time = last_post_time ~= "" and last_post_time or created_at:gsub("T", " "):gsub("Z$", "")
	local alive_workers = 0
	for _, m in ipairs(members) do
		if m.role ~= "coordinator" and m.state ~= "killed" then
			alive_workers += 1
		end
	end

	local data = {
		id = conv_id,
		short_id = conv_id:sub(1, 8),
		title = title,
		created_at = created_at,
		last_post_time = last_post_time,
		sort_time = sort_time,
		head = head,
		members = members,
		working = working,
		waiting = waiting,
		stopped = stopped,
		killed = killed,
		alive_workers = alive_workers,
		plan_goal = type(plan_doc) == "table" and tostring(plan_doc.goal or "") or "",
		groups = groups,
		groups_done = groups_done,
		messages = messages,
	}

	local board_len = #board_raw
	local board_tail = board_len > 128 and board_raw:sub(-128) or board_raw
	state.cache[conv_id] = {
		swarm_meta = swarm_meta,
		members_raw = members_raw,
		plan_raw = plan_raw,
		board_len = board_len,
		board_tail = board_tail,
		last_checked_ms = t,
		last_board_ms = t,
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
	local t = (opts and opts.now) or now_ms()

	if cached and not force then
		local hot = is_primary or is_open
		if not hot and (t - cached.last_checked_ms) < BACKGROUND_POLL_MS then
			return cached.data, false
		end

		local members_raw = safe_read(dir .. "/members.json") or ""
		local plan_raw = safe_read(dir .. "/plan.json") or ""
		cached.last_checked_ms = t

		local meta_changed = (members_raw ~= cached.members_raw) or (plan_raw ~= cached.plan_raw)
		local need_board = meta_changed or (hot and (t - cached.last_board_ms) >= PRIMARY_BOARD_FALLBACK_MS)
		if not need_board then
			return cached.data, false
		end

		local board_raw = safe_read(dir .. "/board.jsonl") or ""
		cached.last_board_ms = t
		local board_len = #board_raw
		local board_tail = board_len > 128 and board_raw:sub(-128) or board_raw
		if not meta_changed and board_len == cached.board_len and board_tail == cached.board_tail then
			return cached.data, false
		end
		return parse_and_cache_swarm(conv_id, cached.swarm_meta, members_raw, plan_raw, board_raw, t), true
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
		and cached.members_raw == members_raw
		and cached.plan_raw == plan_raw
		and cached.board_len == board_len
		and cached.board_tail == board_tail
	then
		cached.last_checked_ms = t
		cached.last_board_ms = t
		return cached.data, false
	end

	return parse_and_cache_swarm(conv_id, swarm_meta, members_raw, plan_raw, board_raw, t), true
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
			state.block_swarms[id] = nil
		end
	end
	return any
end

local function primary_swarm()
	return state.swarms[1]
end

local function widget_summary()
	local sw = primary_swarm()
	if not sw then
		return "Swarm · —", "muted", 0
	end
	if sw.working > 0 then
		return string.format("Swarm · %d run · #%d", sw.working, sw.head), "accent", 1
	end
	if sw.alive_workers > 0 then
		return string.format("Swarm · %d wait · #%d", sw.alive_workers, sw.head), "muted", 0.5
	end
	return string.format("Swarm · #%d", sw.head), "muted", 0
end

local function build_widget_card()
	local rows = {}
	local sw = primary_swarm()
	if not sw then
		rows[#rows + 1] = {
			heading = true,
			text = "Antigravity Swarm",
		}
		rows[#rows + 1] = {
			text = "Активных роёв пока нет",
			tone = "muted",
		}
		rows[#rows + 1] = {
			id = "ctrl",
			label = "Alt+S",
			text = "",
			tone = "muted",
			actions = {
				{ id = "refresh", label = "Обновить" },
				{ id = "open", label = "Открыть" },
			},
		}
		return rows
	end

	rows[#rows + 1] = {
		heading = true,
		text = truncate(sw.title, 42),
		label = "#" .. tostring(sw.head),
	}

	local status_str = string.format("%d run · %d wait · %d killed", sw.working, sw.waiting, sw.killed)
	rows[#rows + 1] = {
		label = "Ростер",
		text = status_str,
		tone = sw.working > 0 and "accent" or "muted",
	}

	if #sw.groups > 0 then
		local frac = sw.groups_done / #sw.groups
		rows[#rows + 1] = {
			label = "План",
			text = string.format("%d/%d готово", sw.groups_done, #sw.groups),
			meter = frac,
			tone = sw.groups_done == #sw.groups and "accent" or nil,
		}
	end

	-- Active or most recent members
	local shown_members = 0
	for _, m in ipairs(sw.members) do
		local include = m.state ~= "killed" or (sw.working == 0 and sw.waiting == 0 and shown_members < 4)
		if include and #rows < 24 then
			rows[#rows + 1] = {
				label = truncate(m.name .. " · " .. m.short_model, 64),
				text = m.state .. " · #" .. tostring(m.last_read_seq),
				tone = m.state == "working" and "accent" or "muted",
			}
			shown_members += 1
			if shown_members >= 6 then break end
		end
	end

	-- Latest 3 board posts
	if #sw.messages > 0 and #rows < 27 then
		rows[#rows + 1] = { heading = true, text = "Последние сообщения" }
		local from = math.max(1, #sw.messages - 2)
		for i = #sw.messages, from, -1 do
			if #rows >= 30 then break end
			local msg = sw.messages[i]
			rows[#rows + 1] = {
				label = truncate("#" .. tostring(msg.seq) .. " · " .. msg.agent, 48),
				text = one_line(msg.text, 56),
				tone = "muted",
			}
		end
	end

	local time_label = short_time(sw.last_post_time)
	rows[#rows + 1] = {
		id = "ctrl",
		label = time_label ~= "" and time_label or sw.short_id,
		text = "",
		tone = "muted",
		actions = {
			{ id = "refresh", label = "Обновить" },
			{ id = "open", label = "Борда" },
		},
	}

	return rows
end

local function build_widget_view()
	local text, tone, val = widget_summary()
	return {
		text = text,
		tone = tone,
		value = val,
		card = build_widget_card(),
	}
end

local function notify_views(swarms_changed, force)
	local new_primary = primary_swarm()
	local primary_ref = new_primary or false
	if force or state.widget_view == nil or primary_ref ~= state.widget_swarm_ref then
		state.widget_swarm_ref = primary_ref
		state.widget_view = build_widget_view()
		tern.chrome.refresh()
	end
	if force or swarms_changed then
		for id, block_cx in pairs(state.blocks) do
			if block_cx then
				local ok = pcall(function() block_cx:render() end)
				if not ok then
					state.blocks[id] = nil
					state.block_swarms[id] = nil
				end
			else
				state.blocks[id] = nil
				state.block_swarms[id] = nil
			end
		end
	end
end

local function sort_swarms(list)
	table.sort(list, function(a, b)
		local a_run = a.working > 0
		local b_run = b.working > 0
		if a_run ~= b_run then return a_run end
		local a_live = a.alive_workers > 0
		local b_live = b.alive_workers > 0
		if a_live ~= b_live then return a_live end
		if a.sort_time ~= b.sort_time then
			return a.sort_time > b.sort_time
		end
		return a.id > b.id
	end)
end

local function refresh_swarms(force_discovery)
	if BRAIN_DIR == "" then
		state.error = "HOME не задан"
		return
	end
	local t = now_ms()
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

	local prev_primary_id = state.swarms[1] and state.swarms[1].id or nil
	local list = {}
	local by_id = {}
	local any_changed = false
	for _, conv_id in ipairs(ids) do
		local sw, changed = load_swarm(conv_id, {
			force = force_discovery,
			is_open = open_swarm_ids[conv_id] == true,
			is_primary = conv_id == prev_primary_id,
			now = t,
		})
		if sw then
			list[#list + 1] = sw
			by_id[conv_id] = sw
			if changed then any_changed = true end
		end
	end
	sort_swarms(list)

	if need_discovery then
		for conv_id in pairs(state.cache) do
			if not by_id[conv_id] then
				state.cache[conv_id] = nil
				any_changed = true
			end
		end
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
	state.error = nil
	state.last_refresh_ms = t
	notify_views(any_changed, force_discovery)
end

-- Prebuild initial empty widget view so `render` stays strictly O(1) with zero allocations.
state.widget_view = build_widget_view()

tern.chrome.widget("swarm", {
	name = "Swarm Board",
	description = "Живой статус Antigravity /swarm: воркеры, план и последние сообщения борды",
	icon = "layers",
	styles = { "text", "ring" },
	render = function()
		return state.widget_view
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "swarm" then return false end
	if ev.act == "refresh" then
		refresh_swarms(true)
		return true
	end
	if ev.act == "open" then
		if cx and cx.new_block then
			cx:new_block("swarm-board.board", {})
		end
		return true
	end
	return false
end)

local function resolve_swarm(bstate)
	if bstate.swarm_id and state.by_id[bstate.swarm_id] then
		state.block_swarms[bstate.id] = bstate.swarm_id
		return state.by_id[bstate.swarm_id]
	end
	local sw = state.swarms[1]
	if sw then
		bstate.swarm_id = sw.id
		state.block_swarms[bstate.id] = sw.id
	end
	return sw
end

local function swarm_index(id)
	for i, s in ipairs(state.swarms) do
		if s.id == id then return i end
	end
	return 1
end

local function truncate_message_body(text)
	local lines = {}
	local total = 0
	for line in (text .. "\n"):gmatch("(.-)\n") do
		total += 1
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

local function collect_agents(messages)
	local counts = {}
	local order = {}
	for i = #messages, 1, -1 do
		local a = messages[i].agent
		if not counts[a] then
			counts[a] = 0
			order[#order + 1] = a
		end
		counts[a] += 1
	end
	return order, counts
end

local function build_board_view(bstate)
	local sw = resolve_swarm(bstate)
	local parts = {}

	-- Top toolbar
	local nav_buttons = {
		ui.button("Всё", {
			variant = bstate.tab == "all" and "primary" or "default",
			keys = { "1" },
			actions = { click = "tab:all" },
		}),
		ui.button("Ростер", {
			variant = bstate.tab == "roster" and "primary" or "default",
			keys = { "2" },
			actions = { click = "tab:roster" },
		}),
		ui.button("Борда", {
			variant = bstate.tab == "board" and "primary" or "default",
			keys = { "3" },
			actions = { click = "tab:board" },
		}),
		ui.button(bstate.show_killed and "Скрыть убитых" or "Показать убитых", {
			variant = bstate.show_killed and "default" or "quiet",
			keys = { "k" },
			actions = { click = "toggle:killed" },
		}),
		ui.button(bstate.newest_first and "Новые ↑" or "Хронология ↓", {
			variant = "quiet",
			keys = { "f" },
			actions = { click = "toggle:order" },
		}),
		ui.button("Обновить", {
			variant = "default",
			keys = { "r" },
			actions = { click = "refresh" },
		}),
		ui.button("Закрыть", {
			variant = "quiet",
			keys = { "q" },
			actions = { click = "close" },
		}),
	}

	if #state.swarms > 1 and sw then
		local idx = swarm_index(sw.id)
		table.insert(nav_buttons, 6, ui.button("◀", {
			variant = "quiet",
			title = "Предыдущий рой ([)",
			disabled = idx >= #state.swarms,
			actions = { click = "swarm:next" },
		}))
		table.insert(nav_buttons, 7, ui.button("▶", {
			variant = "quiet",
			title = "Более новый рой (])",
			disabled = idx <= 1,
			actions = { click = "swarm:prev" },
		}))
	end

	if not sw then
		parts[#parts + 1] = ui.row({
			ui.text(ui.span("Antigravity Swarm Board", "strong accent")),
			ui.badge("Нет активных роёв", "muted"),
		})
		parts[#parts + 1] = ui.row(nav_buttons)
		parts[#parts + 1] = ui.card("Ожидание /swarm", {
			ui.text(ui.span("Запусти /swarm в AGY — борда подхватит его автоматически из ~/.gemini/antigravity-cli/brain.", "muted")),
		}, { icon = "layers" })
		return { main = ui.col(parts) }
	end

	local idx = swarm_index(sw.id)
	local header_badges = {
		ui.text(ui.span(sw.title, "strong")),
		ui.badge(
			sw.working > 0 and ("ACTIVE · " .. tostring(sw.working) .. " run")
				or (sw.alive_workers > 0 and "IDLE" or "DONE"),
			sw.working > 0 and "accent" or (sw.alive_workers > 0 and "info" or "success")
		),
		ui.badge("#" .. tostring(sw.head), "muted"),
	}
	if #state.swarms > 1 then
		header_badges[#header_badges + 1] = ui.badge(tostring(idx) .. "/" .. tostring(#state.swarms), "muted")
	end

	parts[#parts + 1] = ui.row(header_badges)
	parts[#parts + 1] = ui.row(nav_buttons)

	-- Stats strip
	local stat_items = {
		{ label = "В работе", value = sw.working, tone = sw.working > 0 and "accent" or "muted" },
		{ label = "Ожидают", value = sw.waiting, tone = sw.waiting > 0 and "info" or "muted" },
		{ label = "Завершены", value = sw.killed, tone = "muted" },
		{ label = "Сообщений", value = "#" .. tostring(sw.head), sub = short_time(sw.last_post_time) },
	}
	if #sw.groups > 0 then
		stat_items[#stat_items + 1] = {
			label = "План",
			value = string.format("%d/%d", sw.groups_done, #sw.groups),
			tone = sw.groups_done == #sw.groups and "success" or "accent",
		}
	end
	parts[#parts + 1] = ui.stats(stat_items)

	-- Plan card
	if (bstate.tab == "all" or bstate.tab == "roster") and (sw.plan_goal ~= "" or #sw.groups > 0) then
		local plan_children = {}
		if sw.plan_goal ~= "" then
			plan_children[#plan_children + 1] = ui.text({
				ui.span("Цель: ", "muted strong"),
				ui.span(sw.plan_goal),
			})
		end
		if #sw.groups > 0 then
			local g_rows = {}
			for i, g in ipairs(sw.groups) do
				g_rows[#g_rows + 1] = {
					id = "g:" .. tostring(i),
					cells = {
						{ text = g.name, dot = group_dot(g.status) },
						{ text = g.owner },
						{ badge = { text = g.status, tone = group_tone(g.status) } },
						{ text = truncate(g.summary, 96) },
					},
				}
			end
			plan_children[#plan_children + 1] = ui.table({
				{ id = "group", head = "Этап", grow = 1 },
				{ id = "owner", head = "Воркер" },
				{ id = "status", head = "Статус" },
				{ id = "summary", head = "Описание", grow = 2 },
			}, g_rows)
		end
		parts[#parts + 1] = ui.card("План роя", plan_children, {
			icon = "plan",
			meta = string.format("%d/%d", sw.groups_done, #sw.groups),
		})
	end

	-- Roster card
	if bstate.tab == "all" or bstate.tab == "roster" then
		local r_rows = {}
		local hidden_killed = 0
		for _, m in ipairs(sw.members) do
			if m.state == "killed" and not bstate.show_killed then
				hidden_killed += 1
			else
				local is_filtered = bstate.agent_filter == m.name
				r_rows[#r_rows + 1] = {
					id = "m:" .. m.name,
					cells = {
						{ text = m.name, dot = state_dot(m.state) },
						{ badge = { text = m.state, tone = state_tone(m.state) } },
						{ text = m.short_model },
						{ text = "#" .. tostring(m.last_read_seq) },
						{
							button = {
								text = is_filtered and "Сброс" or "Сообщения",
								act = is_filtered and "agent:all" or ("agent:" .. m.name),
								variant = is_filtered and "primary" or "quiet",
							},
						},
					},
				}
			end
		end

		local roster_children = {}
		if #r_rows > 0 then
			roster_children[#roster_children + 1] = ui.table({
				{ id = "member", head = "Участник", grow = 1 },
				{ id = "state", head = "Статус" },
				{ id = "model", head = "Модель", grow = 1 },
				{ id = "seq", head = "Прочитано" },
				{ id = "filter", head = "" },
			}, r_rows)
		else
			roster_children[#roster_children + 1] = ui.text(ui.span("Нет активных участников — нажми [k], чтобы показать завершённых.", "muted"))
		end
		if hidden_killed > 0 then
			roster_children[#roster_children + 1] = ui.text(ui.span(
				string.format("Скрыто завершённых воркеров: %d (клавиша k или кнопка «Показать убитых»)", hidden_killed),
				"muted"
			))
		end

		parts[#parts + 1] = ui.card("Ростер", roster_children, {
			icon = "agents",
			meta = string.format("%d active / %d total", sw.working + sw.waiting, #sw.members),
		})
	end

	-- Board messages card
	if bstate.tab == "all" or bstate.tab == "board" then
		local board_children = {}
		local agents, counts = collect_agents(sw.messages)
		local filter_btns = {
			ui.button("Все (" .. tostring(#sw.messages) .. ")", {
				variant = bstate.agent_filter == nil and "primary" or "default",
				actions = { click = "agent:all" },
			}),
		}
		for i = 1, math.min(7, #agents) do
			local a = agents[i]
			filter_btns[#filter_btns + 1] = ui.button(a .. " (" .. tostring(counts[a]) .. ")", {
				variant = bstate.agent_filter == a and "primary" or "quiet",
				actions = { click = "agent:" .. a },
			})
		end
		filter_btns[#filter_btns + 1] = ui.button(
			bstate.msg_limit <= 25 and "Показать 60" or "Показать 25",
			{ variant = "quiet", actions = { click = "toggle:limit" } }
		)
		board_children[#board_children + 1] = ui.row(filter_btns)

		local filtered = {}
		for _, m in ipairs(sw.messages) do
			if not bstate.agent_filter or m.agent == bstate.agent_filter then
				filtered[#filtered + 1] = m
			end
		end

		local start_i = math.max(1, #filtered - bstate.msg_limit + 1)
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

		if #display == 0 then
			board_children[#board_children + 1] = ui.text(ui.span("Сообщений по выбранному фильтру нет.", "muted"))
		else
			for _, m in ipairs(display) do
				local expanded = bstate.expanded[m.seq] == true
				local body_text = m.text
				local was_cut = false
				if not expanded then
					body_text, was_cut = truncate_message_body(m.text)
				end

				local msg_head = {
					ui.span("#" .. tostring(m.seq) .. " ", "num muted"),
					ui.span(m.agent, m.agent == "coordinator" and "strong accent" or "strong"),
				}
				if m.time ~= "" then
					msg_head[#msg_head + 1] = ui.span("  ·  " .. short_time(m.time), "muted")
				end

				local msg_nodes = {
					ui.md(body_text),
				}
				if was_cut or expanded then
					msg_nodes[#msg_nodes + 1] = ui.row({
						ui.button(expanded and "Свернуть" or "Развернуть целиком", {
							variant = "quiet",
							actions = { click = "msg:" .. tostring(m.seq) },
						}),
					})
				end

				board_children[#board_children + 1] = ui.section(msg_head, msg_nodes)
			end
		end

		local meta = bstate.agent_filter
			and ("фильтр: " .. bstate.agent_filter .. " · " .. tostring(#display) .. "/" .. tostring(#filtered))
			or ("показано " .. tostring(#display) .. " из последних " .. tostring(#sw.messages))

		parts[#parts + 1] = ui.card("Лента борды", board_children, {
			icon = "sessions",
			meta = meta,
		})
	end

	return { main = ui.col(parts) }
end

local function handle_action(bstate, act, cx)
	if act == "refresh" then
		refresh_swarms(true)
		return true
	elseif act == "close" then
		if cx and cx.exit then
			cx:exit(0)
		end
		return true
	elseif act == "tab:all" then
		bstate.tab = "all"
		return true
	elseif act == "tab:roster" then
		bstate.tab = "roster"
		return true
	elseif act == "tab:board" then
		bstate.tab = "board"
		return true
	elseif act == "toggle:killed" then
		bstate.show_killed = not bstate.show_killed
		return true
	elseif act == "toggle:order" then
		bstate.newest_first = not bstate.newest_first
		return true
	elseif act == "toggle:limit" then
		bstate.msg_limit = bstate.msg_limit <= 25 and 60 or 25
		return true
	elseif act == "swarm:next" then
		if #state.swarms > 1 then
			local idx = swarm_index(bstate.swarm_id)
			local nxt = math.min(#state.swarms, idx + 1)
			bstate.swarm_id = state.swarms[nxt].id
			state.block_swarms[bstate.id] = bstate.swarm_id
			bstate.agent_filter = nil
			bstate.expanded = {}
		end
		return true
	elseif act == "swarm:prev" then
		if #state.swarms > 1 then
			local idx = swarm_index(bstate.swarm_id)
			local prev = math.max(1, idx - 1)
			bstate.swarm_id = state.swarms[prev].id
			state.block_swarms[bstate.id] = bstate.swarm_id
			bstate.agent_filter = nil
			bstate.expanded = {}
		end
		return true
	elseif act == "agent:all" then
		bstate.agent_filter = nil
		return true
	elseif act:sub(1, 6) == "agent:" then
		local target = act:sub(7)
		if bstate.agent_filter == target then
			bstate.agent_filter = nil
		else
			bstate.agent_filter = target
			if bstate.tab == "roster" then
				bstate.tab = "all"
			end
		end
		return true
	elseif act:sub(1, 4) == "msg:" then
		local seq = tonumber(act:sub(5))
		if seq then
			bstate.expanded[seq] = not bstate.expanded[seq]
		end
		return true
	end
	return false
end

tern.block.define("board", {
	init = function(cx)
		local id = tostring(cx.pane or cx)
		state.blocks[id] = cx
		refresh_swarms(true)
		return {
			id = id,
			cx = cx,
			swarm_id = state.swarms[1] and state.swarms[1].id or nil,
			tab = "all",
			show_killed = false,
			newest_first = true,
			msg_limit = 25,
			agent_filter = nil,
			expanded = {},
		}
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
		if type(ev) == "table" and ev.ev == "action" and type(ev.act) == "string" then
			local changed = handle_action(bstate, ev.act, cx or bstate.cx)
			if changed then
				return true
			end
		end
		return false
	end,

	key = function(bstate, key, cx)
		if type(key) ~= "table" or key.ctrl then return false end
		local name = key.name
		if name == "r" then
			refresh_swarms(true)
			return true
		elseif name == "1" then
			bstate.tab = "all"
			return true
		elseif name == "2" then
			bstate.tab = "roster"
			return true
		elseif name == "3" then
			bstate.tab = "board"
			return true
		elseif name == "k" then
			bstate.show_killed = not bstate.show_killed
			return true
		elseif name == "f" then
			bstate.newest_first = not bstate.newest_first
			return true
		elseif name == "0" then
			bstate.agent_filter = nil
			return true
		elseif name == "[" then
			return handle_action(bstate, "swarm:next", cx or bstate.cx)
		elseif name == "]" then
			return handle_action(bstate, "swarm:prev", cx or bstate.cx)
		elseif name == "q" or name == "escape" then
			return handle_action(bstate, "close", cx or bstate.cx)
		end
		return false
	end,

	view = function(bstate, cx)
		bstate.cx = cx
		state.blocks[bstate.id] = cx
		local ok, result = pcall(build_board_view, bstate)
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

refresh_swarms(true)
tern.timer(IDLE_POLL_MS, tick)
