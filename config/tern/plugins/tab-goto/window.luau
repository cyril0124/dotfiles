--!strict

type TabRow = {
	tab_id: number,
	session_id: number,
	session_name: string,
	title: string,
	pane_id: number,
	panes: number,
	status: string,
	focused: boolean,
}

type PickResult = {
	cancelled: boolean?,
	session_id: number?,
	tab_id: number?,
	pane_id: number?,
}

local current_tab_id: number? = nil
local active_picker_pane: number? = nil
local token_seq = 0

local STATUS_PRIORITY: { [string]: number } = {
	waiting_input = 4,
	working = 3,
	idle = 2,
	exited = 1,
}

local function last_tab_key(cx: WindowCx): string
	return "last_tab:" .. cx:window_key()
end

local function next_token(cx: WindowCx): string
	token_seq += 1
	return cx:window_key() .. ":" .. tostring(math.floor(tern.now())) .. ":" .. tostring(token_seq)
end

local function tab_display_title(tab: TabInfo): string
	if tab.name ~= nil and tab.name ~= "" then
		return tab.name
	end
	if tab.title ~= "" then
		return tab.title
	end
	if tab.program ~= "" then
		return tab.program
	end
	return "Tab " .. tostring(tab.position)
end

local function build_snapshot(cx: WindowCx): { rows: { TabRow }, last_tab: number? }
	local sessions = cx.sessions:list()
	local session_names: { [number]: string } = {}
	local session_order: { [number]: number } = {}
	for i, s in sessions do
		session_names[s.id] = s.name
		session_order[s.id] = i
	end

	local pane_to_tab: { [number]: number } = {}
	for _, p in cx.session:panes() do
		if p.tab ~= nil then
			pane_to_tab[p.pane] = p.tab
		end
	end

	local tab_status: { [number]: string } = {}
	for _, agent in cx.agents:list() do
		local tid = pane_to_tab[agent.pane]
		if tid ~= nil then
			local prev = tab_status[tid]
			local prev_prio = if prev ~= nil then (STATUS_PRIORITY[prev] or 0) else 0
			local next_prio = STATUS_PRIORITY[agent.state] or 0
			if next_prio > prev_prio then
				tab_status[tid] = agent.state
			end
		end
	end

	local focused_pane = cx.session:focused()
	local focused_tab = if focused_pane ~= nil then cx.session:tab_of(focused_pane) else nil

	local tabs = cx.session:tabs()
	table.sort(tabs, function(a: TabInfo, b: TabInfo): boolean
		local oa = session_order[a.session] or math.huge
		local ob = session_order[b.session] or math.huge
		if oa ~= ob then
			return oa < ob
		end
		return a.position < b.position
	end)

	local rows: { TabRow } = {}
	for _, tab in tabs do
		table.insert(rows, {
			tab_id = tab.id,
			session_id = tab.session,
			session_name = session_names[tab.session] or ("Session " .. tostring(tab.session)),
			title = tab_display_title(tab),
			pane_id = tab.pane,
			panes = tab.panes,
			status = tab_status[tab.id] or "",
			focused = focused_tab == tab.id,
		})
	end

	local saved_last = tern.kv.get(last_tab_key(cx))
	local last_tab: number? = if type(saved_last) == "number" then saved_last else nil

	return {
		rows = rows,
		last_tab = last_tab,
	}
end

local function apply_pick(pick: PickResult, picker_pane: number, cx: WindowCx)
	if active_picker_pane == picker_pane then
		active_picker_pane = nil
	end
	if cx.session:pane(picker_pane) ~= nil then
		cx.layout:close(picker_pane)
	end
	if pick.cancelled then
		return
	end
	local cur = cx.sessions:current()
	if pick.session_id ~= nil and pick.session_id ~= cur.id then
		pcall(function()
			cx.sessions:switch(pick.session_id)
		end)
	end
	if pick.pane_id ~= nil then
		cx.layout:focus(pick.pane_id)
	end
end

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	if active_picker_pane ~= nil and ev.pane == active_picker_pane then
		return
	end
	if current_tab_id ~= nil and current_tab_id ~= ev.tab then
		tern.kv.set(last_tab_key(cx), current_tab_id)
	end
	current_tab_id = ev.tab
end)

tern.on("pane_closed", function(ev: PaneLifecycleEvent, _cx: WindowCx)
	if active_picker_pane ~= nil and ev.pane == active_picker_pane then
		active_picker_pane = nil
	end
end)

tern.command({
	id = "open",
	title = "Tab Goto",
	description = "Open floating tab picker across sessions.",
	icon = "list",
	run = function(cx: WindowCx)
		if active_picker_pane ~= nil then
			if cx.session:pane(active_picker_pane) ~= nil then
				cx.layout:close(active_picker_pane)
				active_picker_pane = nil
				return
			end
			active_picker_pane = nil
		end

		local owner = cx.session:focused()
		local host_id = cx.hosts:current().id
		local token = next_token(cx)
		local encoded = tern.json.encode(build_snapshot(cx))

		local pane = cx:new_block("tab-goto.picker", { token, encoded }, "beside")
		if pane == nil then
			cx:toast("error", "Tab Goto", "tab-goto.picker block unavailable on current host")
			return
		end
		active_picker_pane = pane
		cx.layout:float(pane, owner, "tr", { focus = true, size = { 0.72, 0.75 } })

		cx.hosts:send(host_id, { op = "wait_result", token = token }, { timeout_ms = 600000 })
			:next(function(answer: any, _err: string?, fresh_cx: WindowCx?)
				if fresh_cx == nil or type(answer) ~= "table" then
					return
				end
				apply_pick(answer, pane, fresh_cx)
			end)
	end,
})
