-- Pure-Luau RGBA -> PNG rasterizer for the Dark-Ember Hive Mission Control stage.
-- Draws flat-top hexagonal honeycomb cells (Hive mode) or radial directed graph
-- (Mentions mode), per-hex colored completion perimeter strokes, active Ember beam,
-- and dashed amber waiting_on curved arrows. Returns both PNG bytes and exact slot
-- metadata so host.luau overlays crisp clickable bee buttons cleanly inside bounds.

local bees = require("./bees")

local M = {}

local floor = math.floor
local ceil = math.ceil
local sqrt = math.sqrt
local cos = math.cos
local sin = math.sin
local min = math.min
local max = math.max
local abs = math.abs
local PI = math.pi

-- Fixed canvas geometry (exact 5:4 aspect ratio, fast to rasterize & crisp).
local W = 480
local H = 384
local K = sqrt(3) * 0.5
local HEX_R = 62
local HEX_G = 68
local OX = 240
local OY = 192

M.WIDTH = W
M.HEIGHT = H

-- Strict Tern dark-ember palette.
local C_BG = { 40, 44, 52, 255 }       -- #282c34 canvas
local C_GRID = { 171, 178, 191, 13 }   -- subtle background hex grid
local C_CELL = { 44, 49, 58, 255 }     -- #2c313a elevated hex
local C_QUEEN = { 42, 37, 48, 255 }    -- #2a2530 agent dark violet
local C_RET = { 33, 37, 43, 255 }      -- #21252b chrome retired
local C_BORDER = { 75, 82, 99, 255 }   -- #4b5263 hairline border
local C_BORDER_DIM = { 75, 82, 99, 150 }

local C_EMBER = { 255, 143, 113, 255 } -- #ff8f71 active beam & selection
local C_EMBER_GLOW = { 255, 143, 113, 46 }
local C_OK = { 147, 206, 112, 255 }    -- #93ce70 done
local C_OK_FILL = { 54, 65, 58, 255 }  -- mix(ok 11%, elevated)
local C_WARN = { 242, 195, 106, 255 }  -- #f2c36a needs-you / waiting_on
local C_WARN_FILL = { 66, 63, 56, 255 }-- mix(warn 14%, elevated)
local C_WARN_RIM = { 242, 195, 106, 140 }
local C_CYAN = { 75, 200, 215, 255 }   -- #4bc8d7 active/working
local C_CYAN_FILL = { 47, 62, 71, 255 }-- mix(cyan 10%, elevated)
local C_CYAN_RIM = { 75, 200, 215, 130 }
local C_BLUE = { 124, 174, 248, 195 }  -- #7caef8 mentions edge

local function clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

local function new_canvas()
	local total = W * H * 4
	local buf = {}
	local r, g, b = C_BG[1], C_BG[2], C_BG[3]
	for i = 1, total, 4 do
		buf[i] = r
		buf[i + 1] = g
		buf[i + 2] = b
		buf[i + 3] = 255
	end
	return buf
end

local function blend_px(buf, x, y, r, g, b, a)
	if x < 0 or y < 0 or x >= W or y >= H or a <= 0 then
		return
	end
	local idx = (y * W + x) * 4
	if a >= 255 then
		buf[idx + 1] = r
		buf[idx + 2] = g
		buf[idx + 3] = b
		buf[idx + 4] = 255
		return
	end
	local fa = a / 255
	local inv = 1 - fa
	buf[idx + 1] = floor(r * fa + buf[idx + 1] * inv + 0.5)
	buf[idx + 2] = floor(g * fa + buf[idx + 2] * inv + 0.5)
	buf[idx + 3] = floor(b * fa + buf[idx + 3] * inv + 0.5)
end

-- Anti-aliased line segment (capsule SDF).
local function draw_segment(buf, x0, y0, x1, y1, half_w, col)
	local dx = x1 - x0
	local dy = y1 - y0
	local len2 = dx * dx + dy * dy
	local pad = ceil(half_w + 1.5)
	local minx = max(0, floor(min(x0, x1)) - pad)
	local maxx = min(W - 1, ceil(max(x0, x1)) + pad)
	local miny = max(0, floor(min(y0, y1)) - pad)
	local maxy = min(H - 1, ceil(max(y0, y1)) + pad)
	local r, g, b, a = col[1], col[2], col[3], col[4]
	for y = miny, maxy do
		local py = y + 0.5
		for x = minx, maxx do
			local px = x + 0.5
			local t = 0
			if len2 > 0.0001 then
				t = clamp(((px - x0) * dx + (py - y0) * dy) / len2, 0, 1)
			end
			local cx = x0 + dx * t
			local cy = y0 + dy * t
			local dist = sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy))
			local cov = clamp(half_w + 0.65 - dist, 0, 1)
			if cov > 0 then
				blend_px(buf, x, y, r, g, b, floor(a * cov + 0.5))
			end
		end
	end
