--!nonstrict
-- UTF-8 <-> UTF-16 helpers for Tern native editor `edit` events.

local M = {}

local function units_of(lead: number): number
	return lead >= 0xF0 and 2 or 1
end

local function bytes_of(lead: number): number
	if lead < 0x80 then
		return 1
	elseif lead < 0xC0 then
		return 1
	elseif lead < 0xE0 then
		return 2
	elseif lead < 0xF0 then
		return 3
	elseif lead < 0xF8 then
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

function M.splice(text: string, from_u16: number, to_u16: number, insert: string): string
	local start_b = M.byte_at(text, from_u16)
	local end_b = M.byte_at(text, to_u16)
	return text:sub(1, start_b - 1) .. insert .. text:sub(end_b)
end

return M
