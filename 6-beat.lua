-- Step 6: the city hears the kick, and every tower follows one band.

local p = plugin.register({
	name = "Mini Gibson",
	type = "visualizer",
	version = "0.1.0",
	description = "A small flight through the Gibson",
})

local floor, abs, max, min, sin = math.floor, math.abs, math.max, math.min, math.sin

-- Colors -----------------------------------------------------------------

local BACK = { 15, 19, 32 } -- background of the terminal, put yours here
local FLOOR, TOWER, PANE = { 143, 128, 220 }, { 159, 240, 207 }, { 118, 196, 164 }
local LIGHT = { 223, 124, 206 }

-- Escape sequence for a color, mixed from the background. kind is 38 for the
-- foreground and 48 for the background of a cell.
local function shade(kind, color, share)
	local c = {}
	for i = 1, 3 do
		c[i] = floor(BACK[i] + (color[i] - BACK[i]) * share + 0.5)
	end
	return string.format("\27[%d;2;%d;%d;%dm", kind, c[1], c[2], c[3])
end

-- Tier 1 is the ground, 2 to 5 are towers from far to near, 6 is a tower lit
-- by a kick. A cell gets the color of the highest tier drawn into it.
local GRID, FAR, LIT = 1, 2, 6
local COLOR = { shade(38, FLOOR, 0.6), [LIT] = shade(38, LIGHT, 1) }
for i, share in ipairs({ 0.22, 0.42, 0.68, 1 }) do
	COLOR[FAR + i - 1] = shade(38, TOWER, share)
end

-- The glass, from none to dense.
local LEVELS = 16
local GLASS = { [0] = "\27[49m" }
for level = 1, LEVELS do
	GLASS[level] = shade(48, PANE, 0.5 * level / LEVELS)
end

-- Canvas -----------------------------------------------------------------

-- Bit of each dot in a cell, row by row.
local DOT = { 1, 8, 2, 16, 4, 32, 64, 128 }

-- The 256 Braille characters in UTF-8, by their dots.
local GLYPH = {}
for mask = 0, 255 do
	GLYPH[mask] = string.char(0xE2, 0xA0 + floor(mask / 64), 0x80 + mask % 64)
end

local cols, rows, w, h -- size in cells and in dots
local dots, tiers, haze, out = {}, {}, {}, {}

local function clear(new_rows, new_cols)
	rows, cols = new_rows, new_cols
	w, h = cols * 2, rows * 4
	for c = 1, rows * cols do
		dots[c], tiers[c], haze[c] = 0, 0, 0
	end
end

local function set(x, y, tier)
	if x < 0 or x >= w or y < 0 or y >= h then
		return
	end
	local c = floor(y / 4) * cols + floor(x / 2) + 1
	local bit = DOT[y % 4 * 2 + x % 2 + 1]
	if dots[c] % (2 * bit) < bit then
		dots[c] = dots[c] + bit
	end
	tiers[c] = max(tiers[c], tier)
end

local function encode()
	local lines = {}
	for row = 0, rows - 1 do
		local n, tier, glass = 0, 0, 0
		for col = 1, cols do
			local c = row * cols + col
			local level = floor(min(1, haze[c]) * LEVELS + 0.5)
			if level ~= glass then
				glass, n = level, n + 1
				out[n] = GLASS[level]
			end
			if tiers[c] ~= 0 and tiers[c] ~= tier then
				tier, n = tiers[c], n + 1
				out[n] = COLOR[tier]
			end
			n = n + 1
			out[n] = GLYPH[dots[c]]
		end
		lines[row + 1] = table.concat(out, "", 1, n) .. "\27[0m"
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

local function line(x0, y0, z0, x1, y1, z1, tier)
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
		set(floor(ax + dx * i / steps), floor(ay + dy * i / steps), tier)
	end
end

