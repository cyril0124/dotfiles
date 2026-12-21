--!strict

type Rect = {
	pane: number,
	x: number,
	y: number,
	w: number,
	h: number,
}

type Direction = "left" | "right" | "up" | "down"

local EPS = 1e-6

local function collect_rects(node: TabTree, x: number, y: number, w: number, h: number, out: { Rect })
	if node.pane ~= nil then
		table.insert(out, { pane = node.pane, x = x, y = y, w = w, h = h })
		return
	end
	local first = node[1]
	local second = node[2]
	if first == nil or second == nil then
		return
	end
	local ratio = node.ratio or 0.5
	if node.split == "down" then
		local h1 = h * ratio
		collect_rects(first, x, y, w, h1, out)
		collect_rects(second, x, y + h1, w, h - h1, out)
	else
		local w1 = w * ratio
		collect_rects(first, x, y, w1, h, out)
		collect_rects(second, x + w1, y, w - w1, h, out)
	end
end

local function ranges_overlap(a0: number, a1: number, b0: number, b1: number): boolean
	return math.min(a1, b1) - math.max(a0, b0) > EPS
end

local function wrap_key(rect: Rect, dir: Direction): number
	if dir == "left" then
		return -(rect.x + rect.w)
	elseif dir == "right" then
		return rect.x
	elseif dir == "up" then
		return -(rect.y + rect.h)
	else
		return rect.y
	end
end

local function find_wrap_target(layout: TabLayout, focused_id: number, dir: Direction): number?
	local rects: { Rect } = {}
	collect_rects(layout.root, 0, 0, 1, 1, rects)
	if #rects < 2 then
		return nil
	end

	local focused: Rect? = nil
	for _, r in rects do
		if r.pane == focused_id then
			focused = r
			break
		end
	end
	if focused == nil then
		return nil
	end

	local horizontal = dir == "left" or dir == "right"
	local best_primary: number? = nil
	local best_primary_key = math.huge
	local best_fallback: number? = nil
	local best_fallback_key = math.huge

	for _, r in rects do
		if r.pane ~= focused_id then
			local key = wrap_key(r, dir)
			local overlap = if horizontal
				then ranges_overlap(r.y, r.y + r.h, focused.y, focused.y + focused.h)
				else ranges_overlap(r.x, r.x + r.w, focused.x, focused.x + focused.w)
			if overlap and key < best_primary_key then
				best_primary_key = key
				best_primary = r.pane
			end
			if key < best_fallback_key then
				best_fallback_key = key
				best_fallback = r.pane
			end
		end
	end

	return best_primary or best_fallback
end

local function focus_direction(cx: WindowCx, dir: Direction)
	local focused = cx.session:focused()
	if focused == nil then
		return
	end
	local tab = cx.session:tab_of(focused)
	if tab == nil then
		return
	end
	local layout = cx.session:layout(tab)
	if layout ~= nil and layout.zoomed then
		cx:command("zoom")
	end

	cx:action("focus_pane:" .. dir)

	-- Fallback wrap when focus_edge is not set to "wrap" in user settings.
	if cx.session:focused() == focused and layout ~= nil then
		local target = find_wrap_target(layout, focused, dir)
		if target ~= nil and target ~= focused then
			cx.layout:focus(target)
		end
	end
end

local dirs: { { id: Direction, title: string } } = {
	{ id = "left", title = "Focus Pane Left (Wrap)" },
	{ id = "down", title = "Focus Pane Down (Wrap)" },
	{ id = "up", title = "Focus Pane Up (Wrap)" },
	{ id = "right", title = "Focus Pane Right (Wrap)" },
}

for _, spec in dirs do
	tern.command({
		id = spec.id,
		title = spec.title,
		description = "Unzoom if needed and focus pane in direction, wrapping across edges.",
		icon = "grid",
		run = function(cx: WindowCx)
			focus_direction(cx, spec.id)
		end,
	})
end