end

local function draw_dashed_segment(buf, x0, y0, x1, y1, half_w, col, dash_on, dash_off)
	local dx = x1 - x0
	local dy = y1 - y0
	local len = sqrt(dx * dx + dy * dy)
	if len < 0.5 then return end
	local ux, uy = dx / len, dy / len
	local period = dash_on + dash_off
	local d = 0
	while d < len do
		local d2 = min(len, d + dash_on)
		draw_segment(buf, x0 + ux * d, y0 + uy * d, x0 + ux * d2, y0 + uy * d2, half_w, col)
		d = d + period
	end
end

local function fill_circle(buf, cx, cy, rad, col)
	local pad = ceil(rad + 1.5)
	local minx = max(0, floor(cx - pad))
	local maxx = min(W - 1, ceil(cx + pad))
	local miny = max(0, floor(cy - pad))
	local maxy = min(H - 1, ceil(cy + pad))
	local r, g, b, a = col[1], col[2], col[3], col[4]
	for y = miny, maxy do
		local dy = y + 0.5 - cy
		for x = minx, maxx do
			local dx = x + 0.5 - cx
			local dist = sqrt(dx * dx + dy * dy)
			local cov = clamp(rad + 0.5 - dist, 0, 1)
			if cov > 0 then
				blend_px(buf, x, y, r, g, b, floor(a * cov + 0.5))
			end
		end
	end
end

local function stroke_circle(buf, cx, cy, rad, half_w, col)
	local pad = ceil(rad + half_w + 1.5)
	local minx = max(0, floor(cx - pad))
	local maxx = min(W - 1, ceil(cx + pad))
	local miny = max(0, floor(cy - pad))
	local maxy = min(H - 1, ceil(cy + pad))
	local r, g, b, a = col[1], col[2], col[3], col[4]
	for y = miny, maxy do
		local dy = y + 0.5 - cy
		for x = minx, maxx do
			local dx = x + 0.5 - cx
			local dist = abs(sqrt(dx * dx + dy * dy) - rad)
			local cov = clamp(half_w + 0.65 - dist, 0, 1)
			if cov > 0 then
				blend_px(buf, x, y, r, g, b, floor(a * cov + 0.5))
			end
		end
	end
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

-- Smooth anti-aliased flat-top hex fill + optional border using exact hex SDF.
local function draw_hex(buf, cx, cy, r, fill_col, stroke_col, stroke_w, dashed)
	local apothem = r * K
	local sw = stroke_w or 1.4
	local minx = max(0, floor(cx - r - sw - 2))
	local maxx = min(W - 1, ceil(cx + r + sw + 2))
	local miny = max(0, floor(cy - apothem - sw - 2))
	local maxy = min(H - 1, ceil(cy + apothem + sw + 2))
	local fr, fg, fb, fa = fill_col[1], fill_col[2], fill_col[3], fill_col[4]
	local sr, sg, sb, sa = stroke_col[1], stroke_col[2], stroke_col[3], stroke_col[4]

	for y = miny, maxy do
		local dy = abs(y + 0.5 - cy)
		for x = minx, maxx do
			local dx = abs(x + 0.5 - cx)
			local sd = max(dy, dx * K + dy * 0.5) - apothem
			if sd <= 0.7 then
				local cov = clamp(0.5 - sd, 0, 1)
				if cov > 0 then
					blend_px(buf, x, y, fr, fg, fb, floor(fa * cov + 0.5))
				end
			end
			if not dashed then
				local bd = abs(sd)
				if bd <= sw * 0.5 + 0.8 then
					local bcov = clamp(sw * 0.5 + 0.65 - bd, 0, 1)
					if bcov > 0 then
						blend_px(buf, x, y, sr, sg, sb, floor(sa * bcov + 0.5))
					end
				end
			end
		end
	end

	if dashed then
		local verts = hex_vertices(cx, cy, r, 0)
		for k = 1, 6 do
			local a = verts[k]
			local b = verts[(k % 6) + 1]
			draw_dashed_segment(buf, a[1], a[2], b[1], b[2], sw * 0.5, stroke_col, 6, 4)
		end
	end
