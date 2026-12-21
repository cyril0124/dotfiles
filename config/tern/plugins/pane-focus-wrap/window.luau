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

local function overlap_len(a0: number, a1: number, b0: number, b1: number): number
	return math.min(a1, b1) - math.max(a0, b0)
end

local function ranges_overlap(a0: number, a1: number, b0: number, b1: number): boolean
	return overlap_len(a0, a1, b0, b1) > EPS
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

local function find_focused_and_rects(layout: TabLayout, focused_id: number): (Rect?, { Rect })
	local rects: { Rect } = {}
	collect_rects(layout.root, 0, 0, 1, 1, rects)
	if #rects < 2 then
		return nil, rects
	end
	for _, r in rects do
		if r.pane == focused_id then
			return r, rects
		end
	end
	return nil, rects
end

local function find_wrap_target(
	layout: TabLayout,
	focused_id: number,
	dir: Direction,
	allow_cross_axis: boolean?
): number?
	local focused, rects = find_focused_and_rects(layout, focused_id)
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

	if allow_cross_axis == false then
		return best_primary
	end
	return best_primary or best_fallback
end

local function find_direct_neighbor(layout: TabLayout, focused_id: number, dir: Direction): number?
	local focused, rects = find_focused_and_rects(layout, focused_id)
	if focused == nil then
		return nil
	end

	local best_pane: number? = nil
	local best_dist = math.huge
	local best_overlap = -1

	for _, r in rects do
		if r.pane ~= focused_id then
			local dist: number? = nil
			local ov = 0
			if dir == "left" and r.x + r.w <= focused.x + EPS then
				ov = overlap_len(r.y, r.y + r.h, focused.y, focused.y + focused.h)
				if ov > EPS then
					dist = focused.x - (r.x + r.w)
				end
			elseif dir == "right" and r.x >= focused.x + focused.w - EPS then
				ov = overlap_len(r.y, r.y + r.h, focused.y, focused.y + focused.h)
				if ov > EPS then
					dist = r.x - (focused.x + focused.w)
				end
			elseif dir == "up" and r.y + r.h <= focused.y + EPS then
				ov = overlap_len(r.x, r.x + r.w, focused.x, focused.x + focused.w)
				if ov > EPS then
					dist = focused.y - (r.y + r.h)
				end
			elseif dir == "down" and r.y >= focused.y + focused.h - EPS then
				ov = overlap_len(r.x, r.x + r.w, focused.x, focused.x + focused.w)
				if ov > EPS then
					dist = r.y - (focused.y + focused.h)
				end
			end

			if dist ~= nil then
				if dist < best_dist - EPS or (math.abs(dist - best_dist) <= EPS and ov > best_overlap) then
					best_dist = dist
					best_overlap = ov
					best_pane = r.pane
				end
			end
		end
	end

	return best_pane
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

	-- Fallback wrap when focus_edge is not set to "Wrap" in user settings.
	if cx.session:focused() == focused and layout ~= nil then
		local target = find_wrap_target(layout, focused, dir)
		if target ~= nil and target ~= focused then
			cx.layout:focus(target)
		end
	end
end

local function swap_direction(cx: WindowCx, dir: Direction)
	local focused = cx.session:focused()
	if focused == nil then
		return
	end
	local tab = cx.session:tab_of(focused)
	if tab == nil then
		return
	end
	local layout = cx.session:layout(tab)
	if layout == nil then
		return
	end
	if layout.zoomed then
		cx:command("zoom")
	end

	local target = find_direct_neighbor(layout, focused, dir) or find_wrap_target(layout, focused, dir, false)
	if target ~= nil and target ~= focused then
		cx.layout:move(focused, target, "swap", { focus = true })
	end
end

local dirs: { { id: Direction, focus_title: string, swap_title: string } } = {
	{ id = "left", focus_title = "Focus Pane Left (Wrap)", swap_title = "Swap Pane Left" },
	{ id = "down", focus_title = "Focus Pane Down (Wrap)", swap_title = "Swap Pane Down" },
	{ id = "up", focus_title = "Focus Pane Up (Wrap)", swap_title = "Swap Pane Up" },
	{ id = "right", focus_title = "Focus Pane Right (Wrap)", swap_title = "Swap Pane Right" },
}

for _, spec in dirs do
	tern.command({
		id = spec.id,
		title = spec.focus_title,
		description = "Unzoom if needed and focus pane in direction, wrapping across edges.",
		icon = "grid",
		run = function(cx: WindowCx)
			focus_direction(cx, spec.id)
		end,
	})

	tern.command({
		id = "swap-" .. spec.id,
		title = spec.swap_title,
		description = "Unzoom if needed and swap focused pane with neighbor in direction.",
		icon = "grid",
		run = function(cx: WindowCx)
			swap_direction(cx, spec.id)
		end,
	})
end
