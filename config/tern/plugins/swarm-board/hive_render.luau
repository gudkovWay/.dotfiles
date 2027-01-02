-- Tern mounts these as live SVG. Paint on board events only; CSS on the
-- mounted groups drives flight, wings and wax without a host render loop.
local bees = require("./bees")
local M = {}

local fmt, join = string.format, table.concat
local PI = math.pi
local GOLD, CYAN, CORAL, MINT = "#ffc66a", "#75dfef", "#ff8b75", "#87dfb2"
local palette = { "#b89bff", "#72dfec", "#f79abb", "#ffba80", "#86d7ac", "#8fafff" }
local fill = { "#252336", "#172a32", "#30212e", "#312520", "#192d28", "#1c2537" }
local HEX = "M-50-86.6H50L100 0 50 86.6H-50L-100 0Z"
local HALF = "M0-86.6H50L100 0 50 86.6H0"
-- sbRepair follows these vertices with the worker just outside the seam.
local CRACK = "M42-86L45-70 61-54 55-39 77-25 65-7 78 9 60 23 68 36 51 51 55 65 44 86"
local defs = [[<defs>
<radialGradient id="honey"><stop stop-color="#ffb832" stop-opacity=".52"/><stop offset="1" stop-color="#ffad39" stop-opacity="0"/></radialGradient>
<radialGradient id="alert"><stop stop-color="#ff654f" stop-opacity=".58"/><stop offset="1" stop-color="#ff7f66" stop-opacity="0"/></radialGradient>
<clipPath id="cell"><path d="]] .. HEX .. [["/></clipPath></defs>]]
local function wax()
	local out = {'<g clip-path="url(#cell)">'}
	for i = -5, 5 do
		for j = -4, 4 do
			local color = ({"#544630","#4b422e","#3e392b","#443c2b"})[(i*i+j*3+i*j)%4+1]
			out[#out+1] = fmt('<path transform="translate(%.1f %.1f) scale(.16)" fill="%s" d="%s"/>',
				i*25.5, (j + (i%2)*.5)*29.44, color, HEX)
		end
	end
	return join(out) .. "</g>"
end
local WAX = wax()