end

-- Strokes a partial completion perimeter along the 6 hex edges starting at -120 deg (top-left).
local function draw_hex_progress(buf, cx, cy, r, frac, col)
	local p = clamp(frac or 0, 0, 1)
	if p <= 0.005 then return end
	local verts = hex_vertices(cx, cy, r, -120)
	local edge_len = r
	local total_len = edge_len * 6
	local rem = p * total_len
	for k = 1, 6 do
		if rem <= 0 then break end
		local a = verts[k]
		local b = verts[(k % 6) + 1]
		local t = min(1, rem / edge_len)
		local ex = a[1] + (b[1] - a[1]) * t
		local ey = a[2] + (b[2] - a[2]) * t
		draw_segment(buf, a[1], a[2], ex, ey, 1.8, col)
		rem = rem - edge_len
	end
end

-- Subtle flat-top hex wallpaper texture behind the Hive.
local function draw_bg_hex_grid(buf)
	local r = 22
	local dx = r * 1.5
	local dy = r * K * 2
	for col_i = -1, ceil(W / dx) + 1 do
		local x = col_i * dx
		local y_off = (col_i % 2 ~= 0) and (dy * 0.5) or 0
		for row_i = -1, ceil(H / dy) + 1 do
			local y = row_i * dy + y_off
			local verts = hex_vertices(x, y, r, 0)
			for k = 1, 3 do
				local a = verts[k]
				local b = verts[k + 1]
				draw_segment(buf, a[1], a[2], b[1], b[2], 0.45, C_GRID)
			end
		end
	end
end

local function fill_triangle(buf, x1, y1, x2, y2, x3, y3, col)
	local minx = max(0, floor(min(x1, min(x2, x3))) - 1)
	local maxx = min(W - 1, ceil(max(x1, max(x2, x3))) + 1)
	local miny = max(0, floor(min(y1, min(y2, y3))) - 1)
	local maxy = min(H - 1, ceil(max(y1, max(y2, y3))) + 1)
	local r, g, b, a = col[1], col[2], col[3], col[4]
	local function edge(ax, ay, bx, by, px, py)
		return (px - ax) * (by - ay) - (py - ay) * (bx - ax)
	end
	local area = edge(x1, y1, x2, y2, x3, y3)
	if abs(area) < 0.01 then return end
	local sign = area > 0 and 1 or -1
	for y = miny, maxy do
		local py = y + 0.5
		for x = minx, maxx do
			local px = x + 0.5
			if edge(x1, y1, x2, y2, px, py) * sign >= -0.4
				and edge(x2, y2, x3, y3, px, py) * sign >= -0.4
				and edge(x3, y3, x1, y1, px, py) * sign >= -0.4
			then
				blend_px(buf, x, y, r, g, b, a)
			end
		end
	end
end

-- Curved quadratic Bezier link with optional dashes, arrowhead, or end dot.
local function draw_curved_link(buf, ax, ay, bx, by, pad_a, pad_b, bend, col, half_w, dashed, arrow, end_dot)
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

	local steps = 18
	local px, py = x1, y1
	local accum = 0
	local dash_on, dash_off = 6.5, 4.5
	local period = dash_on + dash_off

	for i = 1, steps do
		local t = i / steps
		local omt = 1 - t
		local nx = omt * omt * x1 + 2 * omt * t * mx + t * t * ex
		local ny = omt * omt * y1 + 2 * omt * t * my + t * t * ey
		local slen = sqrt((nx - px) * (nx - px) + (ny - py) * (ny - py))
		if not dashed or ((accum % period) < dash_on) then
			draw_segment(buf, px, py, nx, ny, half_w, col)
		end
		accum = accum + slen
		px, py = nx, ny
	end

	if arrow then
		local base_x = x2 - tx * 9.5
		local base_y = y2 - ty * 9.5
		fill_triangle(
			buf,
			x2, y2,
			base_x - ty * 4.5, base_y + tx * 4.5,
			base_x + ty * 4.5, base_y - tx * 4.5,
			col
		)
	end
	if end_dot then
		fill_circle(buf, x2, y2, 4.2, C_EMBER_GLOW)
		fill_circle(buf, x2, y2, 2.8, col)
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

