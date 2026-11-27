-- Step 4: an endless city. No tower is stored anywhere.

local p = plugin.register({
	name = "Mini Gibson",
	type = "visualizer",
	version = "0.1.0",
	description = "A small flight through the Gibson",
})

local floor, abs, max, min, sin = math.floor, math.abs, math.max, math.min, math.sin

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

-- Camera -----------------------------------------------------------------

local NEAR = 0.12 -- nothing closer than this is drawn
local EYE = 0.9 -- height of the camera
local SPEED = 0.15 -- distance per frame

local ez, focal -- camera position along the street, focal length in dots

-- From the world to the screen. z is the distance from the camera.
local function project(x, y, z)
	return w / 2 + focal * x / z, h / 2 - focal * (y - EYE) / z
end

-- Narrows the part t0..t1 of a line to one side of an edge. d is how far the
-- line moves towards the edge, q how far away the edge is at its start.
local function clip(d, q, t0, t1)
	if d < 0 then
		return max(t0, q / d), t1
	elseif d > 0 then
		return t0, min(t1, q / d)
	end
	return t0, q < 0 and -1 or t1
end

local function line(x0, y0, z0, x1, y1, z1)
	z0, z1 = z0 - ez, z1 - ez
	if z0 > z1 then
		x0, y0, z0, x1, y1, z1 = x1, y1, z1, x0, y0, z0
	end
	if z1 < NEAR then
		return -- behind the camera
	elseif z0 < NEAR then
		local t = (NEAR - z0) / (z1 - z0)
		x0, y0, z0 = x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, NEAR
	end
	local ax, ay = project(x0, y0, z0)
	local bx, by = project(x1, y1, z1)
	local dx, dy = bx - ax, by - ay
	local t0, t1 = clip(-dx, ax, 0, 1) -- left
	t0, t1 = clip(dx, w - 1 - ax, t0, t1) -- right
	t0, t1 = clip(-dy, ay, t0, t1) -- top
	t0, t1 = clip(dy, h - 1 - ay, t0, t1) -- bottom
	if t0 > t1 then
		return -- outside of the panel
	end
	ax, ay, dx, dy = ax + dx * t0, ay + dy * t0, dx * (t1 - t0), dy * (t1 - t0)
	local steps = floor(max(abs(dx), abs(dy))) + 1
	for i = 0, steps do
		set(floor(ax + dx * i / steps), floor(ay + dy * i / steps))
	end
end

-- City -------------------------------------------------------------------

local BLOCK = 2.9 -- from one tower to the next
local HALF = 0.5 -- half the width of a tower
local VIEW = 16 -- how far we can see

local function ground()
	local step = BLOCK / 2
	for k = -6, 6 do
		line(k * step, 0, ez, k * step, 0, ez + VIEW / 2)
	end
	local first = floor(ez / step)
	for k = first, first + 6 do
		line(-6 * step, 0, k * step, 6 * step, 0, k * step)
	end
end

local TALL = 2.5 -- height of a middling tower

-- Stable pseudo-random number in [0, 1) for item i. slot selects the stream.
local function hash(i, slot)
	local x = sin(i * 12.9898 + slot * 78.233) * 43758.5453
	return x - floor(x)
end

-- The front of a box and the side that faces the street.
local function box(x, z, tall)
	local near, far = z - HALF, z + HALF
	local left, right = x - HALF, x + HALF
	local inner = x < 0 and right or left
	line(left, 0, near, right, 0, near)
	line(left, tall, near, right, tall, near)
	line(left, 0, near, left, tall, near)
	line(right, 0, near, right, tall, near)
	line(inner, 0, near, inner, 0, far)
	line(inner, tall, near, inner, tall, far)
	line(inner, 0, far, inner, tall, far)
end

-- The tower of lot (i, j). Lots 0 and -1 are next to the street.
local function tower(i, j)
	local x, z = (i + 0.5) * BLOCK, j * BLOCK
	local dist = z - ez
	if dist < -HALF or dist > VIEW then
		return
	end
	local id = i * 127.1 + j * 311.7
	if hash(id, 1) < 0.1 then
		return -- an empty lot
	end
	box(x, z, TALL * (0.7 + 0.9 * hash(id, 2)))
end

-- Plugin -----------------------------------------------------------------

function p:render(_, frame, new_rows, new_cols)
	clear(new_rows, new_cols)
	ez = frame * SPEED
	focal = max(0.3 * w, min(0.6 * w, 1.4 * h))
	ground()
	local here = floor(ez / BLOCK)
	for j = here + 6, here, -1 do
		for i = -4, 3 do
			tower(i, j)
		end
	end
	return encode()
end
