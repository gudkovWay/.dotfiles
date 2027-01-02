-- Pure-Luau crisp vector SVG generator for the Dark-Ember Hive Mission Control stage.
-- Emits a compact (~3-5 KB) theme-aware SVG mounted synchronously by tern-surface's
-- native SVG renderer (zero rasterization lag, zero async decode flash, razor-sharp
-- at every DPI). Uses the exact 480x384 coordinate space matching swarm-board.css
-- `.hv-slot-*` and `.hv-ment-*` overlay positions to 0.01%.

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
local HEX_R = 62
local HEX_G = 68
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
local COL_BORDER_DIM = "#4b5263"

local COL_EMBER = "#ff8f71"
local COL_OK = "#93ce70"
local COL_OK_FILL = "#36413a"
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

local function svg_hex(out, cx, cy, r, fill, stroke, stroke_op, stroke_w, dashed, selected)
	local pts = hex_points_str(cx, cy, r, 0)
	if selected then
		out[#out + 1] = fmt(
			'<polygon points="%s" fill="none" stroke="%s" stroke-opacity="0.24" stroke-width="6.5" stroke-linejoin="round"/>',
			pts, COL_EMBER
		)
	end
	local dash_attr = dashed and ' stroke-dasharray="6 4"' or ""
	local op_attr = (stroke_op and stroke_op < 0.99) and fmt(' stroke-opacity="%.2f"', stroke_op) or ""
	out[#out + 1] = fmt(
		'<polygon points="%s" fill="%s" stroke="%s"%s stroke-width="%s" stroke-linejoin="round"%s/>',
		pts, fill, stroke, op_attr, n1(stroke_w or 1.5), dash_attr
	)
end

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

-- Fixed deterministic axial coordinates for Center + 6 ring-1 flat-top hex slots.
-- Percentages match swarm-board.css `.hv-slot-*` to 0.01%.
local RING_SLOTS = {
	{ key = "0", q = -1, r = 0 },  -- UL (28.75%, 34.66%)
	{ key = "1", q = 1,  r = -1 }, -- UR (71.25%, 34.66%)
	{ key = "2", q = -1, r = 1 },  -- LL (28.75%, 65.34%)
	{ key = "3", q = 1,  r = 0 },  -- LR (71.25%, 65.34%)
	{ key = "4", q = 0,  r = -1 }, -- Top (50.00%, 19.33%)
	{ key = "5", q = 0,  r = 1 },  -- Bottom (50.00%, 80.67%)
}

local function hex_xy(q, r)
	return OX + 1.5 * q * HEX_G, OY + 2 * K * (r + q * 0.5) * HEX_G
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
	-- Include `var(--sb-canvas, #282c34)` so tern-surface's Plates::follows_theme
	-- returns true and mounts the SVG synchronously with zero worker measurement.
	local out = {
		fmt('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d">', W, H, DISPLAY_W, DISPLAY_H),
		fmt('<rect x="0" y="0" width="%d" height="%d" rx="10" fill="var(--sb-canvas, #282c34)"/>', W, H),
		BG_GRID_SVG,
	}

	local slots = {}
	local mode = model.mode or "hive"

	if mode == "hive" then
		local pos_by_id = {}
		local pos_by_agent = {}

		-- Center Queen hex
		local c = model.center
		pos_by_id[c.id] = { x = OX, y = OY, pad = 42 }
		pos_by_agent["coordinator"] = pos_by_id[c.id]

		local c_stroke = c.selected and COL_EMBER or COL_WARN
		local c_op = c.selected and 1.0 or 0.55
		svg_hex(out, OX, OY, HEX_R, COL_QUEEN, c_stroke, c_op, c.selected and 2.6 or 1.8, false, c.selected)
		if (c.prog or 0) > 0 then
			svg_hex_progress(out, OX, OY, HEX_R - 4.2, c.prog, COL_OK)
		end
		slots[#slots + 1] = {
			slot_class = "hv-slot-c",
			id = c.id,
			title = c.title,
			sub = c.sub,
			sub_tone = c.sub_tone,
			is_queen = true,
			is_selected = c.selected == true,
			is_retired = false,
			bees = { c.bee },
			overflow = 0,
		}

		-- Ring thread / retired hexes (up to 6)
		local cells = model.cells or {}
		local n_cells = min(#cells, 6)
		for i = 1, n_cells do
			local cell = cells[i]
			local rslot = RING_SLOTS[i]
			local x, y = hex_xy(rslot.q, rslot.r)
			pos_by_id[cell.id] = { x = x, y = y, pad = 38 }
			for _, b in ipairs(cell.bees or {}) do
				pos_by_agent[b.name] = pos_by_id[cell.id]
			end
			for _, name in ipairs(cell.all_names or {}) do
				if not pos_by_agent[name] then
					pos_by_agent[name] = pos_by_id[cell.id]
				end
			end

			local fill = COL_CELL
			local stroke = COL_BORDER
			local stroke_op = 1.0
			local dashed = false
			if cell.kind == "retired" then
				fill = COL_RET
				stroke = COL_BORDER_DIM
				stroke_op = 0.58
				dashed = true
			elseif cell.kind == "warn" then
				fill = COL_WARN_FILL
				stroke = COL_WARN
				stroke_op = 0.58
			elseif cell.kind == "done" then
				fill = COL_OK_FILL
				stroke = COL_OK
				stroke_op = 0.88
			elseif cell.kind == "active" then
				fill = COL_CYAN_FILL
				stroke = COL_CYAN
				stroke_op = 0.55
			end
			local sw = 1.5
			if cell.selected then
				stroke = COL_EMBER
				stroke_op = 1.0
				sw = 2.6
				dashed = false
			end

			svg_hex(out, x, y, HEX_R, fill, stroke, stroke_op, sw, dashed, cell.selected)
			if (cell.prog or 0) > 0 and cell.kind ~= "retired" then
				svg_hex_progress(out, x, y, HEX_R - 4.2, cell.prog, COL_OK)
			end

			slots[#slots + 1] = {
				slot_class = "hv-slot-" .. rslot.key,
				id = cell.id,
				title = cell.title,
				sub = cell.sub,
				sub_tone = cell.sub_tone,
				is_queen = false,
				is_selected = cell.selected == true,
				is_retired = cell.kind == "retired",
				bees = cell.bees or {},
				overflow = cell.overflow or 0,
			}
		end

		-- Draw curved beams & waiting_on arrows between hexes.
		for idx, link in ipairs(model.beams or {}) do
			local a = pos_by_id[link.from_id] or pos_by_agent[link.from_agent]
			local b = pos_by_id[link.to_id] or pos_by_agent[link.to_agent]
			if a and b and (abs(a.x - b.x) > 1 or abs(a.y - b.y) > 1) then
				if link.kind == "wait" then
					svg_curved_link(out, a.x, a.y, b.x, b.y, 32, 34, -14, COL_WARN, 0.95, 2.3, true, true, false, false)
				else
					local bend = (idx % 2 == 0) and -14 or 14
					svg_curved_link(out, a.x, a.y, b.x, b.y, 32, 34, bend, COL_EMBER, 0.98, 2.5, false, false, true, true)
				end
			end
		end
	else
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
