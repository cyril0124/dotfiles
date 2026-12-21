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

type Snapshot = {
	rows: { TabRow },
	last_tab: number?,
}

type VisibleEntry = {
	kind: "group" | "tab",
	session_id: number,
	session_name: string,
	row: TabRow?,
	shortcut: string?,
	tab_count: number?,
}

type PickerState = {
	token: string,
	rows: { TabRow },
	last_tab: number?,
	cursor: number,
	filter_on: boolean,
	query_mode: boolean,
	query: string,
	pending_g: boolean,
	collapsed: { [number]: boolean },
	settled: boolean,
}

local SHORTCUTS = "1234567890abcde"
local MAX_RESULTS = 32

local waiters: { [string]: HostMessage } = {}
local results: { [string]: any } = {}
local result_order: { string } = {}

local function deliver(token: string, payload: any)
	local waiter = waiters[token]
	if waiter ~= nil then
		waiters[token] = nil
		waiter:reply(payload)
		return
	end
	if results[token] == nil then
		table.insert(result_order, token)
		while #result_order > MAX_RESULTS do
			local oldest = table.remove(result_order, 1)
			if oldest ~= nil then
				results[oldest] = nil
			end
		end
	end
	results[token] = payload
end

tern.on("message", function(ev: HostMessage, _cx: EffectCx): any
	local data = ev.data
	if type(data) ~= "table" or type(data.token) ~= "string" then
		return { ok = false }
	end
	local token: string = data.token
	if data.op == "wait_result" then
		local ready = results[token]
		if ready ~= nil then
			results[token] = nil
			return ready
		end
		waiters[token] = ev
		return nil
	end
	return { ok = false }
end)

local function status_tone(status: string): string?
	if status == "working" then
		return "warning"
	elseif status == "waiting_input" then
		return "error"
	elseif status == "idle" then
		return "success"
	elseif status == "exited" then
		return "muted"
	end
	return nil
end

local function status_label(status: string): string
	if status == "working" then
		return "WORKING"
	elseif status == "waiting_input" then
		return "WAITING"
	elseif status == "idle" then
		return "IDLE"
	elseif status == "exited" then
		return "EXITED"
	end
	return ""
end

local function is_interesting(status: string): boolean
	return status == "working" or status == "waiting_input"
end

local function build_visible(state: PickerState): { VisibleEntry }
	local q = string.lower(state.query)
	local groups_order: { number } = {}
	local groups_name: { [number]: string } = {}
	local groups_rows: { [number]: { TabRow } } = {}

	for _, row in state.rows do
		local pass = true
		if state.filter_on and not is_interesting(row.status) then
			pass = false
		end
		if pass and q ~= "" then
			local hay = string.lower(row.session_name .. " " .. row.title .. " " .. row.status)
			if string.find(hay, q, 1, true) == nil then
				pass = false
			end
		end
		if pass then
			if groups_rows[row.session_id] == nil then
				table.insert(groups_order, row.session_id)
				groups_name[row.session_id] = row.session_name
				groups_rows[row.session_id] = {}
			end
			table.insert(groups_rows[row.session_id], row)
		end
	end

	local entries: { VisibleEntry } = {}
	local shortcut_idx = 0
	for _, sid in groups_order do
		local rows = groups_rows[sid]
		local sname = groups_name[sid]
		table.insert(entries, {
			kind = "group",
			session_id = sid,
			session_name = sname,
			tab_count = #rows,
		})
		if not state.collapsed[sid] then
			for _, row in rows do
				shortcut_idx += 1
				local key_hint: string? = nil
				if shortcut_idx <= #SHORTCUTS then
					key_hint = string.sub(SHORTCUTS, shortcut_idx, shortcut_idx)
				end
				table.insert(entries, {
					kind = "tab",
					session_id = sid,
					session_name = sname,
					row = row,
					shortcut = key_hint,
				})
			end
		end
	end

	return entries
end

local function clamp_cursor(state: PickerState, entries: { VisibleEntry })
	if #entries == 0 then
		state.cursor = 0
		return
	end
	if state.cursor < 1 then
		state.cursor = 1
	elseif state.cursor > #entries then
		state.cursor = #entries
	end
end

local function commit_row(state: PickerState, row: TabRow, cx: BlockCx)
	if not state.settled then
		state.settled = true
		deliver(state.token, {
			cancelled = false,
			session_id = row.session_id,
			tab_id = row.tab_id,
			pane_id = row.pane_id,
		})
	end
	cx:exit(0)
end

local function cancel_picker(state: PickerState, cx: BlockCx)
	if not state.settled then
		state.settled = true
		deliver(state.token, { cancelled = true })
	end
	cx:exit(0)
