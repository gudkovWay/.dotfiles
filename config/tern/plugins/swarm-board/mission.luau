-- Presentation only. The host owns discovery, event ordering and replay.
local M = {}
local ui, fmt = tern.ui, string.format
local function row(class, children, key)
	return ui.el("div", { class=class, key=key }, children)
end
local function text(class, value)
	return ui.el("span", { class=class, text=value })
end
local function button(cls, value, act, hint)
	return ui.el("button", { class="sb-btn "..cls, text=value, title=hint, actions={click=act} })
end
local function selected(flag)
	return flag and " active" or ""
end
local function logo(cx)
	local svg = [[<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 34 36" width="34" height="36"><g fill="var(--sb-gold, #ffc66a)"><path d="M0 18l4-7h8l4 7-4 7H4zM14 9l4-7h8l4 7-4 7h-8zM14 27l4-7h8l4 7-4 7h-8z"/></g></svg>]]
	return ui.node("image", {blob=cx:blob(svg,"image/svg+xml"),w=34,h=36,alt="Swarm",actions={click="picker:toggle"}})
end

local function nav(b, cx, sw, m, boards)
	local items = { text("sb-kicker", "BOARDS") }
	for i,board in ipairs(boards) do
		local current = board.id==sw.id
		table.insert(items, ui.el("button", {class="sb-board-row board-"..i..selected(current), key="board_"..board.id,
			title=board.title.." · "..board.id, actions={click="swarm:select:"..board.id}}, {
			text("sb-title",board.title), row("sb-board-info",{
				text("sb-mono", "#"..board.board_id),text(board.tone,"•  "..board.status),
			}),
		}))
	end
	table.insert(items,ui.el("button",{class="sb-btn sb-all",actions={click="picker:all"},title="Browse and search all boards (b)"},{
		text("sb-branch-name","All boards"), text("sb-mono",tostring(boards.count)),text("sb-arrow","›"),
	}))
	table.insert(items,text("sb-kicker sb-rule", "TASK BRANCHES"))
	if m then
		for _,branch in ipairs(m.branches) do
			table.insert(items,ui.el("button",{class="sb-branch"..selected(b.branch_filter==branch.id),
				key="branch_"..branch.id,title=branch.title,actions={click="branch:"..branch.id}}, {
				text("sb-glyph tone"..branch.hue,"⬡"),text("sb-branch-name",branch.title),
				text("sb-mono",branch.done.."/"..branch.total),
			}))
		end
	end
	local bottom = {}
	if b.help then
		table.insert(bottom,text("sb-help-copy","B   Boards    [ ]   Switch\nH   Hive / Mentions\n1 2 3   Inspector tabs\n/   Search     0   Clear\nP   Play       S   Speed\n← →  Step      L   Live\nR   Refresh    Q   Close"))
	end
	table.insert(bottom,button("quiet sb-help"..selected(b.help),"Keyboard shortcuts", "help"))
	table.insert(bottom,button("quiet sb-compact","Collapse sidebar  ‹", "compact"))
	if b.navigation then table.insert(bottom,button("quiet sb-dismiss","Close navigation", "navigation")) end
	return row("sb-nav",{row("sb-brand",{logo(cx),text("sb-wordmark","/swarm")}),row("sb-nav-scroll",items),row("sb-nav-end",bottom)},"navigation")
end

local function topbar(b,sw,m,seq)
	local status = not m and "Loading…" or b.refreshing and "Syncing…" or not b.is_live and ("Replay #"..seq)
		or m.attention and "Needs you" or m.phase==6 and "Done" or "Live"
	local left = {button("quiet sb-boards-btn","Boards", "picker:all", "All boards (b)"),text("sb-slash","/"),text("sb-title",sw.title),
		ui.el("span",{class="sb-number",text="#"..sw.board_id,title=sw.id})}
	table.insert(left,1,button("quiet sb-nav-toggle","☰", "navigation", "Boards and task branches"))
	if b.compact then table.insert(left,1,button("quiet sb-expand","›  Sidebar", "compact", "Show sidebar")) end
	local right = {}
	if sw.cwd and sw.cwd~="" then
		local path=sw.cwd:gsub("^/home/[^/]+/","~/")
		if #path>32 then path="…/"..(path:match("([^/]+/[^/]+)$") or path) end
		table.insert(right,ui.el("span",{class="sb-path",text=path,title=sw.cwd}))
	end
	if sw.git_branch and sw.git_branch~="" then table.insert(right,text("sb-path","⑂  "..sw.git_branch)) end
	table.insert(right,text("sb-pill "..(not b.is_live and "gold" or m and m.attention and "coral" or "mint"),"●  "..status))
	table.insert(right,button("quiet sb-refresh","↻", "refresh", "Refresh (r)"))
	table.insert(right,button("quiet sb-close","×", "close", "Close (q)"))
	return row("sb-topbar",{row("sb-crumbs",left),row("sb-tools",right)})
end

local function capsules(done,total)
	local bars = {}
	for i=1,math.min(32,total) do
		table.insert(bars,text("sb-bar"..selected(i*total<=done*math.min(32,total)),""))
	end
	return row("sb-bars",bars)
end
local function header(b,sw,m)
	local title = sw.plan.goal_title~="" and sw.plan.goal_title or sw.title
	local metrics = {capsules(m.done,m.total),text("sb-done",m.done.."/"..m.total.." done"),
		text("cyan",m.active.." active"),text("sb-agents",m.agents..(m.agents==1 and " agent" or " agents"))}
	if m.attention then
		local count = 0
		for _ in pairs(m.blocked) do count+=1 end
		table.insert(metrics,button("coral sb-badge",math.max(count,1).." needs coordinator","focus:issue"))
	elseif m.phase==6 then table.insert(metrics,text("mint sb-badge","Mission complete")) end
	return row("sb-header",{
		row("sb-headline",{ui.el("div",{class="sb-goal-title",text=title,title=title.." · "..sw.plan.goal_line}),
			row("sb-seg",{ui.el("button",{class="sb-btn sb-hive-btn"..selected(m.mode=="hive"),actions={click="gmode:hive"}},{
				text("sb-glyph","⬡"),text("sb-mode-name","Hive"),
			}),
				button("sb-mentions-btn"..selected(m.mode=="mentions"),"Mentions","gmode:mentions")})}),
		row("sb-metrics",metrics),
	})
end

local function stage_card(m,telemetry,bee)
	local tone, title, detail
	local issue,r = m.attention,m.rescue
	if issue then
		tone,title = "coral","@"..issue.agent.." needs you"
		detail = issue.detail~="" and issue.detail or issue.heading
	elseif r then
		local helper, target = "@"..r.helper,"@"..r.target
		tone = ({"gold","cyan","gold","mint"})[r.step]
		title = ({"Hatching a specialist","Sharing knowledge","Repairing the cell","Cell restored"})[r.step]
		if r.step==1 then
			detail = helper.." joins "..(r.branch or target)
		elseif r.step==2 then
			detail = target.." → "..helper
		elseif r.step==3 then
			local patch = r.message.detail:match("^[Pp]atching%s+([^\n]+)")
			detail = helper.." is patching "..(patch or target.."'s task")
		else
			local handoff = r.message.detail:match("^[^\n]+")
			detail = handoff and handoff:find(target,1,true) and handoff or target.." can verify the repair"
		end
	elseif m.phase==6 then
		tone,title = "mint","✓  Mission complete"
		detail = fmt("%d tasks sealed across %d branches",m.done,#m.branches)
	elseif m.verified then
		tone,title = "mint","✓  "..m.verified.heading
		detail = m.verified.task_title or "@"..m.verified.agent
	else
		for _,cell in ipairs(m.cells) do
			if cell.sub:find("stopped",1,true) then
				return row("sb-notice coral",{text("sb-notice-title",cell.title.." · "..cell.sub)},"stage")
			end
		end
		return telemetry
	end
	local copy = row("sb-notice-copy",{text("sb-notice-title",title),text("sb-detail",detail)})
	local children = {bee and row("sb-notice-line",{bee,copy}) or copy}
	if issue then
		table.insert(children,row("sb-issue-actions",{
			button("sb-focus","Focus cell","focus:issue"),button("quiet sb-details","View details  →","details:issue"),
		}))
	elseif r then
		table.insert(children,capsules(r.step,4))
	end
	return row("sb-notice "..tone,children,"stage")
end

local function inspector(b,m,nodes,telemetry,bee)
	local tabs = {}
	for _,pair in ipairs({{"Signals",m.posts},{"Reel",m.media_count},{"Roster",m.agents}}) do
		local key = pair[1]:lower()
		table.insert(tabs,button("sb-tab "..key..selected(b.tab==key),pair[1].."  "..pair[2],"tab:"..key))
	end
	local body={row("sb-tabs",tabs)}
	if b.tab=="signals" then
		table.insert(body,nodes[1])
		local stage = stage_card(m,telemetry,bee)
		if stage then table.insert(body,stage) end
		table.insert(body,text("sb-kicker","ACTIVITY"))
		table.insert(body,nodes[2])
	else
		for _,node in ipairs(nodes) do table.insert(body,node) end
	end
	return row("sb-sidebar",body,"inspector")
end

local zooms = {30,40,50,65,80,100,125,145,164,180,202,225,250}
function M.zoom(b,delta)
	local index = table.find(zooms,b.zoom or b.auto_zoom or 100) or 6
	b.zoom = zooms[math.clamp(index+delta,1,#zooms)]
end
local function camera(b,slots,m)
	local focus, minq, maxq, minv, maxv = nil,0,0,0,0
	for _,s in ipairs(slots) do
		minq,maxq=math.min(minq,s.q),math.max(maxq,s.q)
		minv,maxv=math.min(minv,s.v),math.max(maxv,s.v)
		if b.zoom and s.focus or (b.playing and (s.repair or s.sub=="needs you")) then focus=s end
	end
	local q,v = (minq+maxq)/2, (minv+maxv)/2
	local fit = math.min(1080/((maxq-minq)*165+210),720/((maxv-minv)*95+200))
	local scale = zooms[1]
	for _,z in ipairs(zooms) do if z<=math.min(1,fit)*100 then scale=z end end
	if not b.fit and focus then
		q,v,scale = focus.q,focus.v,202
	elseif b.playing and not b.fit and #slots<=4 then
		q,v,scale = 0,0,#slots==1 and 164 or #slots==2 and 145 or 125
	end
	b.auto_zoom=scale
	local function offset(n)
		if n==0 then return "0" end
		return (tostring(-n):gsub("%.5","h"))
	end
	return b.zoom or scale, "x"..offset(q).." y"..offset(v)
end
local function cell(s,mentions)
	local act = "thread:"..s.id
	if s.is_queen then act="filter:clear"
	elseif s.worker then act="bee:"..s.worker
	elseif s.history then act="branch:"..s.history
	elseif mentions or s.id:sub(1,8)=="_worker:" then act="bee:"..s.bees[1].name end
	local bees = {}
	for _,bee in ipairs(s.bees) do
		table.insert(bees,ui.el("div",{class="sb-bee-hit",title="@"..bee.name,actions={click="bee:"..bee.name}}))
	end
	local class = "sb-slot "..s.slot_class.." x"..s.q.." y"..s.v..(s.repair and " rescue" or "")
	if s.kind then class ..= " "..s.kind end
	return row(class,{
		ui.node("image",{blob=s.blob,w=440,h=400,alt=s.title.." · "..s.sub,actions={click=act}}),
		ui.el("div",{class="sb-cell-hit",title=s.title.." · "..s.sub,actions={click=act}}),
		ui.el("div",{class="sb-hex-head",title=s.title.." · "..s.sub,actions={click=act}}),
		row("sb-hex-bees",bees),
	},"cell_"..s.id)
end
local function canvas(b,rendered)
	local m, slots = rendered.mission, rendered.slots
	local scale,pan=camera(b,slots,m)
	local layers={}
	local grid = ui.node("image",{blob=rendered.grid,w=1120,h=760,alt="Swarm topology",actions={click="filter:clear"}})
	local mentions = m.mode=="mentions"
	if mentions then table.insert(layers,row("sb-links",{grid})) end
	for _,slot in ipairs(slots) do table.insert(layers,cell(slot,mentions)) end
	local motion = not b.is_live and not b.playing and " paused" or b.replay_speed==2 and " fast" or b.replay_speed==.5 and " slow" or ""
	local frame = row("sb-hive-frame "..m.mode..motion,{
		mentions and row("sb-size",{grid}) or grid,
		row("sb-camera z"..scale,{row("sb-pan "..pan,layers,"pan")},"camera"),
	},"field_"..m.swarm..m.mode)
	local phase = mentions and fmt("MENTIONS    /    %d LINKS",#m.mentions_edges) or "HIVE    /    "..m.stage
	if not mentions and not b.is_live and not b.playing then
		phase ..= fmt("    ·    %d/%d %s",m.started,m.planned,m.planned==1 and "cell" or "cells")
	end
	return row("sb-hive-wrap",{
		row("sb-wallpaper",{ui.node("image",{blob=rendered.wallpaper,w=1120,h=760,alt="",actions={click="filter:clear"}})},"wallpaper"),
		frame, text("sb-phase",phase),
		row("sb-zoom",{button("quiet minus","−","zoom:out","Zoom out"),button("quiet percent",scale.."%","zoom:auto","Follow activity"),
			button("quiet plus","+","zoom:in","Zoom in"),button("quiet fit","⛶","zoom:fit","Fit all cells")}),
	},"canvas")
end
local function legend(b)
	local entries = {}
	for _,pair in ipairs({{"gold","Building"},{"cyan","Working"},{"coral","Needs you"},{"mint","Sealed"}}) do
		table.insert(entries,row("sb-key",{text(pair[1],"●"),text("sb-key-label",pair[2])}))
	end
	local filter = b.agent_filter and ("@"..b.agent_filter) or b.thread_filter or b.branch_filter
	table.insert(entries,filter and button("sb-hint active",filter.."   ×","filter:clear") or text("sb-hint","Select a cell to filter signals"))
	return row("sb-legend",entries)
end
local function transport(b,sw,m,seq)
	local dots={}
	for i,msg in ipairs(sw.messages) do
		local color = msg.seq==seq and " current" or msg.seq<seq and " elapsed" or ""
		if msg.is_stall then color ..= " issue" end
		local after = sw.messages[i+1]
		if after and msg.timestamp and after.timestamp then
			local span = math.clamp(after.timestamp-msg.timestamp,1,3)
			color ..= " span"..span
		end
		table.insert(dots,ui.el("button",{class="sb-event at-"..i..color,key="evt_"..msg.seq,
			title="#"..msg.seq.."  @"..msg.agent,actions={click="seek:"..msg.seq}}, {
			text("sb-track",""),text("sb-dot",""),
		}))
	end
	local first,last=sw.messages[1],sw.messages[#sw.messages]
	local duration = first and first.timestamp and last.timestamp and last.timestamp-first.timestamp
	local length = duration and duration>=0 and fmt("%02d:%02d",math.floor(duration/60),duration%60) or "#"..sw.head
	return row("sb-replay-bar",{
		row("sb-tr-group",{button("sb-first","|‹","replay:first","First event"),
			button("sb-play",b.playing and "Ⅱ" or "▶","replay:play","Play or pause (p)"),
			button("quiet sb-speed",b.replay_speed.."×","replay:speed","Speed (s)")}),
		text("sb-clock",m.clock or "#"..seq),row("sb-scrub"..(b.playing and " rolling" or "")..
			(b.replay_speed==2 and " fast" or b.replay_speed==.5 and " slow" or ""),dots),text("sb-duration",length),
		button("sb-live"..selected(b.is_live),"●  Live","replay:live","Latest event (l)"),
	})
end

function M.view(b,cx,sw,seq,rendered,boards,picker,nodes,telemetry,stage_bee)
	local m = rendered and rendered.mission
	local stack = {topbar(b,sw,m,seq)}
	if picker then table.insert(stack,picker) end
	if m then
		local stage = row("sb-stage",{header(b,sw,m),canvas(b,rendered),legend(b),transport(b,sw,m,seq)},"stage")
		table.insert(stack,row("sb-grid",{stage,inspector(b,m,nodes,telemetry,stage_bee)},"grid"))
	else
		table.insert(stack,row("sb-empty sb-empty-fill",nodes))
	end
	local cls = "sb-root"..(b.compact and " compact" or "")..(b.navigation and " drawer" or "")
	return {main=ui.col({row(cls,{nav(b,cx,sw,m,boards),row("sb-island",stack,"workspace")},"mission")})}
end
return M
