-- Activated on demand; no polling and no prompt queue or keyboard fallback.
local runtime = tern.getenv('XDG_RUNTIME_DIR')
if not runtime then return end
local dir = runtime .. '/omp-agy-peer'
if not tern.fs.exists(dir) then return end

local function started(pid)
    if type(pid) ~= 'number' then return nil end
    local ok, stat = pcall(tern.fs.read, '/proc/' .. tostring(pid) .. '/stat', 4096)
    if not ok or type(stat) ~= 'string' then return nil end
    local tail = stat:match('^.*%) (.*)$')
    return tail and string.split(tail, ' ')[20] or nil
end

local function boundAnchor(cx, r)
    return type(r.expires) == 'number' and os.time() < r.expires
        and started(r.sender) == r.senderStart
        and started(r.anchorPid) == r.anchorStart
        and cx.session:tab_of(r.anchor) == r.tab
end

local function bound(cx, r)
    return boundAnchor(cx, r) and started(r.pid) == r.started
        and r.anchor ~= r.block and cx.session:tab_of(r.block) == r.tab
end

local THINKING_ALLOW = {
    off = true, minimal = true, low = true, medium = true, high = true, xhigh = true, max = true,
}

local function safeAbsPath(p)
    return type(p) == 'string' and #p > 0 and #p <= 4096 and p:sub(1, 1) == '/'
        and not p:find('[%c%z]') and tern.fs.exists(p)
end

local function isLowerUuid(s)
    return type(s) == 'string' and #s == 36 and s == s:lower()
        and s:match('^%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x$') ~= nil
end

-- Build launch commands ONLY from a strict internal allowlist; never execute
-- arbitrary command strings from RPC payloads.
local function ensureSplitCommand(r)
    if not safeAbsPath(r.cwd) then return nil, 'invalid-cwd' end
    local home = tern.getenv('HOME')
    local offline = tern.getenv('OMP_TEST_PEER') == 'offline'
        and type(home) == 'string' and home:match('^/case/native%-[%w%._%-]+$') ~= nil
    if r.targetKind == 'omp' then
        if not isLowerUuid(r.sessionId) then
            return nil, 'invalid-session-id'
        end
        if type(r.model) ~= 'string' or not r.model:match('^[%w%.%-_]+/[%w%.%-_]+$')
            or not r.model:find('gpt%-6%.3%-astra') then
            return nil, 'invalid-model'
        end
        if type(r.thinking) ~= 'string' or not THINKING_ALLOW[r.thinking] then
            return nil, 'invalid-thinking'
        end
        if r.allowHome ~= nil and type(r.allowHome) ~= 'boolean' then
            return nil, 'invalid-allow-home'
        end
        local parts = { 'exec', '/usr/bin/env', 'TERN_PEER_SESSION=1' }
        if offline then
            table.insert(parts, 'OMP_TEST_PEER=offline')
            table.insert(parts, 'HOME=' .. home)
            table.insert(parts, 'PATH=/opt/agent/tests/fixtures/tern-agy:/usr/bin:/bin')
        end
        table.insert(parts, 'omp')
        table.insert(parts, '--session-id=' .. r.sessionId)
        table.insert(parts, '--model=' .. r.model)
        table.insert(parts, '--thinking=' .. r.thinking)
        if r.allowHome == true then table.insert(parts, '--allow-home') end
        return table.concat(parts, ' '), nil
    elseif r.targetKind == 'agy' then
        if tern.getenv('TERN_PROXY_US') == '0' then return nil, 'proxy-disabled' end
        local ternExe = tern.getenv('TERN_EXE')
        if type(ternExe) ~= 'string' or not ternExe:match('^/[%w%._/%-]+$') or not tern.fs.exists(ternExe) then
            ternExe = 'tern'
        end
        if offline then
            return table.concat({
                '/usr/bin/env', 'TERN_PEER_SESSION=1', 'OMP_TEST_PEER=offline', 'HOME=' .. home, 'PATH=/usr/bin:/bin',
                ternExe, 'acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high',
            }, ' '), nil
        end
        local guard = type(home) == 'string' and (home .. '/.config/worktrunk/projects/guarded-run') or nil
        local proxy = 'http://127.0.0.1:10090'
        local parts = {}
        if guard and guard:match('^/[%w%._/%-]+$') and tern.fs.exists(guard) then
            for _, tok in { guard, '--need', '3200M', '--wait', '60', '--runtime', '0', '--' } do
                table.insert(parts, tok)
            end
        end
        for _, tok in {
            '/usr/bin/env',
            'TERN_PEER_SESSION=1',
            'HTTPS_PROXY=' .. proxy,
            'HTTP_PROXY=' .. proxy,
            'https_proxy=' .. proxy,
            'http_proxy=' .. proxy,
            'ALL_PROXY=socks5h://127.0.0.1:10089',
            "'NO_PROXY=localhost,127.0.0.1,::1,*.local'",
            "'no_proxy=localhost,127.0.0.1,::1,*.local'",
            'AGY_CLI_DISABLE_AUTO_UPDATE=1',
            ternExe, 'acp', 'agy', '--model', 'gemini-4-neon', '--effort', 'high',
        } do
            table.insert(parts, tok)
        end
        return table.concat(parts, ' '), nil
    end
    return nil, 'invalid-target'
