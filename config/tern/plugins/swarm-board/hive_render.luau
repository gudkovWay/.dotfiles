-- Tern mounts these as live SVG. Paint on board events only; CSS on the
-- mounted groups drives flight, wings and wax without a host render loop.
local bees = require("./bees")
local M = {}

local ceil = math.ceil
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin
local min = math.min
local max = math.max
local abs = math.abs
local fmt = string.format
local tconcat = table.concat
local PI = math.pi

-- Coordinate space (5:4 aspect ratio) and natural display dimensions.
local W = 480
local H = 384
local DISPLAY_W = 560
local DISPLAY_H = 448
local K = sqrt(3) * 0.5
local OX = 240
local OY = 192

M.WIDTH = DISPLAY_W
M.HEIGHT = DISPLAY_H
M.VIEW_W = W
M.VIEW_H = H

-- Strict Tern dark-ember hex palette.
local COL_CELL = "#2c313a"
local COL_QUEEN = "#2a2530"
local COL_RET = "#21252b"
local COL_BORDER = "#4b5263"

local COL_EMBER = "#ff8f71"
local COL_WARN = "#f2c36a"
local COL_WARN_FILL = "#423f38"
local COL_CYAN = "#4bc8d7"
local COL_CYAN_FILL = "#2f3e47"
local COL_BLUE = "#7caef8"

local function clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

local function n1(v)
	return fmt("%.1f", v)
end

-- Flat-top hex vertices starting at angle a0_deg (default 0 = right vertex).
local function hex_vertices(cx, cy, r, a0_deg)
	local verts = {}
	local base = a0_deg or 0
	for k = 0, 5 do
		local rad = (base + 60 * k) * PI / 180
		verts[k + 1] = { cx + r * cos(rad), cy + r * sin(rad) }
	end
	return verts
end

local function hex_points_str(cx, cy, r, a0_deg)
	local verts = hex_vertices(cx, cy, r, a0_deg)
	local parts = {}
	for i = 1, 6 do
		parts[i] = n1(verts[i][1]) .. "," .. n1(verts[i][2])
	end
	return tconcat(parts, " ")
end

-- Precompute the subtle flat-top hex wallpaper once at module load.
local function build_bg_hex_grid_path()
	local r = 22
	local dx = r * 1.5
	local dy = r * K * 2
	local segs = {}
	for col_i = -1, ceil(W / dx) + 1 do
		local x = col_i * dx
		local y_off = (col_i % 2 ~= 0) and (dy * 0.5) or 0
		for row_i = -1, ceil(H / dy) + 1 do
			local y = row_i * dy + y_off
			local v = hex_vertices(x, y, r, 0)
			segs[#segs + 1] = fmt(
				"M%s %sL%s %sL%s %sL%s %s",
				n1(v[1][1]), n1(v[1][2]),
				n1(v[2][1]), n1(v[2][2]),
				n1(v[3][1]), n1(v[3][2]),
				n1(v[4][1]), n1(v[4][2])
			)
		end
	end
	return '<path d="' .. tconcat(segs) .. '" fill="none" stroke="#abb2bf" stroke-opacity="0.065" stroke-width="0.9"/>'
end

local BG_GRID_SVG = build_bg_hex_grid_path()

