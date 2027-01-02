-- AGY routing is a prefix. Tags in quoted instructions or in the middle of
-- a report are not events. The picker, live board and replay share this fold.
local M = {}

function M.parse(agent, text, members)
	local body = text:gsub("^%s+", "")
	local recipient
	while true do
		local name, rest = body:match("^@([%w_%-]+)[:,]?%s+(.+)$")
		if not name then break end
		recipient = recipient or name
		body = rest
	end
	local tag, rest = body:match("^%*?%*?%[([%w_%-]+)%]%*?%*?%s*(.*)$")
	tag = tag and tag:lower()
	body = rest or body
	local ping = agent=="monitor" and tag=="stall"
	local target = ping and (recipient or body:match("^@([%w_%-]+)")) or nil
	local blocked = agent~="coordinator" and tag~="done" and (tag=="stall" or tag=="blocked"
		or body:sub(1,10):lower():find("^needs[_%-%s]you") or (recipient=="coordinator" and body:find("?",1,true)))
	local issue
	if blocked then
		local subject = not ping and agent or target
		if subject and members[subject] then issue = {agent=subject, ping=ping} end
	end
	local summary = body:gsub("^%s*[Nn]ot stalled%s*—%s*", ""):gsub("^%s*[Nn]ot stalled%s*[-:]%s*", "")
	if ping and target then
		summary = summary:gsub("^@[%w_%-]+%s*", ""):gsub("^#%d+[^;\n]-for you;%s*", "")
		if summary:sub(1,1)=="#" then summary = "Waiting for a response" end
		summary = summary:gsub("since #%d+ %(([%d:]+)%)", "since %1")
		summary = "Checking on @"..target.."\n"..summary
	end
	summary = summary:gsub("`",""):gsub("%*%*",""):gsub("^#%d+%s*","")
	summary = summary:gsub("^[^!\n]- in #%d+!%s*",""):gsub("%s+from #%d+","")
	local heading, detail = summary:match("^([^\n]+)\n?(.*)$")
	heading, detail = heading or tag or "Signal", detail or ""
	if #heading>40 then
		local lead,tail = heading:match("^([^,;:]+)[,;:]%s+(.+)$")
		if not lead or #lead>40 then lead,tail=heading:match("^(.-) (on .+)$") end
		if not lead or #lead>40 then
			lead=heading:sub(1,40):match("^(.*)%s")
			if lead then tail=heading:sub(#lead+2) end
		end
		if lead and #lead>=10 then heading,detail = lead,tail end
	end
	heading = heading:gsub("^%l",string.upper)
	return tag,issue,heading,detail,recipient
end

function M.advance(pending, msg)
	-- A monitor observes somebody else's silence. Only that worker's next
	-- post settles the ping; a coordinator reply settles ordinary questions.
	local prior = pending[msg.agent]
	if prior and (prior.ping or msg.is_done) then pending[msg.agent] = nil end
	if msg.agent=="coordinator" then
		for name,item in pairs(pending) do
			if not item.ping then pending[name]=nil end
		end
	end
	local issue=msg.issue
	if issue then pending[issue.agent]=issue end
end

function M.latest(pending, live_members)
	local latest
	for name,item in pairs(pending) do
		local member=live_members and live_members[name]
		if not live_members or (member and member.state~="killed") then
			if member then member.is_needs=true end
			if not latest or item.seq>latest.seq then latest=item end
		end
	end
	return latest
end

return M
