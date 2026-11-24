-- Step 1: ten bands, one row each.

local p = plugin.register({
	name = "Mini Gibson",
	type = "visualizer",
	version = "0.1.0",
	description = "A small flight through the Gibson",
})

function p:render(bands, frame, rows, cols)
	local lines = {}
	for row = 1, rows do
		local band = bands[(row - 1) % 10 + 1]
		lines[row] = string.rep("#", math.floor(band * cols))
	end
	return table.concat(lines, "\n")
end