end

local function editor(cx, r)
    local tree = cx.session:surface(r.block, {root = 'dock', nodes = 512})
    if not tree or tree.surface.role ~= 'omp.session' or not tree.main then return nil, 'no-chat' end
    if r.kind ~= nil and (tree.surface.id == 'acp') ~= (r.kind ~= 'omp') then return nil, 'wrong-harness' end
    local input, blocked
    local function walk(n, composer)
        local p = n.p or {}
        if p.hidden then return end
        if n.more or p.ask or n.id == 'dock.composer.dialog' or n.id == 'dock.queue'
            or p.role == 'omp.composer.to' or p.role == 'omp.composer.focus' then blocked = 'pending-input' end
        if (p.role == 'omp.composer.chips' or p.composerPart == 'attachments') and n.c and #n.c > 0 then blocked = 'attachments' end
        local inside = composer or p.role == 'omp.editor' or p.composerPart == 'composer'
        if inside and n.k == 'editor' and p.sendable == true and not p.readonly and not p.disabled then
            if input then blocked = 'ambiguous-editor' end
            if p.text ~= '' then blocked = 'draft' end
            input = n.id
        end
        for _, child in n.c or {} do walk(child, inside) end
    end
    walk(tree.main, false)
    if blocked then return nil, blocked end
    local layer = cx.session:surface(r.block, {root = 'layer', depth = 1, nodes = 2})
    if layer and layer.main and (layer.main.more or layer.main.c and #layer.main.c > 0) then return nil, 'overlay' end
    if not input then return nil, 'not-sendable' end
    return {ev = 'send', sf = tree.surface.id, id = input, text = r.prompt}
end

-- Only settled transcript messages. Never serialize the raw node tree, tool arguments,
-- tool output, last_message, drafts, or an active thought stream into a receipt.
local function history(cx, r)
    local rows = {}
    local messages = cx.agents:transcript(r.block, {last = math.min(20, r.limit)})
    local budget = 48000
    for i = #messages, 1, -1 do
        local m = messages[i]
        if m.role ~= 'assistant' and m.role ~= 'user' then continue end
        local tools = {}
        for _, tool in m.tools or {} do
            if #tools == 16 then break end
            local name, status = tool.name, tool.status
            if type(name) == 'string' and #name <= 80 and name:match('^[%w_%.%-]+$') then
                table.insert(tools, {name = name, status = type(status) == 'string' and #status <= 32 and status or nil})
            end
        end
        local text = m.text or ''
        local redacted = #text > 16384 or #text > budget
        if redacted then text = '[oversize]' end
        budget -= #text
        table.insert(rows, 1, {role = m.role, text = text, tools = tools, truncated = redacted,
            tools_truncated = #(m.tools or {}) > #tools})
    end
    return {messages = rows}
end

local function process(cx, r, reply)
    if r.action == 'ensure_split' then
        if not boundAnchor(cx, r) then return {error = 'unbound'} end
        local cmd, err = ensureSplitCommand(r)
        if not cmd then return {error = err} end
        local created = cx.layout:split(r.anchor, 'right', { cwd = r.cwd, command = cmd }, { focus = false })
        if not created then return {error = 'split-failed'} end
        return { phase = 'created', block = created }
    end
    if r.action == 'list' then
        if not boundAnchor(cx, r) then return {error = 'unbound'} end
        local agents = {}
        for _, a in cx.agents:list() do
            if a.pane ~= r.anchor and cx.session:tab_of(a.pane) == r.tab then
                agents[tostring(a.pane)] = {
                    state = a.state,
                    model = a.model,
                    sendable = editor(cx, { block = a.pane, prompt = '' }) ~= nil,
                }
            end
        end
        return {agents = agents}
    end
    if not bound(cx, r) then return {error = 'unbound'} end
    local agents = {}
    for _, a in cx.agents:list() do
        if a.pane ~= r.anchor and cx.session:tab_of(a.pane) == r.tab then
            agents[tostring(a.pane)] = {
                state = a.state,
                model = a.model,
                sendable = editor(cx, { block = a.pane, prompt = '' }) ~= nil,
            }
        end
    end
    local agent = agents[tostring(r.block)]
    local pane = cx.session:pane(r.block)
    if not agent or not pane or pane.exited ~= nil and pane.exited ~= tern.json.null then return {error = 'unavailable'} end
    if r.action == 'wait' and agent.state == 'working' then
        cx.agents:wait(r.block, {timeout = 115000}):next(function(_, err, nextCx)
            if err or not nextCx then reply({error = 'wait-interrupted'}); return end
            r.action = 'settled'
            local ok, response = pcall(process, nextCx, r, reply)
            reply(ok and response or {error = 'wait-unconfirmed'})
        end)
        return nil
    end
    if pane.busy ~= false or agent.state ~= 'idle' then return {error = 'not-idle'} end
    if r.action == 'wait' or r.action == 'settled' then return {phase = 'idle'} end
    if r.action == 'read' then return history(cx, r) end
    if r.action ~= 'submit' then return {error = 'unknown-action'} end
    local event, reason = editor(cx, r)
    if not event then return {error = reason} end
    if not bound(cx, r) then return {error = 'expired-or-replaced'} end
    cx.session:event(r.block, event)
    return {phase = 'submitted'}
end

local function deliver(cx, name)
    local path = dir .. '/' .. name
    local r = tern.json.decode(tern.fs.read(path, 65536))
    if not cx.session:tab_of(r.anchor) then return end
    if r.action ~= 'ensure_split' and r.action ~= 'list' and not cx.session:tab_of(r.block) then return end
    -- A second request can reload this VM. Only a read-only wait may be
    -- reattached by the new VM; claim every side effect before acting.
    local waiting = r.action == 'wait'
    if not waiting then tern.fs.remove(path) end
    local function reply(value)
        if waiting and not pcall(tern.fs.remove, path) then return end
        tern.fs.write(path .. '.ack', tern.json.encode(value) .. '\n')
    end
    local ok, result = pcall(process, cx, r, reply)
    if not ok then reply({error = 'unconfirmed'}) elseif result then reply(result) end
end

tern.timer(1, function(cx)
    for _, name in tern.fs.list(dir) do
        if name:match('^%x+%.request$') then pcall(deliver, cx, name) end
    end
end)
