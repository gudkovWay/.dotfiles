--!nonstrict
local BLOCK_KIND = "tg-post.preview"

local outbox = tern.plugin.data .. "/outbox"
local agents_file = tern.plugin.data .. "/agents.json"
pcall(tern.fs.mkdir, outbox)

local watching = {}
local POLL_ACTIVE_MS = 300
local POLL_IDLE_MS = 2000
local ACTIVE_WINDOW_MS = 30000
local active_until = 0
local last_agents_json = nil

local function mark_active()
	active_until = tern.now() + ACTIVE_WINDOW_MS
end

local function local_host(cx, name)
	for _, host in cx.hosts:list() do
		if host.name == name or tostring(host.id) == tostring(name) then
			return host.kind == "local"
		end
	end
	return false
end

local function home_dir(): string
	return tern.getenv("HOME") or "/tmp"
end

local function is_tg_post_file(path: string)
	local lower = path:lower()
	return lower:match("%.tg%.md$") or lower:match("%.tg%.html$") or lower:match("%.tg%.json$")
end

local function is_post_candidate(path: string): boolean
	local lower = path:lower()
	return lower:match("%.md$") ~= nil or lower:match("%.markdown$") ~= nil
		or lower:match("%.html$") ~= nil or lower:match("%.json$") ~= nil
end

local function legacy_manifest(path)
	if not path:match("/post%d*%.json$") then return false end
	local ok, doc = pcall(function()
		return tern.json.decode(tern.fs.read(path, 32768))
	end)
	if not ok or type(doc) ~= "table" or type(doc.file) ~= "string" then return false end
	local file = doc.file:lower()
	if not (file:match("%.html$") or file:match("%.md$") or file:match("%.markdown$")) then return false end
	if doc.schema ~= nil then return doc.schema == "tg-post/v1" end
	return type(doc.project) == "string" and doc.project:find("%S") ~= nil
		and (type(doc.media) == "table" or doc.format == "html" or doc.format == "markdown")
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

local function short_agent_label(agent, pane_info): (string, string)
	local cmd = type(agent.command) == "string" and agent.command or ""
	local prog = pane_info and type(pane_info.program) == "string" and pane_info.program or ""
	local title = pane_info and type(pane_info.title) == "string" and pane_info.title or ""
	local combined = (cmd .. " " .. prog .. " " .. title):lower()
	local kind = "Agent"
	if combined:find("agy", 1, true) or combined:find("antigravity", 1, true) then
		kind = "AGY"
	elseif combined:find("omp", 1, true) then
		kind = "OMP"
	elseif combined:find("claude", 1, true) then
		kind = "Claude"
	elseif combined:find("codex", 1, true) then
		kind = "Codex"
	elseif prog ~= "" then
		kind = prog
	end
	local model = type(agent.model) == "string" and agent.model ~= "" and agent.model or nil
	local short_model = model and (model:match("[^/]+$") or model) or nil
	local label = kind
	if short_model and short_model ~= "" then
		if short_model:lower():find(kind:lower(), 1, true) then
			label = short_model
		else
			label = kind .. " · " .. short_model
		end
	end
	if #label > 24 then
		label = label:sub(1, 23) .. "…"
	end
	local detail = (model or kind) .. " (#" .. tostring(agent.pane) .. ")"
	if type(agent.cwd) == "string" and agent.cwd ~= "" then
		detail = detail .. " · " .. (agent.cwd:match("[^/]+$") or agent.cwd)
	end
	return label, detail
end

local function has_preview_pane(cx): boolean
	local ok, panes = pcall(function() return cx.session:panes() end)
	if not ok or type(panes) ~= "table" then return false end
	for _, p in panes do
		if p.block == BLOCK_KIND then return true end
	end
	return false
end