-- Renders either "hive" or "mentions" mode and returns { png, slots, width, height }.
-- `model` is prepared by host.luau:
--   mode: "hive" | "mentions"
--   cells: array of { id, title, sub, sub_tone, prog, kind, selected, bees = { {name, art_state, label, is_needs} }, overflow }
--   center: { id, title, sub, sub_tone, prog, selected, bee = {name, art_state, is_needs} }
--   beams: array of { from_id, to_id, kind = "beam"|"wait"|"mention", weight }
--   mentions_nodes: array of { name, art_state, is_needs, selected, count } (max 8 non-coordinator)
--   mentions_edges: array of { from_name, to_name, kind, weight }
function M.render(model)
	local buf = new_canvas()
	draw_bg_hex_grid(buf)

	local slots = {}
	local mode = model.mode or "hive"

	if mode == "hive" then
		local pos_by_id = {}
		local pos_by_agent = {}

		-- Center Queen hex
		local c = model.center
		pos_by_id[c.id] = { x = OX, y = OY, pad = 42 }
		pos_by_agent["coordinator"] = pos_by_id[c.id]

		local c_rim = c.selected and C_EMBER or C_WARN_RIM
		draw_hex(buf, OX, OY, HEX_R, C_QUEEN, c_rim, c.selected and 2.6 or 1.8, false)
		if (c.prog or 0) > 0 then
			draw_hex_progress(buf, OX, OY, HEX_R - 4.2, c.prog, C_OK)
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

			local fill = C_CELL
			local stroke = C_BORDER
			local dashed = false
			if cell.kind == "retired" then
				fill = C_RET
				stroke = C_BORDER_DIM
				dashed = true
			elseif cell.kind == "warn" then
				fill = C_WARN_FILL
				stroke = C_WARN_RIM
			elseif cell.kind == "done" then
				fill = C_OK_FILL
				stroke = C_OK
			elseif cell.kind == "active" then
				fill = C_CYAN_FILL
				stroke = C_CYAN_RIM
			end
			local sw = 1.5
			if cell.selected then
				stroke = C_EMBER
				sw = 2.6
				dashed = false
			end

			draw_hex(buf, x, y, HEX_R, fill, stroke, sw, dashed)
			if (cell.prog or 0) > 0 and cell.kind ~= "retired" then
				draw_hex_progress(buf, x, y, HEX_R - 4.2, cell.prog, C_OK)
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
					draw_curved_link(buf, a.x, a.y, b.x, b.y, 32, 34, -14, C_WARN, 1.45, true, true, false)
				else
					local bend = (idx % 2 == 0) and -14 or 14
					draw_curved_link(buf, a.x, a.y, b.x, b.y, 32, 34, bend, C_EMBER, 1.5, false, false, true)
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
		stroke_circle(buf, OX, OY, 148, 0.55, C_GRID)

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
					draw_curved_link(buf, a.x, a.y, b.x, b.y, a.r + 3, b.r + 4, -18, C_WARN, 1.45, true, true, false)
				elseif edge.kind == "beam" then
					draw_curved_link(buf, a.x, a.y, b.x, b.y, a.r + 3, b.r + 4, bend, C_EMBER, 1.55, false, false, true)
				else
					local w = min(1.8, 0.8 + (edge.weight or 1) * 0.25)
					draw_curved_link(buf, a.x, a.y, b.x, b.y, a.r + 3, b.r + 4, bend, C_BLUE, w, false, true, false)
				end
			end
		end

		-- Center queen circle
		local c = model.center
		fill_circle(buf, OX, OY, 42, C_QUEEN)
		stroke_circle(buf, OX, OY, 42, c.selected and 1.4 or 1.0, c.selected and C_EMBER or C_EMBER_GLOW)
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
			local fill = node.is_needs and C_WARN_FILL
				or (node.art_state == "killed" and C_RET)
				or (node.art_state == "working" and C_CYAN_FILL)
				or C_CELL
			local rim = node.selected and C_EMBER
				or (node.is_needs and C_WARN)
				or (node.art_state == "working" and C_CYAN_RIM)
				or C_BORDER
			fill_circle(buf, p.x, p.y, p.r, fill)
			stroke_circle(buf, p.x, p.y, p.r, node.selected and 1.4 or 0.9, rim)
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

	local png = bees.encode_png(W, H, buf)
	return {
		png = png,
		width = W,
		height = H,
		slots = slots,
	}
end

return M