end

local function find_row_by_tab(rows: { TabRow }, tab_id: number): TabRow?
	for _, row in rows do
		if row.tab_id == tab_id then
			return row
		end
	end
	return nil
end

local def: BlockDef<PickerState> = {
	font = "sans",
	init = function(_cx: BlockCx, args: { string }, _saved: any): PickerState
		local token = args[1] or "default"
		local snap: Snapshot = { rows = {}, last_tab = nil }
		if type(args[2]) == "string" and #args[2] > 0 then
			local ok, decoded = pcall(tern.json.decode, args[2])
			if ok and type(decoded) == "table" and type(decoded.rows) == "table" then
				snap = decoded
			end
		end

		local state: PickerState = {
			token = token,
			rows = snap.rows,
			last_tab = snap.last_tab,
			cursor = 1,
			filter_on = false,
			query_mode = false,
			query = "",
			pending_g = false,
			collapsed = {},
			settled = false,
		}

		local entries = build_visible(state)
		for i, entry in entries do
			if entry.kind == "tab" and entry.row ~= nil and entry.row.focused then
				state.cursor = i
				break
			end
		end
		clamp_cursor(state, entries)
		return state
	end,

	unmount = function(state: PickerState, _cx: BlockCx)
		if not state.settled then
			state.settled = true
			deliver(state.token, { cancelled = true })
		end
	end,

	title = function(_state: PickerState): string?
		return "Tab Goto"
	end,

	view = function(state: PickerState, _cx: BlockCx): BlockView
		local ui = tern.ui
		local entries = build_visible(state)
		clamp_cursor(state, entries)

		local header_parts: { Node } = {
			ui.text({ ui.span("Tabs", "bold") }),
		}
		if state.filter_on then
			table.insert(header_parts, ui.badge("active only", "warning"))
		end
		if state.query_mode or state.query ~= "" then
			local prefix = if state.query_mode then "/ " else "filter: "
			table.insert(header_parts, ui.badge(prefix .. state.query, "accent"))
		end

		local items: { Item } = {}
		local row_keys: { string } = {}
		local selected_id: string? = nil

		for i, entry in entries do
			local key = "r" .. tostring(i)
			if i == state.cursor then
				selected_id = "main.tabs." .. key
			end

			if entry.kind == "group" then
				local marker = if state.collapsed[entry.session_id] then "▸ " else "▾ "
				local count = entry.tab_count or 0
				table.insert(items, {
					label = { ui.span(marker .. entry.session_name, "bold") },
					value = { ui.span(tostring(count), "muted") },
					icon = "folder",
					tone = "muted",
				})
				table.insert(row_keys, key)
			elseif entry.row ~= nil then
				local row = entry.row
				local label_spans: { Span | string } = {}
				if entry.shortcut ~= nil then
					table.insert(label_spans, ui.span("[" .. entry.shortcut .. "] ", "muted"))
				end
				if row.focused then
					table.insert(label_spans, ui.span("● ", "accent"))
				elseif state.last_tab ~= nil and row.tab_id == state.last_tab then
					table.insert(label_spans, ui.span("↩ ", "warning"))
				end
				table.insert(label_spans, row.title)

				local detail_text = if row.panes > 1 then tostring(row.panes) .. " panes" else ""
				local st = status_label(row.status)
				table.insert(items, {
					label = label_spans,
					detail = if detail_text ~= "" then detail_text else nil,
					value = if st ~= "" then st else nil,
					icon = if st ~= "" then "sparkle" else "terminal",
					tone = status_tone(row.status),
				})
				table.insert(row_keys, key)
			end
		end

		local list_node = ui.list(items)
		local kids = list_node.c or {}
		for i, key in row_keys do
			local kid = kids[i]
			if kid ~= nil then
				local kp: { [string]: any } = kid.p or {}
				kp.key = key
				kid.p = kp
			end
		end
		local lp: { [string]: any } = list_node.p or {}
		lp.key = "tabs"
		lp.selected = selected_id
		lp.filter = state.query
		lp.empty = { ui.span("No matching tabs", "muted") }
		lp.max = { lines = 18 }
		list_node.p = lp

		local legend = if state.query_mode
			then "type to filter · Enter select · Ctrl+U clear · Esc exit filter"
			else "j/k move · 1-9,0,a-e jump · n last · h/l fold · / filter · f active · q/Esc close"

		return {
			main = ui.col({
				ui.row(header_parts),
				list_node,
			}),
			dock = ui.col({
				ui.text({ ui.span(legend, "muted") }),
			}),
		}
	end,

	key = function(state: PickerState, key: Key, cx: BlockCx): boolean?
		local entries = build_visible(state)
		clamp_cursor(state, entries)

		if state.query_mode then
			if key.name == "escape" then
				state.query_mode = false
				return true
			elseif key.ctrl and key.name == "u" then
				state.query = ""
				state.cursor = 1
				return true
			elseif key.name == "backspace" then
				if #state.query > 0 then
					state.query = string.sub(state.query, 1, #state.query - 1)
					state.cursor = 1
				end
				return true
			elseif key.name == "enter" then
				local entry = entries[state.cursor]
				if entry ~= nil and entry.kind == "tab" and entry.row ~= nil then
					commit_row(state, entry.row, cx)
				elseif entry ~= nil and entry.kind == "group" then
					state.collapsed[entry.session_id] = not state.collapsed[entry.session_id]
				end
				return true
			elseif key.name == "up" or (key.ctrl and key.name == "p") then
				if #entries > 0 then
					state.cursor = if state.cursor <= 1 then #entries else state.cursor - 1
				end
				return true
			elseif key.name == "down" or (key.ctrl and key.name == "n") then
				if #entries > 0 then
					state.cursor = if state.cursor >= #entries then 1 else state.cursor + 1
				end
				return true
			elseif key.text ~= nil and #key.text > 0 and not key.ctrl and not key.meta then
				state.query ..= key.text
				state.cursor = 1
				return true
			end
			return false
		end

		if key.name == "g" and not key.shift and not key.ctrl then
			if state.pending_g then
				state.pending_g = false
				if #entries > 0 then
					state.cursor = 1
				end
			else
				state.pending_g = true
			end
			return true
		end
		state.pending_g = false

		if key.name == "escape" or key.name == "q" then
			if key.name == "escape" and state.query ~= "" then
				state.query = ""
				state.cursor = 1
				return true
			end
			cancel_picker(state, cx)
			return true
		elseif key.name == "j" or key.name == "down" then
			if #entries > 0 then
				state.cursor = if state.cursor >= #entries then 1 else state.cursor + 1
			end
			return true
		elseif key.name == "k" or key.name == "up" then
			if #entries > 0 then
				state.cursor = if state.cursor <= 1 then #entries else state.cursor - 1
			end
			return true
		elseif key.name == "g" and key.shift then
			if #entries > 0 then
				state.cursor = #entries
			end
			return true
		elseif key.name == "h" or key.name == "left" then
			local entry = entries[state.cursor]
			if entry ~= nil then
				state.collapsed[entry.session_id] = true
				local next_entries = build_visible(state)
				for i, e in next_entries do
					if e.kind == "group" and e.session_id == entry.session_id then
						state.cursor = i
						break
					end
				end
			end
			return true
		elseif key.name == "l" or key.name == "right" then
			local entry = entries[state.cursor]
			if entry ~= nil then
				state.collapsed[entry.session_id] = false
			end
			return true
		elseif key.name == "f" then
			state.filter_on = not state.filter_on
			state.cursor = 1
			return true
		elseif key.name == "/" or key.text == "/" then
			state.query_mode = true
			return true
		elseif key.name == "n" then
			if state.last_tab ~= nil then
				local last_row = find_row_by_tab(state.rows, state.last_tab)
				if last_row ~= nil then
					commit_row(state, last_row, cx)
					return true
				end
			end
			return false
		elseif key.name == "enter" or key.name == "space" then
			local entry = entries[state.cursor]
			if entry ~= nil then
				if entry.kind == "group" then
					state.collapsed[entry.session_id] = not state.collapsed[entry.session_id]
				elseif entry.row ~= nil then
					commit_row(state, entry.row, cx)
				end
			end
			return true
		elseif not key.ctrl and not key.alt and not key.meta and #key.name == 1 then
			if string.find(SHORTCUTS, key.name, 1, true) ~= nil then
				for _, entry in entries do
					if entry.kind == "tab" and entry.shortcut == key.name and entry.row ~= nil then
						commit_row(state, entry.row, cx)
						return true
					end
				end
			end
		end

		return false
	end,

	event = function(state: PickerState, ev: UiEvent, cx: BlockCx)
		if (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
			local idx_str = string.match(ev.item, "r(%d+)$")
			local idx = if idx_str ~= nil then tonumber(idx_str) else nil
			if idx == nil then
				return
			end
			local entries = build_visible(state)
			local entry = entries[idx]
			if entry == nil then
				return
			end
			state.cursor = idx
			if ev.ev == "activate" then
				if entry.kind == "group" then
					state.collapsed[entry.session_id] = not state.collapsed[entry.session_id]
				elseif entry.row ~= nil then
					commit_row(state, entry.row, cx)
				end
			end
		end
	end,
}

tern.block.define("picker", def)