local function sync_agents(cx)
	local ok_agents, list = pcall(function() return cx.agents:list() end)
	if not ok_agents or type(list) ~= "table" then return end
	local agents = {}
	for _, agent in list do
		if agent.state ~= "exited" and type(agent.pane) == "number" then
			local pane_info = cx.session:pane(agent.pane)
			local tab = cx.session:tab_of(agent.pane)
			local label, detail = short_agent_label(agent, pane_info)
			table.insert(agents, {
				pane = agent.pane,
				tab = tab,
				label = label,
				detail = detail,
				state = agent.state or "idle",
				cwd = type(agent.cwd) == "string" and agent.cwd or "",
			})
		end
	end
	table.sort(agents, function(a, b) return a.pane < b.pane end)

	local panes_map = {}
	local ok_panes, all_panes = pcall(function() return cx.session:panes() end)
	if ok_panes and type(all_panes) == "table" then
		for _, p in all_panes do
			if p.block == BLOCK_KIND and type(p.pane) == "number" then
				local tab = p.tab or cx.session:tab_of(p.pane)
				if tab ~= nil then
					panes_map[tostring(p.pane)] = { tab = tab }
				end
			end
		end
	end

	local encoded = tern.json.encode({ agents = tern.json.array(agents), panes = panes_map })
	if encoded ~= last_agents_json then
		last_agents_json = encoded
		pcall(tern.fs.write, agents_file, encoded)
	end
end

local function resolve_origin_pane(cx, req_pane: number?): number?
	local ok_agents, list = pcall(function() return cx.agents:list() end)
	if not ok_agents or type(list) ~= "table" then return nil end
	local live = {}
	for _, agent in list do
		if agent.state ~= "exited" and type(agent.pane) == "number" then
			live[agent.pane] = agent
		end
	end
	if type(req_pane) == "number" and live[req_pane] then
		return req_pane
	end
	local focused = cx.session:focused()
	if type(focused) == "number" and live[focused] then
		return focused
	end
	local tab = (type(req_pane) == "number" and cx.session:tab_of(req_pane))
		or (type(focused) == "number" and cx.session:tab_of(focused))
		or nil
	if tab ~= nil then
		for _, agent in list do
			if agent.state ~= "exited" and type(agent.pane) == "number" and cx.session:tab_of(agent.pane) == tab then
				return agent.pane
			end
		end
	end
	return nil
end

local function acknowledge(path, request, state, message)
	pcall(tern.fs.write, path:gsub("%.json$", ".ack"), tern.json.encode({
		id = request.id,
		state = state,
		error = message,
	}))
end

local function write_notice(block, id, pane, result)
	pcall(tern.fs.write, outbox .. "/notice_" .. tostring(block) .. ".json", tern.json.encode({
		id = id,
		pane = pane,
		result = result,
	}))
end

local function process_request(cx, path, name)
	local ok, request = pcall(function() return tern.json.decode(tern.fs.read(path, 65536)) end)
	if not ok or type(request) ~= "table" then return end
	if type(request.id) ~= "string" or name ~= request.id .. ".json"
		or type(request.target) ~= "number" or type(request.message) ~= "string" then
		return
	end
	local target
	for _, agent in cx.agents:list() do
		if agent.pane == request.target then
			target = agent
			break
		end
	end
	if target and target.state == "waiting_input" then
		acknowledge(path, request, "queued")
		return
	end
	-- Only one attached window can remove and claim this request.
	if not pcall(tern.fs.remove, path) then return end
	if not target or target.state == "exited" then
		acknowledge(path, request, "error", "Агент недоступен; переключите агента или скопируйте подборку")
		return
	end
	acknowledge(path, request, "sending")

	local sent, why = pcall(function() cx.agents:ask(request.target, request.message) end)
	if not sent then
		local reason = tostring(why or "")
		if reason:find("agent already has a pending prompt", 1, true)
			or reason:lower():find("busy", 1, true) then
			pcall(tern.fs.write, path, tern.json.encode(request))
			acknowledge(path, request, "queued")
			return
		end
		acknowledge(path, request, "error", reason ~= "" and reason or "Не удалось отправить промпт агенту")
		return
	end

	acknowledge(path, request, "sent")
	if type(request.block) == "number" then
		watching[request.block] = { target = request.target, id = request.id }
	end
end

