-- Pure-Luau procedural 22x18 pixel-art bee generator + minimal RGBA PNG encoder.
-- Ports the exact AGY hive.js bee ramp, 3D spherical lighting, wings, crown,
-- sleep Zzz, and retired greyscale treatment, pre-upscaled by integer factor
-- (1x=22x18, 2x=44x36, 3x=66x54) before PNG encoding so stencil_ui draws razor
-- sharp pixel art at every DPI.

local M = {}

local floor = math.floor
local sqrt = math.sqrt
local min = math.min
local max = math.max
local abs = math.abs
local schar = string.char
local sbyte = string.byte
local tconcat = table.concat

local band = bit32.band
local bor = bit32.bor
local bxor = bit32.bxor
local rshift = bit32.rshift
local lshift = bit32.lshift

-- Fast single-byte string lookup table (0..255).
local BYTE_CHAR = {}
for i = 0, 255 do
	BYTE_CHAR[i] = schar(i)
end

-- Precomputed IEEE 802.3 CRC32 table.
local CRC_TABLE = {}
for i = 0, 255 do
	local c = i
	for _ = 1, 8 do
		if band(c, 1) ~= 0 then
			c = bxor(0xEDB88320, rshift(c, 1))
		else
			c = rshift(c, 1)
		end
	end
	CRC_TABLE[i] = c
end

local function u32be(n)
	return BYTE_CHAR[band(rshift(n, 24), 255)]
		.. BYTE_CHAR[band(rshift(n, 16), 255)]
		.. BYTE_CHAR[band(rshift(n, 8), 255)]
		.. BYTE_CHAR[band(n, 255)]
end

local function u16le(n)
	return BYTE_CHAR[band(n, 255)] .. BYTE_CHAR[band(rshift(n, 8), 255)]
end

local function crc32_update(crc, str)
	local len = #str
	for i = 1, len do
		local b = sbyte(str, i)
		crc = bxor(CRC_TABLE[band(bxor(crc, b), 255)], rshift(crc, 8))
	end
	return crc
end

