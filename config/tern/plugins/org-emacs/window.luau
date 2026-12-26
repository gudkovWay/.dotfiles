-- Route *.org and *.md/*.markdown opens in Tern directly into Doom Emacs (-nw) in a native Tern pane,
-- replacing Tern's built-in viewers while preserving Tern fonts, Glass, and Kitty graphics.

local ROUTED_ORIGINS = {
	link = true,
	files = true,
	palette = true,
	drop = true,
	system = true,
	cli = true,
	carly = true,
}

local function is_routed_doc(path)
	local lower = string.lower(path)
	-- Never hijack Telegram Living Stage drafts/manifests (*.tg.md, *.tg.html, *.tg.json).
	if string.match(lower, "%.tg%.md$") ~= nil
		or string.match(lower, "%.tg%.html$") ~= nil
		or string.match(lower, "%.tg%.json$") ~= nil
	then
		return false
	end
	return string.match(lower, "%.org$") ~= nil
		or string.match(lower, "%.md$") ~= nil
		or string.match(lower, "%.markdown$") ~= nil
end

local function shell_quote(s)
	return "'" .. string.gsub(s, "'", "'\"'\"'") .. "'"
end

local function dirname(path)
	local dir = string.match(path, "^(.*)/[^/]+$")
	if dir == nil or dir == "" then
		return "/"
	end
	return dir
end

local function is_local(cx, host_name)
	local ok, hosts = pcall(function() return cx.hosts:list() end)
	if ok and type(hosts) == "table" and #hosts > 0 then
		for _, host in ipairs(hosts) do
			if host.name == host_name or tostring(host.id) == tostring(host_name) then
				return host.kind == "local"
			end
		end
		return false
	end
	local ok_current, current = pcall(function() return cx.hosts:current() end)
	return ok_current and type(current) == "table" and current.kind == "local"
end

local function open_in_emacs(cx, path, line, how)
	local cmd = "env TERM=xterm-256color /usr/bin/emacs -nw "
	if type(line) == "number" and line > 0 then
		cmd = cmd .. "+" .. tostring(math.floor(line)) .. " "
	end
	cmd = cmd .. shell_quote(path)

	local launch = {
		cwd = dirname(path),
		command = cmd,
	}

	if how == "tab" then
		return cx.layout:new_tab(launch)
	end

	local focused = cx.session:focused()
	if focused then
		local dir = if how == "below" then "down" else "right"
		return cx.layout:split(focused, dir, launch)
	end

	return cx.layout:new_tab(launch)
end

tern.route.open(function(req, cx)
	if not ROUTED_ORIGINS[req.origin] then return nil end
	-- Let Tern's native preview / glimpse blocks handle --preview and glimpse requests.
	if req.how == "preview" or req.how == "glimpse" then return nil end
	if type(req.path) ~= "string" then return nil end
	if not is_routed_doc(req.path) then return nil end
	if not is_local(cx, req.host) then return nil end
	-- Let worktree-links resolve missing main-checkout paths before claiming.
	if not tern.fs.exists(req.path) then return nil end

	open_in_emacs(cx, req.path, req.line, req.how)
	return { handled = true }
end)
