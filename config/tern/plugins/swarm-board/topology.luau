-- The AGY plan describes the current wave, not the lifetime of the board.
local M = {}

local function human(slug)
	local title = slug:gsub("[-_]", " "):gsub("%w+", {cli="CLI",ui="UI",g2="G2",apk="APK",api="API",rust="Rust"})
	return (title:gsub("^%l", string.upper))
end

function M.short(title)
	local name = title:gsub("%s+to%s+[^%s]+/.*$", ""):gsub("([Ww]ave %d+) fixes$", "%1")
	if not name:find(" ") then name=human(name) end
	if #name>17 then name=name:match("^(.-) & ") or name:match("^(.-) / ") or name end
	if #name>17 then name=name:match("^(.-) [Vv]erification$") or name end
	return name
end

-- Keep the original thread/branch as the filter and progress unit. Only the
-- view splits a wide assignment. A monitor never occupies a worker's seat.
function M.parts(th, joint)
	local names=th.tasks
	if #names<=1 or (#names==2 and not table.find(names,"monitor") and not joint[names[1]] and not joint[names[2]]) then
		return nil
	end
	local parts={}
	local lead=names[1]=="monitor" and names[2] or names[1]
	local function append(name)
		local root = name==lead
		table.insert(parts,{
			id=root and th.id or th.id..":"..name, worker=name, tasks={name}, total=1,
			title=root and th.title or name=="monitor" and "Stall watch" or human(name),
			parent=if root then th.parent else th.id, branch=th.branch,
		})
	end
	append(lead)
	for _,name in ipairs(names) do if name~=lead then append(name) end end
	return parts
end

-- Prefer explicit numbered phases in the opening brief. Otherwise a new
-- batch of coordinator assignments after a worker response starts a wave.
function M.waves(messages, members, assigned)
	local waves,by_name = {},{}
	local batch,new_batch = 0,true
	for _,msg in ipairs(messages) do
		local name=msg.recipient
		if msg.agent~="coordinator" or msg.is_done then
			new_batch=true
		elseif name and members[name] and not assigned[name] and not by_name[name] then
			if new_batch then batch+=1; new_batch=false end
			local intro=msg.clean_text:sub(1,180):lower()
			local phase=intro:match("phase%s+(%d+)")
			local label=phase and "Phase "..phase or "Wave "..batch
			local wave=waves[label]
			if not wave then
				wave={id=label:lower():gsub(" ","-"),title=label}
				waves[label]=wave
			end
			if intro:find("council",1,true) then wave.role="Council"
			elseif intro:find("verifier",1,true) then wave.role="Verification"
			elseif intro:find("discovery",1,true) then wave.role="Discovery" end
			by_name[name]=wave
		end
	end
	return by_name
end

function M.history(sw, workers, assigned, done, arrived, live, branches, add_cell)
	local other={}
	for _,m in ipairs(workers) do
		if not assigned[m.name] then table.insert(other,m) end
	end
	table.sort(other,function(a,b)
		local x,y=arrived[a.name] or math.huge,arrived[b.name] or math.huge
		if x==y then return a.name<b.name end
		return x<y
	end)
	local groups,by_wave={},{}
	local fallback={id="history",title="Earlier work"}
	local total,finished=0,0
	for _,m in ipairs(other) do
		local name=m.name
		if done[name] and sw.plan.task_total>0 then
			local wave=sw.waves[name] or fallback
			local group=by_wave[wave.id]
			if not group then
				group={wave=wave,names={}}
				by_wave[wave.id]=group
				table.insert(groups,group)
			end
			table.insert(group.names,name)
		else
			local retired=live and m.state=="killed" and not done[name]
			local count=done[name] and 1 or 0
			add_cell("_worker:"..name,human(name),{name},count,1,arrived[name],retired and "retired" or nil)
			if not retired then total+=1; finished+=count end
		end
	end
	for _,group in ipairs(groups) do
		local wave,names=group.wave,group.names
		local branch={id=wave.id,title=wave.title,done=#names,total=#names,hue=#branches%6+1}
		table.insert(branches,branch)
		local root=wave.id..":"..names[1]
		local step=#other>6 and 2 or 1
		for i=1,#names,step do
			local pair={names[i]}
			if step==2 and names[i+1] then table.insert(pair,names[i+1]) end
			local title=human(pair[1])
			if #pair==2 then
				title=wave.role or wave.title
				if #names>2 then title..=" · "..math.ceil(i/2) end
			end
			local cell={parent=i>1 and root or nil,history=branch,worker=#pair==1 and pair[1] or nil}
			add_cell(wave.id..":"..pair[1],title,pair,#pair,#pair,arrived[pair[1]],nil,cell)
		end
	end
	return total,finished
end

-- Never present AGY's per-agent scratch checkout as the mission directory.
-- With no explicit cwd, prefer a shared workspace or a repeated project path
-- in independent coordinator assignments, not an arbitrary file in a report.
function M.cwd(raw, messages)
	local common
	for _,m in pairs(raw) do
		local path=type(m)=="table" and m.workspace
		if type(path)=="string" and path:sub(1,1)=="/" and not path:find("/antigravity-cli/worktrees/",1,true) then
			common=common or path
			while common and (path.."/"):sub(1,#common+1)~=common.."/" do common=common:match("^(.+)/[^/]+$") end
			if not common then break end
		end
	end
	if common and common:match("/[^/]+/[^/]+/[^/]+") then return common end
	local counts,best,score={},nil,1
	for _,msg in ipairs(messages) do
		if msg.agent=="coordinator" and not msg.is_done then
			local path=msg.clean_text:match("(/home/[%w._%-]+/dev/[%w_./%-]+)") or msg.clean_text:match("(~/dev/[%w_./%-]+)")
			if path then
				path=path:gsub("[./]+$","")
				counts[path]=(counts[path] or 0)+1
				if counts[path]>score then best,score=path,counts[path] end
			end
		end
	end
	return best or ""
end

return M
