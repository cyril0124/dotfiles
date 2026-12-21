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

local MOUNT_ID = "picker"
local current_tab_id: number? = nil
local is_open = false

local STATUS_PRIORITY: { [string]: number } = {
	waiting_input = 4,
	working = 3,
	idle = 2,
	exited = 1,
}

local function last_tab_key(cx: WindowCx): string
	return "last_tab:" .. cx:window_key()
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

local function close_picker()
	is_open = false
	tern.ui.unmount(MOUNT_ID)
end

tern.on("focus", function(ev: FocusEvent, cx: WindowCx)
	if current_tab_id ~= nil and current_tab_id ~= ev.tab then
		tern.kv.set(last_tab_key(cx), current_tab_id)
	end
	current_tab_id = ev.tab
end)

tern.command({
	id = "open",
	title = "Tab Goto",
	description = "Open modal tab picker across sessions.",
	icon = "list",
	run = function(cx: WindowCx)
		if is_open then
			close_picker()
			return
		end

		is_open = true
		tern.ui.mount(MOUNT_ID, {
			ui = "main",
			slot = "overlay.modal",
			model = build_snapshot(cx),
			event = function(ev: { key: string, ev: string, value: string, [string]: any }, fresh_cx: WindowCx)
				if ev.ev == "cancel" then
					close_picker()
					return
				end
				if ev.ev == "pick" then
					close_picker()
					local sid_s, pid_s = string.match(ev.value, "^(%-?%d+):(%-?%d+)$")
					local sid = if sid_s ~= nil then tonumber(sid_s) else nil
					local pid = if pid_s ~= nil then tonumber(pid_s) else nil
					if sid ~= nil and sid ~= fresh_cx.sessions:current().id then
						pcall(function()
							fresh_cx.sessions:switch(sid)
						end)
					end
					if pid ~= nil then
						fresh_cx.layout:focus(pid)
					end
				end
			end,
			closed = function(_reason: "dismissed" | "detached" | "failed", _err: string?, _fresh_cx: WindowCx)
				is_open = false
			end,
		})
	end,
})
