-- Step 2: a canvas of Braille dots, two across and four down in each cell.

local p = plugin.register({
	name = "Mini Gibson",
	type = "visualizer",
	version = "0.1.0",
	description = "A small flight through the Gibson",
})

local floor, sin = math.floor, math.sin

-- Canvas -----------------------------------------------------------------

-- Bit of each dot in a cell, row by row.
local DOT = { 1, 8, 2, 16, 4, 32, 64, 128 }

-- The 256 Braille characters in UTF-8, by their dots.
local GLYPH = {}
for mask = 0, 255 do
	GLYPH[mask] = string.char(0xE2, 0xA0 + floor(mask / 64), 0x80 + mask % 64)
end

local cols, rows, w, h -- size in cells and in dots
local dots, out = {}, {}

local function clear(new_rows, new_cols)
	rows, cols = new_rows, new_cols
	w, h = cols * 2, rows * 4
	for c = 1, rows * cols do
		dots[c] = 0
	end
end

local function set(x, y)
	if x < 0 or x >= w or y < 0 or y >= h then
		return
	end
	local c = floor(y / 4) * cols + floor(x / 2) + 1
	local bit = DOT[y % 4 * 2 + x % 2 + 1]
	if dots[c] % (2 * bit) < bit then
		dots[c] = dots[c] + bit
	end
end

local function encode()
	local lines = {}
	for row = 0, rows - 1 do
		for col = 1, cols do
			out[col] = GLYPH[dots[row * cols + col]]
		end
		lines[row + 1] = table.concat(out, "", 1, cols)
	end
	return table.concat(lines, "\n")
end

-- Plugin -----------------------------------------------------------------

function p:render(bands, frame, new_rows, new_cols)
	clear(new_rows, new_cols)
	for x = 0, w - 1 do
		local band = bands[floor(x / w * 10) + 1]
		local y = h / 2 + sin(x * 0.1 + frame * 0.2) * band * h / 2
		set(x, floor(y))
	end
	return encode()
end
