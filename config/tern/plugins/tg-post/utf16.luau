--!nonstrict
-- UTF-8 <-> UTF-16 helpers for Tern editor offsets and Telegram rich_size budget.

local M = {}

local function units_of(lead: number): number
	if lead >= 0xF0 then
		return 2
	end
	return 1
end

local function bytes_of(lead: number): number
	if lead < 0x80 then
		return 1
	end
	if lead < 0xC0 then
		return 1
	end
	if lead < 0xE0 then
		return 2
	end
	if lead < 0xF0 then
		return 3
	end
	if lead < 0xF8 then
		return 4
	end
	return 1
end

function M.len(text: string): number
	local index, size, units = 1, #text, 0
	while index <= size do
		local lead = string.byte(text, index)
		units += units_of(lead)
		index += bytes_of(lead)
	end
	return units
end

function M.byte_at(text: string, offset: number): number
	if offset <= 0 then
		return 1
	end
	local index, size, units = 1, #text, 0
	while index <= size do
		if units >= offset then
			return index
		end
		local lead = string.byte(text, index)
		units += units_of(lead)
		index += bytes_of(lead)
	end
	return size + 1
end

function M.offset_of_byte(text: string, byte_pos: number): number
	if byte_pos <= 1 then
		return 0
	end
	local index, size, units = 1, #text, 0
	while index < byte_pos and index <= size do
		local lead = string.byte(text, index)
		units += units_of(lead)
		index += bytes_of(lead)
	end
	return units
end

function M.splice(text: string, from: number, to: number, insert: string): string
	local first = M.byte_at(text, from)
	local last = M.byte_at(text, to)
	if last < first then
		first, last = last, first
	end
	return text:sub(1, first - 1) .. insert .. text:sub(last)
end

return M