-- Tints the cells behind a wall from (x0, z0) to (x1, z1).
local function pane(x0, z0, x1, z1, tall, amount)
	z0, z1 = z0 - ez, z1 - ez
	if z1 < NEAR then
		return
	elseif z0 < NEAR then
		x0, z0 = x0 + (x1 - x0) * (NEAR - z0) / (z1 - z0), NEAR
	end
	local ax, atop = project(x0, tall, z0)
	local bx, btop = project(x1, tall, z1)
	local _, afoot = project(x0, 0, z0)
	local _, bfoot = project(x1, 0, z1)
	if ax > bx then
		ax, atop, afoot, bx, btop, bfoot = bx, btop, bfoot, ax, atop, afoot
	end
	for col = max(0, floor(ax / 2 + 0.5)), min(cols - 1, floor(bx / 2 - 0.5)) do
		local t = (col * 2 + 1 - ax) / (bx - ax)
		local top, foot = atop + (btop - atop) * t, afoot + (bfoot - afoot) * t
		for row = max(0, floor(top / 4 + 0.5)), min(rows - 1, floor(foot / 4 - 0.5)) do
			local c = row * cols + col + 1
			haze[c] = haze[c] + amount
		end
	end
end

-- Music ------------------------------------------------------------------

local GAP = 5 -- least number of frames between two kicks

local level = {} -- the bands of this frame
local mean, dev = 0.03, 0.02 -- the usual rise and how much it varies
local since = GAP -- frames since the last kick
local thump = 0 -- 1 on a kick, then fades
local heard -- frame that was last listened to

-- A kick is a sudden rise of the three lowest bands.
local function listen(bands, frame)
	if frame == heard then
		return
	end
	heard = frame
	local rise = 0
	for i = 1, 10 do
		if i <= 3 and level[i] then
			rise = rise + max(0, bands[i] - level[i])
		end
		level[i] = bands[i]
	end
	thump = thump * 0.67
	since = since + 1
	if rise > max(mean + 2 * dev, 0.05) and since >= GAP then
		thump, since = 1, 0
	end
	mean = mean * 0.92 + rise * 0.08
	dev = dev * 0.92 + abs(rise - mean) * 0.08
end

-- City -------------------------------------------------------------------

local BLOCK = 2.9 -- from one tower to the next
local HALF = 0.5 -- half the width of a tower
local VIEW = 16 -- how far we can see

local function ground()
	local step = BLOCK / 2
	for k = -6, 6 do
		line(k * step, 0, ez, k * step, 0, ez + VIEW / 2, GRID)
	end
	local first = floor(ez / step)
	for k = first, first + 6 do
		line(-6 * step, 0, k * step, 6 * step, 0, k * step, GRID)
	end
end

local TALL = 2.5 -- height of a middling tower

-- Stable pseudo-random number in [0, 1) for item i. slot selects the stream.
local function hash(i, slot)
	local x = sin(i * 12.9898 + slot * 78.233) * 43758.5453
	return x - floor(x)
end

-- The front of a box and the side that faces the street.
local function box(x, z, tall, tier, glass)
	local near, far = z - HALF, z + HALF
	local left, right = x - HALF, x + HALF
	local inner = x < 0 and right or left
	line(left, 0, near, right, 0, near, tier)
	line(left, tall, near, right, tall, near, tier)
	line(left, 0, near, left, tall, near, tier)
	line(right, 0, near, right, tall, near, tier)
	line(inner, 0, near, inner, 0, far, tier)
	line(inner, tall, near, inner, tall, far, tier)
	line(inner, 0, far, inner, tall, far, tier)
	pane(left, near, right, near, tall, glass)
	pane(inner, near, inner, far, tall, 0.6 * glass)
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
	local fog = 1 - max(0, dist) / VIEW -- 1 at the camera, 0 at the far end
	local band = level[1 + floor(hash(id, 3) * 10)]
	local tall = TALL * (0.7 + 0.9 * hash(id, 2)) * (1 + 0.25 * band + 0.1 * thump)
	local tier = FAR + min(3, floor(fog * 4))
	if fog > 0.5 and thump > 0.6 then
		tier = LIT
	end
	box(x, z, tall, tier, fog * (0.25 + 0.35 * band + 0.35 * thump))
end

-- Plugin -----------------------------------------------------------------

function p:render(bands, frame, new_rows, new_cols)
	clear(new_rows, new_cols)
	listen(bands, frame)
	ez = frame * SPEED
	focal = max(0.3 * w, min(0.6 * w, 1.4 * h)) * (1 + 0.06 * thump)
	ground()
	local here = floor(ez / BLOCK)
	for j = here + 6, here, -1 do
		for i = -4, 3 do
			tower(i, j)
		end
	end
	return encode()
end