local function grid()
	local paths = {}
	for x = -11, 11 do
		for y = -7, 7 do
			paths[#paths+1] = fmt("M%.1f %.1fl-18 31.18h-36l-18-31.18",560+x*54+36,380+(y+x%2*.5)*62.36)
		end
	end
	-- The wallpaper belongs to the viewport, not the camera's fit rectangle.
	return [[<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="760" viewBox="0 0 1120 760" preserveAspectRatio="xMidYMid slice">
<defs><radialGradient id="lattice" r="72%"><stop stop-color="#27303e" stop-opacity=".65"/>
<stop offset=".67" stop-color="#242b38" stop-opacity=".55"/><stop offset="1" stop-color="#1d2330" stop-opacity=".28"/></radialGradient></defs>
<rect width="1120" height="760" fill="var(--sb-field, #0b0d12)"/><path fill="none" stroke="url(#lattice)" stroke-width="1" d="]]..join(paths)..'"/></svg>'
end
M.wallpaper = grid()
local function label(out, text, y, size, color, x, mono)
	local escaped = text:gsub("&","&amp;"):gsub("<","&lt;"):gsub(">","&gt;")
	out[#out+1] = fmt('<text x="%d" y="%d" text-anchor="middle" font-family="%s" font-size="%.2f" font-weight="600" fill="%s">%s</text>',
		x or 0, y, mono and "monospace" or "Geist", size, color or "#f4f5fa", escaped)
end

-- Integer silhouettes keep the same wing, crown and stripe rhythm as the
-- small roster sprites. Each pair of wings pivots independently of the body.
local function sprite(out, b, queen, moving, pollen)
	local color = queen and "#f8c855" or bees.color(b.name)
	if b.art_state == "killed" and not b.delivered then color = "#9197a3" end
	out[#out + 1] = fmt('<g transform="scale(%s)"><g class="%s">', queen and "3.65" or "2.12", moving and "hv-hover" or "hv-rest")
	out[#out + 1] = [[<g transform="translate(1 -3)"><g class="hv-wings">
<path fill="#acd7ee" d="M-2 0l-2-6h3l2 5 4-5 3 2-5 6z"/>
<path fill="#eefaff" d="M-2-1l-1-4h2l1 4zm4 1 3-5 2 1-4 4z"/></g></g>
<path fill="#191522" d="M-9-2h2v-2H6v1h2v4h2v1H8v3H5v2H4V5h-3v2H0V5h-4v2h-1V5h-2V4h-2z"/>]]
	out[#out + 1] = fmt('<path fill="%s" d="M-8-1h1v-1h2v-1h5v7h-6V3h-2zm10-2h2v7H2zm4 1h1v6H6z"/>', color)
	out[#out + 1] = [[<path fill="#6f3619" fill-opacity=".36" d="M-7 2H0v2h-6V3h-1zm9 1h2v1H2zm4 0h1v1H6z"/>
<path fill="#fff7dd" d="M-7-2h2v-1h4v1h-4v1h-2zm9-1h2v1H2z"/>
<path fill="#211827" d="M-5-1h2v3h-2z"/><path fill="#ff9c84" d="M-8 1h2v1h-2z"/>]]
	if queen then
		out[#out + 1] = [[<path fill="#ffcd5b" d="M-8-9h1v2h2v-2h1v2h2v-2h1v4h-7z"/><path fill="#fff4a8" d="M-8-6h7v1h-7z"/><path fill="#ef6742" d="M-5-7h1v1h-1z"/>]]
	else
		out[#out + 1] = fmt('<path stroke="#16121b" fill="none" d="M-5-4l-1-3h-2m5 3 1-3"/><path fill="%s" d="M-9-8h2v1h-2zm6 0h2v1h-2z"/>', color)
	end
	if pollen then
		out[#out + 1] = '<circle cx="7" cy="4" r="2.6" fill="#f59c22"/><circle cx="6" cy="3" r="1.5" fill="#fff39f"/>'
	end
	out[#out + 1] = "</g></g>"
end

local function at(out, x, y, b, moving, queen, scale)
	out[#out+1] = fmt('<g transform="translate(%d %d) scale(%.2f)">',x,y,scale or 1)
	sprite(out,b,queen,moving,false)
	out[#out+1] = "</g>"
end

local function egg(out, x, y, scale)
	out[#out+1] = fmt([[<g transform="translate(%d %d) scale(%.2f)"><g class="hv-egg">
<circle r="65" fill="url(#honey)"/><path d="%s" fill="#ffbc4e" stroke="#ffe5a1" stroke-width="8" transform="scale(.31)"/>
<path d="M-12-26l7 9-4 8 13 8-7 9 9 5-3 13" fill="none" stroke="#8e461b" stroke-width="3"/>
<path d="M-22-3l10-17H7" fill="none" stroke="#fff3bf" stroke-width="3"/></g></g>]],x,y,scale,HEX)
end

local function treatment(out, repair, moving)
	local step = repair.step
	local helper = { name = repair.helper }
	if step == 1 then
		egg(out,-159,0,1)
		label(out,"@"..repair.helper,56,12,GOLD,-159,true)
	elseif step == 2 then
		out[#out+1] = '<g class="hv-join">'
		sprite(out,helper,false,moving,false)
		out[#out+1] = [[</g><g class="hv-handshake"><path d="M-85-11Q-48-55-10-12" fill="none" stroke="#ffd26a" stroke-width="1.6"/>
<g class="hv-share"><circle r="20" fill="url(#honey)"/><circle r="3" fill="#fff1a3"/><path d="M-10-4h4m-2-2v4m13-8h6m-3-3v6" stroke="#ffd161" stroke-width="1.5"/></g></g>]]
	elseif step >= 3 then
		out[#out+1] = '<g class="'..(step==3 and 'hv-solder' or 'hv-restored')..'"><path d="'..CRACK..'" fill="none" stroke="#ffbf48" stroke-width="5" stroke-linejoin="round" pathLength="260" stroke-dasharray="260 260"/><path d="'..CRACK..'" fill="none" stroke="#fff2aa" stroke-width="1.4" pathLength="260" stroke-dasharray="260 260"/></g>'
		out[#out+1] = '<g class="'..(step==3 and 'hv-repair' or 'hv-land')..'"><circle r="34" fill="url(#honey)"/>'
		sprite(out,helper,false,moving,false)
		out[#out+1] = "</g>"
	end
end

local function build(out,c)
	local pair = #c.bees==2
	local path, length = pair and HALF or HEX, pair and 300 or 600
	out[#out+1] = '<g class="hv-build">'
	egg(out,-c.dx/2,-c.dy/2,.56)
	for j,b in ipairs(c.bees) do
		-- Mirror the entire second route, not the clock: bees follow
		-- disjoint edges and the two traces meet at the bottom.
		out[#out+1] = fmt('<g class="%s" transform="scale(%d 1)">',pair and "hv-half" or "hv-full",j==2 and -1 or 1)
		out[#out+1] = fmt('<path d="%s" fill="none" stroke="#ffb342" stroke-width="9" stroke-opacity=".28" stroke-dasharray="%d %d"/><path d="%s" fill="none" stroke="#ffd475" stroke-width="5" stroke-dasharray="%d %d"/>',path,length,length,path,length,length)
		out[#out+1] = '<g class="hv-tip"><circle r="32" fill="url(#honey)"/>'
		sprite(out,b,false,true,false)
		out[#out+1] = "</g></g>"
	end
	label(out,"Building",12,14,GOLD,0,true)
	out[#out+1] = '</g><g class="hv-arrive">'
end

local function cell_svg(c, model)
	local out = {'<svg xmlns="http://www.w3.org/2000/svg" width="440" height="400" viewBox="-220 -200 440 400">',defs,'<g fill="var(--sb-gold, #ffc66a)">'}
	local queen, sealed, repair = c.is_queen, c.kind=="done", c.repair
	local restored = repair and repair.step==4
	local damaged = (repair and not restored) or (c.kind=="warn" and c.sub=="needs you")
	local tone = queen and GOLD or palette[c.hue]
	local edge = (sealed or restored) and MINT or damaged and CORAL or tone
	local color = queen and "#2c2419" or damaged and "#432f31" or fill[c.hue]
	local moving = model.moving
	if queen or damaged or c.selected then
		out[#out+1] = fmt('<circle r="165" fill="url(#%s)" opacity="%.2f"/>', damaged and "alert" or "honey",damaged and .95 or .4)
	end
	if model.mode=="mentions" then
		out[#out+1] = fmt('<circle r="%d" fill="%s" stroke="%s" stroke-width="%d"/>',queen and 82 or 69,color,c.selected and GOLD or edge,c.selected and 4 or 2)
		at(out,0,-14,c.bees[1],moving,queen)
		label(out,c.title,23,math.min(14,212/#c.title))
		label(out,c.sub,43,12,edge)
		return join(out).."</g></svg>"
	end
	out[#out+1] = fmt('<path d="%s" fill="%s" stroke="%s" stroke-width="%s"/>',HEX,color,edge,queen and "2.5" or "1.7")
	if sealed then
		out[#out+1] = WAX
		if c.fresh then out[#out+1] = '<path class="hv-wax" d="'..HEX..'" fill="'..color..'"/>' end
	end
	if sealed or restored or c.selected or (queen and model.phase==6) then
		out[#out+1] = fmt('<path d="%s" fill="none" stroke="%s" transform="scale(.95)" stroke-width="3"/>',HEX,c.selected and GOLD or MINT)
	elseif not queen and not c.building then
		out[#out+1] = fmt('<path d="%s" fill="none" stroke="%s" transform="scale(.95)" stroke-width="3" stroke-dasharray="%d 600"/>',HEX,tone,math.max(78,c.prog*600))
	end
	if queen then
		at(out,0,-21,c.bee,moving,true)
		label(out,model.phase==6 and "Complete" or "Coordinator",32,17)
		label(out,c.sub,55,13,GOLD,0,true)
		if model.phase==6 then
			for i=1,32 do
				local angle,r = i*PI/16,108+((i*29)%76)
				out[#out+1] = fmt('<g transform="translate(%.1f %.1f) scale(%.1f)"><path class="hv-spark%d" d="M-4 0H4M0-4V4" stroke="#ffce77" stroke-width="1.6"/></g>',
					r*math.cos(angle),r*math.sin(angle),.4+i%4*.24,i%2)
			end
		end
	else
		local dx, dy = c.dx, c.dy
		local angle = math.atan2(dy,dx)*180/PI
		-- Keep the hinge on the shared edge while reversing only the glyph.
		local chevron = c.fresh and "M3-5L-2 0 3 5" or "M-3-5L2 0 -3 5"
		out[#out+1] = fmt('<g transform="rotate(%.1f) translate(-95 0)"><circle r="10" fill="#0b0d12"/><path d="%s" fill="none" stroke="%s" stroke-width="2.5"/></g>',angle,chevron,c.fresh and GOLD or edge)
		if damaged then
			out[#out+1] = '<path d="'..CRACK..'" stroke="#100e19" stroke-width="8" stroke-linejoin="round" fill="none"/><path d="'..CRACK..'M65-7l-6 5-5-7M60 23l12 4 8-9M61-54l11 6 10-10" stroke="#ff725a" stroke-width="3" fill="none"/>'
			out[#out+1] = '<circle cx="-8" cy="-68" r="10" fill="#ffc568"/>'
			label(out,"!",-63,15,"#372321",-8)
		end
		if c.building then build(out,c) end
		local inset=damaged or restored
		local letters=utf8.len(c.short) or #c.short
		label(out,c.short,-42,math.min(16,(inset and 181 or 224)/math.max(letters,1)),nil,inset and -11 or 0)
		if sealed then
			out[#out+1] = '<g class="'..(c.fresh and "hv-stamp" or "hv-rest")..'"><circle r="41" fill="url(#honey)"/><path d="'..HEX..'" transform="scale(.21)" fill="#ffc459" stroke="#ffe095" stroke-width="7"/><path d="M-10 0l7 7 14-15" stroke="#783e15" stroke-width="4" fill="none"/></g>'
			if c.fresh then out[#out+1]='<g class="hv-arrive">' end
			label(out,"Sealed",(c.history or c.worker) and 38 or 45,14,MINT)
			if c.history or c.worker then
				for j,b in ipairs(c.bees) do
					label(out,b.label,42+j*12,math.min(10.5,176/#b.label),"#ebd4ab",0,true)
				end
			end
			if c.fresh then
				out[#out+1]='</g><g class="hv-report">'
				label(out,"Reporting",45,14,CYAN)
				out[#out+1]="</g>"
			end
			if c.fresh and c.bees[1] then
				out[#out+1] = fmt('<g transform="rotate(%.2f)"><g class="hv-report"><path d="M-18 0Q-90-45-177 0" fill="none" stroke="#ffcf71" stroke-dasharray="3 6" stroke-width="2"/><g class="hv-home"><g transform="rotate(%.2f)">',angle,-angle)
				sprite(out,c.bees[1],false,true,true)
				out[#out+1] = "</g></g></g></g>"
			end
		else
			local status = repair and ({"Waiting","Sharing","Repairing","Restored"})[repair.step]
				or damaged and "Needs you" or c.kind=="active" and "Working" or c.sub
			local pair = #c.bees==2
			local stacked = pair and (inset or #c.bees[1].label>10 or #c.bees[2].label>10)
			for j,b in ipairs(c.bees) do
				local x = pair and (inset and (j==1 and -40 or 11) or j*72-108) or (inset and -10 or 0)
				at(out,x,-6,b,b.active and moving,false,pair and inset and .82 or 1)
				local color = b.is_needs and CORAL or b.delivered and MINT or b.active and "#e6e8f4" or "#acb5c7"
				local size = math.min((pair or #b.label>13) and 10.5 or 11,(inset and 184 or 223)/#b.label)
				label(out,b.label,stacked and 12+13*j or 31,size,color,stacked and (inset and -12 or 0) or x,true)
				if b.delivered and not b.is_needs then
					out[#out+1] = fmt('<path transform="translate(%d 0)" d="M-5 0l4 4 7-8" stroke="%s" stroke-width="2" fill="none"/>',x+23,MINT)
				end
			end
			if damaged and not repair then status="Needs you" end
			label(out,status,stacked and 60 or 56,14,restored and MINT or (damaged or c.kind=="warn") and CORAL or CYAN,inset and -16 or 0)
			if repair then treatment(out,repair,moving) end
		end
		if c.building then out[#out+1] = "</g>" end
	end
	return join(out).."</g></svg>"
end

-- Doubled axial coordinates: (q, 2r+q). One edge is always 190.5 units.
local dirs = {{-1,-1},{1,-1},{0,2},{-1,1},{1,1},{0,-2}}
local function place(c, parent, occupied, order)
	for _,i in ipairs(order) do
		local d = dirs[i]
		local q, v = parent.q+d[1],parent.v+d[2]
		if math.abs(q)<=6 and math.abs(v)<=10 and not occupied[q*32+v] then
			c.q,c.v,c.dx,c.dy = q,v,d[1]*165,d[2]*95
			occupied[q*32+v] = true
			return true
		end
	end
	return false
end

local order = {1,2,3,4,5,6}
local function layout(model)
	local center = model.center
	center.q,center.v,center.is_queen,center.bees = 0,0,true,{center.bee}
	local slots, by_id, occupied = {center}, {}, {[0]=true}
	local pending = model.cells
	if model.mode=="mentions" then
		pending = {}
		center.title="@coordinator"
		for i,b in ipairs(model.mentions_nodes) do
			pending[i]={id=b.name,title="@"..b.name,sub=b.count..(b.count==1 and " link" or " links"),bees={b},hue=(i-1)%6+1,selected=b.selected}
		end
	end
	for _,c in ipairs(pending) do
		local parent = by_id[c.parent] or center
		local prefer = order
		if parent~=center then
			-- On the next tier, grow back toward the horizontal axis first.
			if parent.q<0 then
				prefer = parent.v < -1 and {4,1,3,6,2,5} or {1,4,6,3,2,5}
			elseif parent.q>0 then
				prefer = parent.v < -1 and {5,2,3,6,1,4} or {2,5,6,3,1,4}
			else
				prefer = {5,4,3,1,2,6}
			end
		end
		if not place(c,parent,occupied,prefer) then
			-- Flat plans beyond the first six fan out on the nearest free edge.
			for _,p in ipairs(slots) do
				if place(c,p,occupied,order) then break end
			end
		end
		if c.q then
			by_id[c.id]=c
			table.insert(slots,c)
		end
	end
	return slots
end

function M.render(model)
	local slots = layout(model)
	local background = {'<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="760" viewBox="0 0 1120 760"><g fill="var(--sb-field, #0b0d12)">'}
	local pos = {}
	for i,c in ipairs(slots) do
		pos[c.is_queen and "coordinator" or c.id] = c
		c.slot_class = (model.mode=="mentions" and "hv-ment-" or "hv-slot-")..(i==1 and "c" or tostring(i-1))
		c.svg = cell_svg(c,model)
	end
	if model.mode=="mentions" then
		for _,e in ipairs(model.mentions_edges) do
			local a,b = pos[e.from_name],pos[e.to_name]
			if a and b then
				local x,y = 560+a.q*165,380+a.v*95
				local dx,dy = (b.q-a.q)*165,(b.v-a.v)*95
				local len = math.sqrt(dx*dx+dy*dy)
				local color = e.kind=="wait" and CORAL or e.kind=="beam" and GOLD or "#7884b5"
				background[#background+1] = fmt('<g transform="translate(%d %d) rotate(%.1f)"><path d="M0 0Q%d-30 %d 0" stroke="%s" stroke-width="%.1f" fill="none"/><path d="M%d-24l9 6-10 4" fill="%s"/></g>',x,y,math.atan2(dy,dx)*180/PI,len/2,len,color,math.min(4,1+e.weight*.6),len-(b.is_queen and 96 or 84),color)
			end
		end
	end
	return {slots=slots, grid=join(background).."</g></svg>"}
end

return M