local function poll_outbox(cx)
	local saw_request = false
	local ok_list, entries = pcall(tern.fs.list, outbox)
	if ok_list and type(entries) == "table" then
		for _, name in entries do
			if name:match("^[%d%-]+%.json$") then
				saw_request = true
				local ok, why = pcall(process_request, cx, outbox .. "/" .. name, name)
				if not ok then tern.log.warn("tg-post outbox delivery failed", name, why) end
			end
		end
	end
	if saw_request then mark_active() end
	local preview_open = has_preview_pane(cx)
	if preview_open or saw_request then
		sync_agents(cx)
	end
	local delay = (saw_request or next(watching) ~= nil or tern.now() < active_until) and POLL_ACTIVE_MS or POLL_IDLE_MS
	tern.timer(delay, poll_outbox)
end

tern.timer(POLL_IDLE_MS, poll_outbox)

tern.on("window_start", function(cx)
	sync_agents(cx)
end)

tern.on("pane_created", function(_, cx)
	if has_preview_pane(cx) then sync_agents(cx) end
end)

tern.on("pane_closed", function(ev, cx)
	for block, info in pairs(watching) do
		if info.target == ev.pane then
			write_notice(block, info.id, ev.pane, "closed")
			watching[block] = nil
		elseif block == ev.pane then
			watching[block] = nil
		end
	end
	if has_preview_pane(cx) then sync_agents(cx) end
end)

tern.on("agent_state", function(_, cx)
	if has_preview_pane(cx) then sync_agents(cx) end
end)

tern.on("focus", function(_, cx)
	if has_preview_pane(cx) then sync_agents(cx) end
end)

tern.on("agent_finished", function(ev, cx)
	for block, info in pairs(watching) do
		if info.target == ev.pane then
			write_notice(block, info.id, ev.pane, ev.result or "done")
			watching[block] = nil
		end
	end
	if has_preview_pane(cx) then sync_agents(cx) end
end)

local function open_preview(cx, path: string, how: string?)
	local origin = resolve_origin_pane(cx, nil)
	sync_agents(cx)
	mark_active()
	local args = origin and { path, tostring(origin) } or { path }
	local pane = cx:new_block(BLOCK_KIND, args, how or "beside", { focus = true })
	if not pane then
		cx:toast("error", "Telegram Post block is not ready on this host")
		return
	end
	cx.layout:focus(pane)
end

-- Never steal focus in route.open; Tern honors req.no_focus / --no-focus / --preview.
tern.route.open(function(req, cx)
	if type(req.path) ~= "string" or not local_host(cx, req.host) then return nil end
	if not is_tg_post_file(req.path) and not legacy_manifest(req.path) then return nil end
	if not tern.fs.exists(req.path) then return nil end
	local origin = resolve_origin_pane(cx, req.pane)
	sync_agents(cx)
	mark_active()
	return { block = BLOCK_KIND, args = origin and { req.path, tostring(origin) } or { req.path } }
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
		if is_post_candidate(name) and (not name:lower():match("%.json$") or is_tg_post_file(name)
			or name:match("^post%d*%.json$")) then
			table.insert(items, {
				label = name,
				detail = is_tg_post_file(name) and "Telegram post" or "Markdown/HTML",
				icon = is_tg_post_file(name) and "newspaper" or "markdown",
				path = dir .. "/" .. name,
			})
		end
	end
	table.sort(items, function(a, b)
		local at = is_tg_post_file(a.label) ~= nil
		local bt = is_tg_post_file(b.label) ~= nil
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
			placeholder = "Telegram Post · JSON manifest, Markdown or HTML",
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
					if not is_post_candidate(abs) or not tern.fs.exists(abs) then
						final_cx:toast("error", "Choose an existing JSON, Markdown or HTML file", abs)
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

tern.files.button({
	id = "tg-preview",
	title = "Preview as Telegram Rich Post",
	icon = "newspaper",
	run = function(files, cx)
		local target = files.selection and files.selection[1]
		if not target or target == "" then
			cx:toast("info", "Select a JSON manifest, Markdown or HTML file first")
			return
		end
		if not local_host(cx, files.host) or not is_post_candidate(target) then
			cx:toast("info", "Choose a local JSON manifest, Markdown or HTML file", target)
			return
		end
		open_preview(cx, target, "beside")
	end,
})