-- Partial completion perimeter along the 6 hex edges starting at -120 deg (top-left).
local function svg_hex_progress(out, cx, cy, r, frac, col)
	local p = clamp(frac or 0, 0, 1)
	if p <= 0.005 then return end
	local verts = hex_vertices(cx, cy, r, -120)
	local edge_len = r
	local rem = p * edge_len * 6
	local pts = { n1(verts[1][1]) .. "," .. n1(verts[1][2]) }
	for k = 1, 6 do
		if rem <= 0 then break end
		local a = verts[k]
		local b = verts[(k % 6) + 1]
		local t = min(1, rem / edge_len)
		local ex = a[1] + (b[1] - a[1]) * t
		local ey = a[2] + (b[2] - a[2]) * t
		pts[#pts + 1] = n1(ex) .. "," .. n1(ey)
		rem = rem - edge_len
	end
	out[#out + 1] = fmt(
		'<polyline points="%s" fill="none" stroke="%s" stroke-width="3.2" stroke-linecap="round" stroke-linejoin="round"/>',
		tconcat(pts, " "), col
	)
end

-- Curved quadratic Bezier link with optional dashes, glow, arrowhead, or end dot.
local function svg_curved_link(out, ax, ay, bx, by, pad_a, pad_b, bend, col, stroke_op, stroke_w, dashed, arrow, end_dot, glow)
	local dx = bx - ax
	local dy = by - ay
	local dist = sqrt(dx * dx + dy * dy)
	if dist < 4 then return end
	local vx, vy = dx / dist, dy / dist
	local x1 = ax + vx * pad_a
	local y1 = ay + vy * pad_a
	local x2 = bx - vx * pad_b
	local y2 = by - vy * pad_b
	local mx = (x1 + x2) * 0.5 - vy * bend
	local my = (y1 + y2) * 0.5 + vx * bend

	local hl = sqrt((x2 - mx) * (x2 - mx) + (y2 - my) * (y2 - my))
	if hl < 0.01 then hl = 1 end
	local tx, ty = (x2 - mx) / hl, (y2 - my) / hl

	local ex = arrow and (x2 - tx * 7.5) or x2
	local ey = arrow and (y2 - ty * 7.5) or y2
	local d_attr = fmt("M%s %s Q%s %s %s %s", n1(x1), n1(y1), n1(mx), n1(my), n1(ex), n1(ey))

	if glow then
		out[#out + 1] = fmt(
			'<path d="%s" fill="none" stroke="%s" stroke-opacity="0.22" stroke-width="%s" stroke-linecap="round"/>',
			d_attr, col, n1((stroke_w or 2.4) * 2.4)
		)
	end

	local dash_attr = dashed and ' stroke-dasharray="6.5 4.5"' or ""
	local op_attr = (stroke_op and stroke_op < 0.99) and fmt(' stroke-opacity="%.2f"', stroke_op) or ""
	out[#out + 1] = fmt(
		'<path d="%s" fill="none" stroke="%s"%s stroke-width="%s" stroke-linecap="round"%s/>',
		d_attr, col, op_attr, n1(stroke_w or 2.2), dash_attr
	)

	if arrow then
		local base_x = x2 - tx * 9.5
		local base_y = y2 - ty * 9.5
		local p1x, p1y = base_x - ty * 4.5, base_y + tx * 4.5
		local p2x, p2y = base_x + ty * 4.5, base_y - tx * 4.5
		local fill_op = (stroke_op and stroke_op < 0.99) and fmt(' fill-opacity="%.2f"', stroke_op) or ""
		out[#out + 1] = fmt(
			'<polygon points="%s,%s %s,%s %s,%s" fill="%s"%s/>',
			n1(x2), n1(y2), n1(p1x), n1(p1y), n1(p2x), n1(p2y), col, fill_op
		)
	end

	if end_dot then
		out[#out + 1] = fmt(
			'<circle cx="%s" cy="%s" r="5.6" fill="%s" fill-opacity="0.24"/>',
			n1(x2), n1(y2), col
		)
		out[#out + 1] = fmt(
			'<circle cx="%s" cy="%s" r="3.1" fill="%s"/>',
			n1(x2), n1(y2), col
		)
	end
end

-- Clockwise from noon in the reference's 960 x 748 field. The native hit
-- regions in swarm-board.css use the same centers, independent of UI zoom.
local RING = {
	{ 480, 182, 234, 89 }, { 646, 278, 867, 222 }, { 646, 470, 879, 486 },
	{ 480, 566, 726, 662 }, { 314, 470, 94, 525 }, { 314, 278, 81, 257 },
}
local HEX = hex_points_str(0, 0, 104, -120)

local function lattice()
	local grid, wax = {}, { '<g id="wax" clip-path="url(#inside)">' }
	local tones = { "#694c2a", "#79592f", "#74532d", "#815e31" }
	for col = -7, 7 do
		for row = -5, 5 do
			local x, y = col * 54, (row + (col % 2) * 0.5) * 36 * sqrt(3)
			local fade = 1 - (x / 455) ^ 2 - (y / 354) ^ 2
			if fade > 0 then
				grid[#grid + 1] = fmt('<polygon points="%s" stroke-opacity="%.3f"/>',
					hex_points_str(x + 480, y + 374, 35), fade * 0.09)
			end
			if abs(col) <= 4 and abs(row) <= 4 then
				local tone = tones[(col * col + row * 3 + col * row) % 4 + 1]
				wax[#wax + 1] = fmt('<polygon points="%s" fill="%s" stroke="#412e20" stroke-width="1.4"/>',
					hex_points_str(col * 22.5, (row + (col % 2) * 0.5) * 15 * sqrt(3), 14.7), tone)
			end
		end
	end
	return '<g fill="none" stroke="#b1b6c0" stroke-width="1.3">' .. tconcat(grid) .. '</g>',
		'<clipPath id="inside"><polygon points="' .. HEX .. '"/></clipPath>' .. tconcat(wax) .. '</g>'
end
local FIELD, WAX = lattice()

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

local function flower(out, x, y, b)
	out[#out + 1] = fmt('<g transform="translate(%d %d)"><g class="hv-bloom"><circle r="60" fill="url(#halo)"/>', x, y)
	out[#out + 1] = fmt([[<path fill="#69966b" d="M-2 12h4v19h5v-5h14v6h-5v5H4v4h-5v-5h-12v-4h-5v-8h8v4h8z"/>
<path fill="%s" d="M-5-22H5v4h9v4h5v8h3V6h-4v9h-6v4H5v4H-6v-4h-8v-4h-5V6h-3V-6h4v-9h5v-4h8z"/>
<path fill="#fff" fill-opacity=".38" d="M-13-12h8v4h-8zm-19 8h3v3h-3zm55-16h3v3h-3z"/>
<path fill="#ffba49" d="M-7-7H7V7H-7z"/><path fill="#fff2a7" d="M-5-5H5V0H-5z"/></g>]], bees.color(b.name))
	if b.file then
		-- Only the model's ASCII filename token enters markup.
		out[#out + 1] = fmt('<text x="0" y="60" text-anchor="middle" font-family="monospace" font-size="14" fill="#b9b9c5">%.14s</text>', b.file)
	end
	out[#out + 1] = "</g>"
end

-- Rotate a normalized, curved flight onto the route then undo that basis
-- around the sprite. This keeps both the pixel art and its text upright.
local function flight(out, b, x, y, tx, ty, returning)
	local dx, dy = tx - x, ty - y
	local deg = math.atan2(dy, dx) * 180 / PI
	local scale = sqrt(dx * dx + dy * dy) / 200
	out[#out + 1] = fmt('<g transform="translate(%.1f %.1f) rotate(%.2f) scale(%.4f 1)">', x, y, deg, scale)
	if not returning then
		out[#out + 1] = '<path d="M0 0Q96 -56 200 0" stroke="#ffcf71" stroke-opacity=".5" stroke-dasharray="2 6" stroke-width="2" fill="none"/>'
	end
	out[#out + 1] = fmt('<g class="%s"><g transform="scale(%.4f 1) rotate(%.2f) scale(%d 1)">',
		returning and "hv-home" or "hv-flight", 1 / scale, -deg, dx > 0 and -1 or 1)
	sprite(out, b, false, true, true)
	out[#out + 1] = "</g></g></g>"
end

local HALO = '<radialGradient id="halo"><stop stop-color="#ffce77" stop-opacity=".26"/><stop offset="1" stop-color="#ffce77" stop-opacity="0"/></radialGradient>'
local ROOT = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 748" width="960" height="748">'
local function route(id, pos, bx, b)
	local out = { ROOT, '<defs>', HALO, '</defs><g fill="var(--sb-gold, #ffcb63)">' }
	flower(out, pos[3], pos[4], b)
	flight(out, b, pos[1] + bx, pos[2] + 9, pos[3], pos[4], false)
	out[#out + 1] = "</g></svg>"
	return { id = id, name = b.name, svg = tconcat(out) }
end

local function rim(out, cell, center)
	local sealed = cell.kind == "done"
	local retired = cell.kind == "retired"
	local stroke = cell.selected and COL_EMBER or (cell.kind == "warn" and "#ff957d" or (retired and "#858e9c" or "#ffcb63"))
	local width = center and 6 or 3
	local fill = center and "#302433" or (retired and COL_RET or "#342f2c")
	out[#out + 1] = fmt('<polygon points="%s" fill="%s"/>', HEX, fill)
	if sealed then
		out[#out + 1] = '<use href="#wax"/>'
		if cell.fresh then
			out[#out + 1] = '<g clip-path="url(#inside)"><rect class="hv-wax" x="-105" y="-91" width="210" height="182" fill="#342f2c"/></g>'
		end
	end
	local trace = cell.building and 'class="hv-build" stroke-dasharray="625 625"' or ""
	out[#out + 1] = fmt('<polygon %s points="%s" fill="none" stroke="%s" stroke-opacity=".18" stroke-width="%d" stroke-linejoin="round"/>', trace, HEX, stroke, width + 6)
	out[#out + 1] = fmt('<polygon %s points="%s" fill="none" stroke="%s" stroke-width="%d" stroke-linejoin="round"%s/>',
		trace, HEX, stroke, width, retired and ' stroke-dasharray="7 5"' or "")
	if center or sealed or cell.selected then
		out[#out + 1] = fmt('<polygon points="%s" fill="none" stroke="#fff1b1" stroke-linejoin="round" stroke-width="%d" %s/>',
			center and HEX or hex_points_str(0, 0, 97), center and 2 or 4,
			center and (cell.building and trace or 'stroke-dasharray="26 13"') or "")
	end
	if cell.building then
		out[#out + 1] = '<g class="hv-tip"><circle r="35" fill="url(#halo)"/><circle r="4" fill="#fff1ac"/><path d="M-11 3h3v3h-3zm13-17h3v3H2zm7 20h2v2H9z" fill="#ffc154"/>'
		if not center and cell.bees[1] then sprite(out, cell.bees[1], false, false, false) end
		out[#out + 1] = "</g>"
	end
	if center or (cell.prog > 0 and not sealed) then
		svg_hex_progress(out, 0, 0, 97, cell.prog, "#a8db76")
	end
end

local function render_hive(model)
	local out = { ROOT, '<defs>', HALO, WAX, '</defs><rect width="960" height="748" fill="var(--sb-field, #20262e)"/>', FIELD }
	local slots, flights, routes = {}, {}, {}
	local c = model.center
	c.building = model.phase == 1
	out[#out + 1] = '<g transform="translate(480 374)">'
	rim(out, c, true)
	out[#out + 1] = '<g transform="translate(0 -19)">'
	sprite(out, c.bee, true, model.moving and model.phase < 6, false)
	out[#out + 1] = "</g></g>"
	slots[1] = { slot_class = "hv-slot-c", id = c.id, title = c.title, sub = c.sub, sub_tone = c.sub_tone, is_queen = true, bees = { c.bee } }
	local count = 0
	for _, cell in ipairs(model.cells) do
		if cell.kind == "done" then count = count + #cell.bees end
	end
	local returned = 0
	for i, cell in ipairs(model.cells) do
		local pos = RING[i]
		local x, y = pos[1], pos[2]
		out[#out + 1] = fmt('<g transform="translate(%d %d)">', x, y)
		rim(out, cell, false)
		local home = model.phase >= 5 and cell.kind == "done"
		if home then
			out[#out + 1] = [[<g class="hv-stamp"><polygon points="-27,0 -14,-24 14,-24 27,0 14,24 -14,24" fill="#ffbe43" stroke="#ffe19a" stroke-width="3"/>
<path d="M-11 0l8 8 15-17" stroke="#80461c" stroke-width="5" stroke-linejoin="round" stroke-linecap="round" fill="none"/></g>]]
		end
		-- Launch from the outer dock so the flight doesn't cross a coworker.
		local outer = pos[3] > x and #cell.bees or 1
		local pilot = cell.bees[outer] and cell.bees[outer].active and outer or 3 - outer
		if cell.building then pilot = 1 end
		for j, b in ipairs(cell.bees) do
			local bx = #cell.bees == 2 and (j * 80 - 120) or 0
			if home then
				local angle = (-105 + 360 * returned / count) * PI / 180
				local tx, ty = 480 + 107 * cos(angle), 374 + 107 * sin(angle)
				returned = returned + 1
				if model.phase == 5 then
					flight(flights, b, x + bx, y + 9, tx, ty, true)
				else
					flights[#flights + 1] = fmt('<g transform="translate(%.1f %.1f)">', tx, ty)
					sprite(flights, b, false, false, false)
					flights[#flights + 1] = "</g>"
				end
			elseif b.active and j == pilot then
				out[#out + 1] = fmt('<polygon points="%s" fill="none" stroke="%s" stroke-width="1.5"/><circle cx="%d" cy="9" r="3" fill="%s"/>',
					hex_points_str(bx, 9, 13), bees.color(b.name), bx, bees.color(b.name))
				local layer = route(i, pos, bx, b)
				layer.building = cell.building
				routes[#routes + 1] = layer
			else
				out[#out + 1] = fmt('<g transform="translate(%d 9)">', bx)
				sprite(out, b, false, b.active, b.delivered and cell.kind ~= "done")
				out[#out + 1] = "</g>"
			end
		end
		out[#out + 1] = "</g>"
		cell.slot_class = "hv-slot-" .. tostring(i)
		cell.sub_tone = cell.kind == "done" and "ok" or (cell.kind == "active" or cell.kind == "warn") and "warn" or "muted"
		slots[#slots + 1] = cell
	end
	out[#out + 1] = tconcat(flights)
	out[#out + 1] = "</svg>"
	return { svg = tconcat(out), mime = "image/svg+xml", width = 960, height = 748, slots = slots, flights = routes }
end

-- Fixed 8-point orbit coordinates for Mentions mode (matches `.hv-ment-*`).
local MENT_RX = 166
local MENT_RY = 132
local MENT_ANGLES = { -150, -105, -60, -15, 30, 75, 120, 165 }

local function ment_xy(idx)
	local rad = MENT_ANGLES[idx] * PI / 180
	return OX + cos(rad) * MENT_RX, OY + sin(rad) * MENT_RY
end

-- Generates crisp theme-aware SVG for either "hive" or "mentions" mode and returns
-- { svg, mime, slots, width, height }.
function M.render(model)
	if model.mode == "hive" then return render_hive(model) end
	-- Include `var(--sb-canvas, #282c34)` so tern-surface's Plates::follows_theme
	-- returns true and mounts the SVG synchronously with zero worker measurement.
	local out = {
		fmt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d">', W, H, DISPLAY_W, DISPLAY_H),
		fmt('<rect x="0" y="0" width="%d" height="%d" rx="10" fill="var(--sb-canvas, #282c34)"/>', W, H),
		BG_GRID_SVG,
	}

	local slots = {}
	do
		-- Mentions graph mode: Coordinator at center + up to 8 members evenly spread around orbit.
		local MENT_DISTRIB = {
			[1] = { 1 },
			[2] = { 1, 5 },
			[3] = { 1, 3, 6 },
			[4] = { 1, 3, 5, 7 },
			[5] = { 1, 2, 4, 6, 8 },
			[6] = { 1, 2, 3, 5, 6, 7 },
			[7] = { 1, 2, 3, 4, 5, 6, 7 },
			[8] = { 1, 2, 3, 4, 5, 6, 7, 8 },
		}
		local pos = {}
		pos["coordinator"] = { x = OX, y = OY, r = 42 }

		-- Subtle orbit guide ring
		out[#out + 1] = fmt(
			'<circle cx="%d" cy="%d" r="148" fill="none" stroke="#abb2bf" stroke-opacity="0.09" stroke-width="1" stroke-dasharray="4 6"/>',
			OX, OY
		)

		local ring = model.mentions_nodes or {}
		local n_ring = min(#ring, 8)
		local slot_indices = MENT_DISTRIB[n_ring] or {}
		for i = 1, n_ring do
			local node = ring[i]
			local si = slot_indices[i] or i
			local x, y = ment_xy(si)
			pos[node.name] = { x = x, y = y, r = 29, slot_idx = si }
		end

		-- Edges first (behind circles)
		for idx, edge in ipairs(model.mentions_edges or {}) do
			local a = pos[edge.from_name]
			local b = pos[edge.to_name]
			if a and b and edge.from_name ~= edge.to_name then
				local bend = (idx % 2 == 0) and -16 or 16
				if edge.kind == "wait" then
					svg_curved_link(out, a.x, a.y, b.x, b.y, a.r + 3, b.r + 4, -18, COL_WARN, 0.95, 2.3, true, true, false, false)
				elseif edge.kind == "beam" then
					svg_curved_link(out, a.x, a.y, b.x, b.y, a.r + 3, b.r + 4, bend, COL_EMBER, 0.98, 2.6, false, false, true, true)
				else
					local w = min(3.0, 1.3 + (edge.weight or 1) * 0.35)
					svg_curved_link(out, a.x, a.y, b.x, b.y, a.r + 3, b.r + 4, bend, COL_BLUE, 0.76, w, false, true, false, false)
				end
			end
		end

		-- Center queen circle
		local c = model.center
		if c.selected then
			out[#out + 1] = fmt(
				'<circle cx="%d" cy="%d" r="45" fill="none" stroke="%s" stroke-opacity="0.22" stroke-width="5"/>',
				OX, OY, COL_EMBER
			)
		end
		out[#out + 1] = fmt(
			'<circle cx="%d" cy="%d" r="42" fill="%s" stroke="%s" stroke-opacity="%s" stroke-width="%s"/>',
			OX, OY, COL_QUEEN, COL_EMBER, c.selected and "1.0" or "0.35", c.selected and "2.4" or "1.6"
		)
		slots[#slots + 1] = {
			slot_class = "hv-ment-c",
			id = "coordinator",
			title = "@coordinator",
			sub = c.sub,
			sub_tone = c.sub_tone,
			is_queen = true,
			is_selected = c.selected == true,
			is_mentions = true,
			bees = { c.bee },
			overflow = 0,
		}

		-- Ring member circles
		for i = 1, n_ring do
			local node = ring[i]
			local p = pos[node.name]
			local fill = node.is_needs and COL_WARN_FILL
				or (node.art_state == "killed" and COL_RET)
				or (node.art_state == "working" and COL_CYAN_FILL)
				or COL_CELL
			local rim = node.selected and COL_EMBER
				or (node.is_needs and COL_WARN)
				or (node.art_state == "working" and COL_CYAN)
				or COL_BORDER
			local rim_op = node.selected and "1.0"
				or (node.is_needs and "0.90")
				or (node.art_state == "working" and "0.60")
				or "0.85"
			if node.selected then
				out[#out + 1] = fmt(
					'<circle cx="%s" cy="%s" r="32" fill="none" stroke="%s" stroke-opacity="0.22" stroke-width="5"/>',
					n1(p.x), n1(p.y), COL_EMBER
				)
			end
			out[#out + 1] = fmt(
				'<circle cx="%s" cy="%s" r="29" fill="%s" stroke="%s" stroke-opacity="%s" stroke-width="%s"/>',
				n1(p.x), n1(p.y), fill, rim, rim_op, node.selected and "2.4" or "1.5"
			)
			slots[#slots + 1] = {
				slot_class = "hv-ment-" .. tostring((p.slot_idx or i) - 1),
				id = node.name,
				title = "@" .. node.name,
				sub = node.count and (tostring(node.count) .. "×") or "",
				sub_tone = node.is_needs and "warn" or "muted",
				is_queen = false,
				is_selected = node.selected == true,
				is_mentions = true,
				bees = { {
					name = node.name,
					art_state = node.art_state,
					is_needs = node.is_needs,
					label = "@" .. node.name,
				} },
				overflow = 0,
			}
		end
	end

	out[#out + 1] = "</svg>"
	return {
		svg = tconcat(out),
		mime = "image/svg+xml",
		width = DISPLAY_W,
		height = DISPLAY_H,
		slots = slots,
	}
end

return M
