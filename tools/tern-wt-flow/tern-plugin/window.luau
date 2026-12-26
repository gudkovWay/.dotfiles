--!nonstrict
-- Window half for Worktrunk Flow (`wt-flow`).
-- 1. Palette commands to open Worktrunk Flow for the focused pane or global overview.
-- 2. Outbox delivery bridge so both Desktop and Mobile (`host.luau`) can send
--    finalize / review prompts directly to live `omp` or `agy` panes on PC.

local BLOCK_KIND = "wt-flow.flow"
local outbox = tern.plugin.data .. "/outbox"
tern.fs.mkdir(outbox)

local POLL_ACTIVE_MS = 250
local POLL_IDLE_MS = 1500
local ACTIVE_WINDOW_MS = 30000
local active_until = 0

local function mark_active()
	active_until = tern.now() + ACTIVE_WINDOW_MS
end

local function ack(path: string, id: string, state: string, err: string?)
	tern.fs.write(
		path:gsub("%.json$", ".ack"),
		tern.json.encode({ id = id, state = state, error = err })
	)
end

local function send_via_surface_editor(cx, pane_id: number, message: string): (boolean, string?)
	local ok_tree, tree = pcall(function()
		return cx.session:surface(pane_id, { root = "dock", nodes = 512 })
	end)
	if not ok_tree or not tree or not tree.surface or not tree.main then
		return false, "no-surface"
	end
	local input_id = nil
	local function walk(n, inside_composer)
		if input_id then
			return
		end
		local p = n.p or {}
		if p.hidden then
			return
		end
		local inside = inside_composer or p.role == "omp.editor" or p.composerPart == "composer"
		if inside and n.k == "editor" and p.sendable == true and not p.readonly and not p.disabled then
			input_id = n.id
			return
		end
		for _, child in n.c or {} do
			walk(child, inside)
		end
	end
	walk(tree.main, false)
	if not input_id then
		return false, "composer-not-sendable"
	end
	local ok_ev, err_ev = pcall(function()
		cx.session:event(pane_id, {
			ev = "send",
			sf = tree.surface.id,
			id = input_id,
			text = message,
		})
	end)
	return ok_ev, ok_ev and nil or tostring(err_ev)
end

local function process_outbox_item(cx, path: string, name: string)
	local ok_read, raw = pcall(tern.fs.read, path, 65536)
	if not ok_read then
		return
	end
	local ok_dec, req = pcall(tern.json.decode, raw)
	if not ok_dec or type(req) ~= "table" then
		return
	end
	if type(req.id) ~= "string" or name ~= req.id .. ".json" or type(req.message) ~= "string" then
		return
	end
	local pane_id = tonumber(req.target)
	if not pane_id then
		pcall(tern.fs.remove, path)
		ack(path, req.id, "error", "Не указан target pane агента")
		return
	end

	-- Verify pane still exists
	local pane_info = cx.session:pane(pane_id)
	if not pane_info or (pane_info.exited ~= nil and pane_info.exited ~= tern.json.null) then
		pcall(tern.fs.remove, path)
		ack(path, req.id, "error", "Панель агента закрыта или завершилась")
		return
	end

	-- Claim request atomically so only one window delivers it
	if not pcall(tern.fs.remove, path) then
		return
	end

	-- Try native cx.agents:ask first (supports omp & native acp/agy agents)
	local sent, why = pcall(function()
		cx.agents:ask(pane_id, req.message)
	end)
	if sent then
		ack(path, req.id, "sent", nil)
		return
	end

	local err_s = tostring(why or "")
	if err_s:find("pending prompt", 1, true) then
		tern.fs.write(path, tern.json.encode(req))
		ack(path, req.id, "queued", "Агент сейчас занят, запрос в очереди")
		return
	end

	-- Fallback: submit directly to ready surface composer (e.g. native AGY chat)
	local sf_ok, sf_err = send_via_surface_editor(cx, pane_id, req.message)
	if sf_ok then
		ack(path, req.id, "sent", nil)
		return
	end

	ack(path, req.id, "error", "Не удалось отправить агенту: " .. (sf_err or err_s))
end

local function poll_outbox(cx)
	local saw = false
	local ok_list, names = pcall(tern.fs.list, outbox)
	if ok_list and type(names) == "table" then
		for _, name in names do
			if name:match("^wtflow%-[%w%-_]+%.json$") then
				saw = true
				local ok, err = pcall(process_outbox_item, cx, outbox .. "/" .. name, name)
				if not ok then
					tern.log.warn("wt-flow outbox delivery error", name, err)
				end
			end
		end
	end
	if saw then
		mark_active()
	end
	local delay = (saw or tern.now() < active_until) and POLL_ACTIVE_MS or POLL_IDLE_MS
	tern.timer(delay, poll_outbox)
end

tern.timer(POLL_IDLE_MS, poll_outbox)

local function open_flow(cx, overview_only: boolean)
	local focused = cx.session:focused()
	local pane = focused and cx.session:pane(focused)
	local cwd = (pane and pane.cwd) or ""
	local args = overview_only and { "", "", "overview" } or { cwd, focused and tostring(focused) or "", "branch" }
	local block = cx:new_block(BLOCK_KIND, args, "beside", { focus = true })
	if not block then
		cx:toast("error", "Worktrunk Flow не готов на этом хосте")
		return
	end
	cx.layout:focus(block)
	mark_active()
end

tern.command({
	id = "open",
	title = "Worktrunk Flow: Diff & Ship",
	icon = "git-branch",
	run = function(cx)
		open_flow(cx, false)
	end,
})

tern.command({
	id = "overview",
	title = "Worktrunk Flow: Все активные worktrees",
	icon = "layers",
	run = function(cx)
		open_flow(cx, true)
	end,
})

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "status" then
		return false
	end
	if ev.act == "open" then
		open_flow(cx, false)
		return true
	end
	if ev.act == "open_wt" and type(ev.row) == "string" and ev.row ~= "" then
		local ok_kv, map = pcall(tern.kv.get, "widget_paths")
		local target_path = (ok_kv and type(map) == "table" and map[ev.row]) or ev.row
		local block = cx:new_block(BLOCK_KIND, { target_path, "", "branch" }, "beside", { focus = true })
		if block then
			cx.layout:focus(block)
			mark_active()
		end
		return true
	end
	return false
end)