local function png_chunk(tag, payload_parts)
	local total = 0
	for i = 1, #payload_parts do
		total = total + #payload_parts[i]
	end
	local crc = crc32_update(0xFFFFFFFF, tag)
	for i = 1, #payload_parts do
		crc = crc32_update(crc, payload_parts[i])
	end
	crc = bxor(crc, 0xFFFFFFFF)
	local out = { u32be(total), tag }
	for i = 1, #payload_parts do
		out[#out + 1] = payload_parts[i]
	end
	out[#out + 1] = u32be(crc)
	return tconcat(out)
end

-- Encodes a flat 1-indexed RGBA byte table (length = w * h * 4, values 0..255)
-- into a valid PNG binary string using RFC 1950/1951 uncompressed zlib stored blocks.
function M.encode_png(w, h, rgba)
	local row_bytes = 1 + w * 4
	local rows = {}
	local s1 = 1
	local s2 = 0

	for y = 0, h - 1 do
		local row = { BYTE_CHAR[0] }
		local base = y * w * 4
		s2 = (s2 + s1) % 65521
		local idx = 2
		for x = 1, w * 4 do
			local b = rgba[base + x]
			if b < 0 then
				b = 0
			elseif b > 255 then
				b = 255
			end
			row[idx] = BYTE_CHAR[b]
			idx = idx + 1
			s1 = s1 + b
			s2 = s2 + s1
			if x % 2048 == 0 then
				s1 = s1 % 65521
				s2 = s2 % 65521
			end
		end
		s1 = s1 % 65521
		s2 = s2 % 65521
		rows[y + 1] = tconcat(row)
	end

	-- Pack scanline rows into <= 65535-byte stored DEFLATE blocks.
	local MAX_BLK = 65535
	local idat_parts = { "\120\1" } -- zlib CMF=0x78, FLG=0x01
	local acc = {}
	local acc_len = 0
	local total_raw = h * row_bytes
	local emitted = 0

	local function flush_block(is_final)
		if acc_len == 0 and not is_final then
			return
		end
		local bfinal = is_final and 1 or 0
		local nlen = bxor(acc_len, 0xFFFF)
		idat_parts[#idat_parts + 1] = BYTE_CHAR[bfinal] .. u16le(acc_len) .. u16le(nlen)
		for i = 1, #acc do
			idat_parts[#idat_parts + 1] = acc[i]
		end
		acc = {}
		acc_len = 0
	end

	for i = 1, #rows do
		local r = rows[i]
		local rlen = #r
		if acc_len + rlen > MAX_BLK then
			flush_block(false)
		end
		acc[#acc + 1] = r
		acc_len = acc_len + rlen
		emitted = emitted + rlen
		if emitted == total_raw then
			flush_block(true)
		end
	end
	if total_raw == 0 then
		flush_block(true)
	end

	local adler = bor(lshift(s2, 16), s1)
	idat_parts[#idat_parts + 1] = u32be(adler)

	local ihdr = u32be(w) .. u32be(h) .. "\8\6\0\0\0"
	return "\137PNG\13\10\26\10"
		.. png_chunk("IHDR", { ihdr })
		.. png_chunk("IDAT", idat_parts)
		.. png_chunk("IEND", {})
end

-- Deterministic 12-hue palette matching AGY hive.js.
local PALETTE = { 12, 150, 262, 330, 196, 228, 96, 28, 290, 175, 350, 60 }

local function hash_str(s)
	local a = 7
	local len = #s
	for i = 1, len do
		a = (a * 31 + sbyte(s, i)) % 4294967296
	end
	return a
end

function M.hue_index(name)
	local n = tostring(name or "")
	if n == "coordinator" then
		return 0
	end
	return (hash_str(n) % 12) + 1
end

function M.hue_of(name)
	local n = tostring(name or "")
	if n == "coordinator" then
		return 46
	end
	return PALETTE[M.hue_index(n)]
end

function M.tile_class(name)
	local n = tostring(name or "")
	if n == "coordinator" then
		return "sb-hue-queen"
	end
	return "sb-hue-" .. tostring(M.hue_index(n))
end

local function shift_hue(h, target, amt)
	local d = ((target - h + 540) % 360) - 180
	return h + d * amt
end

local function hsl_rgb(h, s, l)
	h = ((h % 360) + 360) % 360
	s = s / 100
	l = l / 100
	local a = s * min(l, 1 - l)
	local function f(n)
		local k = (n + h / 30) % 12
		local v = l - a * max(-1, min(k - 3, min(9 - k, 1)))
		return floor(v * 255 + 0.5)
	end
	return { f(0), f(8), f(4), 255 }
end

local function make_ramp(name)
	local h = M.hue_of(name)
	return {
		spec = hsl_rgb(shift_hue(h, 55, 0.28), 96, 90),
		hi = hsl_rgb(shift_hue(h, 55, 0.18), 90, 74),
		mid = hsl_rgb(h, 78, 60),
		sh = hsl_rgb(shift_hue(h, 265, 0.22), 58, 44),
		ol = hsl_rgb(shift_hue(h, 265, 0.35), 42, 19),
		skh = hsl_rgb(shift_hue(h, 265, 0.15), 20, 30),
		sk = hsl_rgb(shift_hue(h, 265, 0.30), 24, 18),
		skd = hsl_rgb(shift_hue(h, 265, 0.45), 32, 10),
	}
end

local W = 22
local H = 18
local CX = 11.0
local CY = 10.5
local RX = 7.3
local RY = 4.8

local LN = sqrt(0.42 * 0.42 + 0.62 * 0.62 + 0.66 * 0.66)
local LX = -0.42 / LN
local LY = -0.62 / LN
local LZ = 0.66 / LN

local N4 = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local function inside(x, y)
	local nx = (x + 0.5 - CX) / RX
	local ny = (y + 0.5 - CY) / RY
	return (nx * nx + ny * ny) <= 1.0
end

local function is_stripe(x, y)
	local ny = (y + 0.5 - CY) / RY
	local u = x + 0.5 + 1.15 * ny * ny
	return (u > 10.6 and u < 12.5) or (u > 14.3 and u < 16.1) or (u > 17.9)
end

local function expand_rows(spec)
	local pts = {}
	for i = 1, #spec do
		local row = spec[i]
		local y, x0, x1 = row[1], row[2], row[3]
		for x = x0, x1 do
			pts[#pts + 1] = { x, y }
		end
	end
	return pts
end

local WING_LANDED_FRONT = expand_rows({ { 5, 14, 17 }, { 6, 13, 18 } })
local WING_F0_BACK = expand_rows({ { 1, 16, 17 }, { 2, 16, 18 }, { 3, 15, 18 }, { 4, 15, 17 }, { 5, 15, 16 } })
local WING_F0_FRONT = expand_rows({ { 0, 13, 14 }, { 1, 12, 15 }, { 2, 11, 15 }, { 3, 11, 14 }, { 4, 11, 13 }, { 5, 11, 12 } })
local WING_F1_BACK = expand_rows({ { 3, 16, 18 }, { 4, 15, 19 }, { 5, 16, 18 } })
local WING_F1_FRONT = expand_rows({ { 3, 13, 16 }, { 4, 12, 17 }, { 5, 12, 17 }, { 6, 13, 15 } })

local COL_WING_EDGE = { 140, 160, 192, 235 }
local COL_WING_FILL = { 255, 255, 255, 199 }
local COL_WHITE = { 255, 255, 255, 255 }
local COL_BLUSH_1 = { 255, 128, 150, 140 }
local COL_BLUSH_2 = { 255, 128, 150, 89 }
local COL_GOLD_1 = { 247, 206, 91, 255 }
local COL_GOLD_2 = { 255, 233, 166, 255 }
local COL_GOLD_3 = { 201, 138, 43, 255 }
local COL_GEM = { 228, 86, 106, 255 }
local COL_ZZZ = { 167, 173, 187, 255 }

local function blend_pixel(buf, x, y, col)
	if x < 0 or y < 0 or x >= W or y >= H then
		return
	end
	local i = (y * W + x) * 4
	local sr, sg, sb, sa = col[1], col[2], col[3], col[4]
	if sa >= 255 then
		buf[i + 1] = sr
		buf[i + 2] = sg
		buf[i + 3] = sb
		buf[i + 4] = 255
		return
	end
	if sa <= 0 then
		return
	end
	local dr, dg, db, da = buf[i + 1], buf[i + 2], buf[i + 3], buf[i + 4]
	local fa = sa / 255
	local fda = da / 255
	local out_a = fa + fda * (1 - fa)
	if out_a <= 0 then
		buf[i + 1], buf[i + 2], buf[i + 3], buf[i + 4] = 0, 0, 0, 0
		return
	end
	buf[i + 1] = floor((sr * fa + dr * fda * (1 - fa)) / out_a + 0.5)
	buf[i + 2] = floor((sg * fa + dg * fda * (1 - fa)) / out_a + 0.5)
	buf[i + 3] = floor((sb * fa + db * fda * (1 - fa)) / out_a + 0.5)
	buf[i + 4] = floor(out_a * 255 + 0.5)
end

local function draw_wing(buf, pts, glint)
	local set = {}
	for i = 1, #pts do
		local p = pts[i]
		set[p[2] * 32 + p[1]] = true
	end
	local glint_x, glint_y = nil, nil
	for i = 1, #pts do
		local x, y = pts[i][1], pts[i][2]
		local edge = false
		for n = 1, 4 do
			local nx = x + N4[n][1]
			local ny = y + N4[n][2]
			if not set[ny * 32 + nx] then
				edge = true
				break
			end
		end
		blend_pixel(buf, x, y, edge and COL_WING_EDGE or COL_WING_FILL)
		if glint and not edge then
			if not glint_y or y < glint_y or (y == glint_y and x < glint_x) then
				glint_x, glint_y = x, y
			end
		end
	end
	if glint and glint_x then
		blend_pixel(buf, glint_x, glint_y, COL_WHITE)
	end
end

-- Normalizes swarm member state into pixel-art state:
-- "working" | "needs_you" | "parked" | "landed" | "killed"
function M.art_state(name, state, is_needs)
	if state == "killed" or state == "retired" then
		return "killed"
	end
	if is_needs then
		return "needs_you"
	end
	if state == "working" then
		return "working"
	end
	if tostring(name or "") == "coordinator" then
		return "landed"
	end
	return "parked"
end

-- Renders raw PNG binary string for a bee at integer scale (1, 2, or 3).
function M.render_bee_png(name, art_state, frame, scale)
	local s = floor(tonumber(scale) or 1)
	if s < 1 then s = 1 end
	if s > 3 then s = 3 end
	local f = (tonumber(frame) or 0) % 2
	local n = tostring(name or "worker")
	local queen = (n == "coordinator")
	local retired = (art_state == "killed" or art_state == "retired")
	local landed = (art_state == "parked" or art_state == "waiting" or art_state == "landed" or retired)
	local asleep = (art_state == "parked")
	local R = make_ramp(n)

	local buf = {}
	local total = W * H * 4
	for i = 1, total do
		buf[i] = 0
	end

	local back, front
	if landed then
		front = WING_LANDED_FRONT
	elseif f == 0 then
		back = WING_F0_BACK
		front = WING_F0_FRONT
	else
		back = WING_F1_BACK
		front = WING_F1_FRONT
	end

	if back then
		draw_wing(buf, back, false)
	end

	-- Spherical shaded body + stripes.
	for y = 0, H - 1 do
		for x = 0, W - 1 do
			if inside(x, y) then
				local nx = (x + 0.5 - CX) / RX
				local ny = (y + 0.5 - CY) / RY
				local rr = min(1.0, nx * nx + ny * ny)
				local nz = sqrt(max(0.0, 1.0 - rr))
				local I = nx * LX + ny * LY + nz * LZ
				local col
				if is_stripe(x, y) then
					if I > 0.80 then
						col = R.skh
					elseif I > 0.30 then
						col = R.sk
					else
						col = R.skd
					end
				else
					if I > 0.965 then
						col = R.spec
					elseif I > 0.78 then
						col = R.hi
					elseif I > 0.26 then
						col = R.mid
					else
						col = R.sh
					end
				end
				blend_pixel(buf, x, y, col)
			end
		end
	end

	-- Lit outline around body.
	for y = 0, H - 1 do
		for x = 0, W - 1 do
			if not inside(x, y) then
				local has_nb = false
				local next_to_stripe = false
				for k = 1, 4 do
					local bx = x + N4[k][1]
					local by = y + N4[k][2]
					if inside(bx, by) then
						has_nb = true
						if is_stripe(bx, by) then
							next_to_stripe = true
						end
					end
				end
				if has_nb then
					local nx = (x + 0.5 - CX) / RX
					local ny = (y + 0.5 - CY) / RY
					local nlen = sqrt(nx * nx + ny * ny)
					local d = nlen > 0 and ((nx / nlen) * LX + (ny / nlen) * LY) or 0
					blend_pixel(buf, x, y, (d > 0.5 and not next_to_stripe) and R.sh or R.ol)
				end
			end
		end
	end

	-- Stinger
	blend_pixel(buf, 19, 10, R.ol)
	blend_pixel(buf, 20, 10, R.ol)

	-- Face
	if asleep then
		blend_pixel(buf, 6, 10, R.ol)
		blend_pixel(buf, 7, 10, R.ol)
	else
		blend_pixel(buf, 6, 9, COL_WHITE)
		blend_pixel(buf, 7, 9, R.skd)
		blend_pixel(buf, 6, 10, R.skd)
		blend_pixel(buf, 7, 10, R.skd)
	end
	blend_pixel(buf, 5, 11, COL_BLUSH_1)
	blend_pixel(buf, 4, 11, COL_BLUSH_2)

	-- Crown (coordinator) or antennae (workers)
	if queen then
		blend_pixel(buf, 5, 5, COL_GOLD_3)
		blend_pixel(buf, 6, 5, COL_GOLD_1)
		blend_pixel(buf, 7, 5, COL_GEM)
		blend_pixel(buf, 8, 5, COL_GOLD_1)
		blend_pixel(buf, 9, 5, COL_GOLD_3)
		blend_pixel(buf, 5, 4, COL_GOLD_2)
		blend_pixel(buf, 7, 4, COL_GOLD_2)
		blend_pixel(buf, 9, 4, COL_GOLD_2)
		blend_pixel(buf, 7, 3, COL_GOLD_2)
	else
		blend_pixel(buf, 7, 5, R.ol)
		blend_pixel(buf, 6, 4, R.ol)
		blend_pixel(buf, 5, 3, R.ol)
		blend_pixel(buf, 4, 3, R.sk)
		blend_pixel(buf, 9, 5, R.ol)
		blend_pixel(buf, 9, 4, R.ol)
		blend_pixel(buf, 9, 3, R.ol)
		blend_pixel(buf, 8, 2, R.sk)
	end

	draw_wing(buf, front, true)

	-- Sleep Zzz glyph
	if asleep then
		local zpts = {
			{ 0, 0 }, { 1, 0 }, { 2, 0 }, { 3, 0 },
			{ 2, 1 }, { 1, 2 },
			{ 0, 3 }, { 1, 3 }, { 2, 3 }, { 3, 3 },
		}
		for i = 1, #zpts do
			blend_pixel(buf, zpts[i][1], zpts[i][2], COL_ZZZ)
		end
	end

	-- Desaturated dimmed greyscale for retired/killed workers.
	if retired then
		for i = 1, total, 4 do
			local a = buf[i + 3]
			if a > 0 then
				local lum = floor(buf[i] * 0.299 + buf[i + 1] * 0.587 + buf[i + 2] * 0.114 + 0.5)
				buf[i] = lum
				buf[i + 1] = lum
				buf[i + 2] = lum
				buf[i + 3] = floor(a * 0.58 + 0.5)
			end
		end
	end

	if s == 1 then
		return M.encode_png(W, H, buf), W, H
	end

	-- Exact integer nearest-neighbor upscale before PNG encoding.
	local uw = W * s
	local uh = H * s
	local up = {}
	for i = 1, uw * uh * 4 do
		up[i] = 0
	end
	for y = 0, H - 1 do
		for x = 0, W - 1 do
			local si = (y * W + x) * 4
			local r, g, b, a = buf[si + 1], buf[si + 2], buf[si + 3], buf[si + 4]
			if a > 0 then
				for dy = 0, s - 1 do
					local py = y * s + dy
					for dx = 0, s - 1 do
						local di = (py * uw + (x * s + dx)) * 4
						up[di + 1] = r
						up[di + 2] = g
						up[di + 3] = b
						up[di + 4] = a
					end
				end
			end
		end
	end
	return M.encode_png(uw, uh, up), uw, uh
end

-- Two-level cache: PNG bytes (global) + blob_id (per pane).
local png_cache = {}
local png_cache_count = 0
local PNG_CACHE_MAX = 512

function M.get_bee_png(name, art_state, frame, scale)
	local s = floor(tonumber(scale) or 1)
	if s < 1 then s = 1 end
	if s > 3 then s = 3 end
	local f = (art_state == "working" or art_state == "needs_you") and ((tonumber(frame) or 0) % 2) or 0
	local key = tostring(name) .. "\0" .. tostring(art_state) .. "\0" .. tostring(f) .. "\0" .. tostring(s)
	local hit = png_cache[key]
	if hit then
		return hit, W * s, H * s
	end
	if png_cache_count >= PNG_CACHE_MAX then
		png_cache = {}
		png_cache_count = 0
	end
	local bytes = M.render_bee_png(name, art_state, f, s)
	png_cache[key] = bytes
	png_cache_count = png_cache_count + 1
	return bytes, W * s, H * s
end

-- Returns cached cx:blob id in O(1) for the given block state (bounded to prevent blob accumulation).
local BEE_BLOB_MAX = 192

function M.get_bee_blob(bstate, cx, name, art_state, frame, scale)
	if not cx or not cx.blob then
		return nil, W, H
	end
	local s = floor(tonumber(scale) or 1)
	if s < 1 then s = 1 end
	if s > 3 then s = 3 end
	local f = (art_state == "working" or art_state == "needs_you") and ((tonumber(frame) or 0) % 2) or 0
	local key = tostring(name) .. "\0" .. tostring(art_state) .. "\0" .. tostring(f) .. "\0" .. tostring(s)
	bstate.bee_blobs = bstate.bee_blobs or {}
	local blob = bstate.bee_blobs[key]
	if blob then
		return blob, W * s, H * s
	end
	if (bstate.bee_blobs_count or 0) >= BEE_BLOB_MAX then
		bstate.bee_blobs = {}
		bstate.bee_blobs_count = 0
	end
	local bytes = M.get_bee_png(name, art_state, f, s)
	local ok, id = pcall(function()
		return cx:blob(bytes, "image/png")
	end)
	if ok and id then
		bstate.bee_blobs[key] = id
		bstate.bee_blobs_count = (bstate.bee_blobs_count or 0) + 1
		return id, W * s, H * s
	end
	return nil, W * s, H * s
end

M.BASE_W = W
M.BASE_H = H

return M
