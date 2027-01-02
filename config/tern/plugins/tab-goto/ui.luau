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

type VisibleEntry = {
	kind: "group" | "tab",
	session_id: number,
	session_name: string,
	row: TabRow?,
	shortcut: string?,
	tab_count: number?,
	waiting: number?,
	working: number?,
}

local SHORTCUTS = "1234567890abcde"

local all_rows: { TabRow } = {}
local last_tab: number? = nil
local cursor = 1
local filter_on = false
local query_mode = false
local help_open = false
local query = ""
local pending_g = false
local collapsed: { [number]: boolean } = {}
local settled = false
local rendered_count = 0
local last_px: number? = nil
local last_py: number? = nil

local statuses: { [string]: { label: string, class: string } } = {
	working = { label = "Working", class = "tg-working" },
	waiting_input = { label = "Waiting", class = "tg-waiting" },
	idle = { label = "Idle", class = "tg-muted" },
	exited = { label = "Exited", class = "tg-muted" },
}

local function activity(rows: { TabRow }): (number, number)
	local waiting, working = 0, 0
	for _, row in rows do
		if row.status == "waiting_input" then
			waiting += 1
		elseif row.status == "working" then
			working += 1
		end
	end
	return waiting, working
end

local function is_interesting(status: string): boolean
	return status == "working" or status == "waiting_input"
end

local function build_visible(): { VisibleEntry }
	local q = string.lower(query)
	local groups_order: { number } = {}
	local groups_name: { [number]: string } = {}
	local groups_rows: { [number]: { TabRow } } = {}

	for _, row in all_rows do
		local pass = true
		if filter_on and not is_interesting(row.status) then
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
		local waiting, working = activity(rows)
		table.insert(entries, {
			kind = "group",
			session_id = sid,
			session_name = sname,
			tab_count = #rows,
			waiting = waiting,
			working = working,
		})
		if not collapsed[sid] then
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

local function clamp_cursor(entries: { VisibleEntry })
	if #entries == 0 then
		cursor = 0
		return
	end
	if cursor < 1 then
		cursor = 1
	elseif cursor > #entries then
		cursor = #entries
	end
end

local function commit_row(ui: PaneUI, row: TabRow)
	if settled then
		return
	end
	settled = true
	ui.send("picker", "pick", tostring(row.session_id) .. ":" .. tostring(row.pane_id))
end

local function cancel_picker(ui: PaneUI)
	if settled then
		return
	end
	settled = true
	ui.send("picker", "cancel", "")
end

local function find_row_by_tab(tab_id: number): TabRow?
	for _, row in all_rows do
		if row.tab_id == tab_id then
			return row
		end
	end
	return nil
end

local function ensure_row(ui: PaneUI, idx: number)
	local rk = "row_" .. tostring(idx)
	ui.el(rk, "list", "div")
	for _, field in { "key", "mark", "label", "meta", "waiting", "st" } do
		ui.el(rk .. "_" .. field, rk, "span")
	end
	for _, field in { "before", "match", "after" } do
		ui.el(rk .. "_" .. field, rk .. "_label", "span")
	end
	ui.classes(rk .. "_match", "tg-match")
	ui.bind(rk, "click")
	ui.bind(rk, "pointermove")
end

local function label(ui: PaneUI, rk: string, title: string)
	local first, last = string.find(string.lower(title), string.lower(query), 1, true)
	if query ~= "" and first and last then
		ui.text(rk .. "_before", string.sub(title, 1, first - 1))
		ui.text(rk .. "_match", string.sub(title, first, last))
		ui.text(rk .. "_after", string.sub(title, last + 1))
	else
		ui.text(rk .. "_before", title)
		ui.text(rk .. "_match", "")
		ui.text(rk .. "_after", "")
	end
end

local function show_activity(ui: PaneUI, key: string, count: number, state: string)
	ui.classes(key, if count > 0 then "tg-" .. state else "tg-hidden")
	if count > 0 then
		ui.text(key, tostring(count) .. " " .. state)
	end
end

local function add_hints(ui: PaneUI, id: string, hints: { { string } })
	ui.el(id, "card", "div")
	for i, hint in hints do
		local key = id .. tostring(i)
		ui.el(key, id, "span")
		ui.classes(key, "tg-hint")
		ui.el(key .. "_key", key, "span")
		ui.classes(key .. "_key", "tg-key")
		ui.text(key .. "_key", hint[1])
		ui.el(key .. "_action", key, "span")
		ui.text(key .. "_action", hint[2])
	end
end

local function render(ui: PaneUI, scroll: boolean?, select_first: boolean?)
	local entries = build_visible()
	if select_first then
		cursor = 1
		for i, entry in entries do
			if entry.kind == "tab" then
				cursor = i
				break
			end
		end
	end
	clamp_cursor(entries)
	local sessions, matches = 0, 0
	for _, entry in entries do
		if entry.kind == "group" then
			sessions += 1
			matches += entry.tab_count or 0
		end
	end
	local waiting = activity(all_rows)
	show_activity(ui, "waiting", waiting, "waiting")
	ui.classes("badge_active", if filter_on then "tg-active" else "tg-hidden")
	if filter_on or query ~= "" then
		ui.text("counts", string.format("%d / %d tabs", matches, #all_rows))
	else
		local session_unit = if sessions == 1 then "session" else "sessions"
		local tab_unit = if #all_rows == 1 then "tab" else "tabs"
		ui.text("counts", string.format("%d %s · %d %s", sessions, session_unit, #all_rows, tab_unit))
	end
	ui.classes("search_row", if query_mode then "tg-search" else "tg-hidden")
	ui.classes("filter", if query_mode then "tg-hidden" else "tg-action")
	ui.text("filter", if query == "" then "/ Filter" else "/ " .. query)
	ui.classes("help", if query_mode then "tg-hidden" else "tg-action")
	ui.text("help", if help_open then "? Hide" else "? Help")

	if #entries == 0 then
		ui.classes("empty", "tg-empty")
	else
		ui.classes("empty", "tg-hidden")
	end

	for i = rendered_count + 1, #entries do
		ensure_row(ui, i)
	end
	for i = #entries + 1, rendered_count do
		ui.remove("row_" .. tostring(i))
	end
	rendered_count = #entries

	for i, entry in entries do
		local rk = "row_" .. tostring(i)
		local sel = if i == cursor then " tg-row-sel" else ""

		if entry.kind == "group" then
			ui.classes(rk, "tg-row tg-row-group" .. sel)
			ui.classes(rk .. "_key", "tg-hidden")
			ui.classes(rk .. "_mark", "tg-folder")
			ui.text(rk .. "_mark", if collapsed[entry.session_id] then "▸" else "▾")
			local folded = collapsed[entry.session_id]
			label(ui, rk, entry.session_name)
			ui.classes(rk .. "_label", "tg-group-name")
			ui.classes(rk .. "_meta", "tg-muted")
			ui.text(rk .. "_meta", tostring(entry.tab_count or 0))
			show_activity(ui, rk .. "_waiting", if folded then entry.waiting or 0 else 0, "waiting")
			show_activity(ui, rk .. "_st", if folded then entry.working or 0 else 0, "working")
		elseif entry.row ~= nil then
			local row = entry.row
			ui.classes(rk, "tg-row tg-row-tab" .. sel)

			ui.classes(rk .. "_waiting", "tg-hidden")
			ui.classes(rk .. "_key", "tg-key")
			ui.text(rk .. "_key", entry.shortcut or "")

			if row.focused then
				ui.classes(rk .. "_mark", "tg-mark")
				ui.text(rk .. "_mark", "●")
			elseif last_tab ~= nil and row.tab_id == last_tab then
				ui.classes(rk .. "_mark", "tg-mark tg-mark-last")
				ui.text(rk .. "_mark", "↩")
			else
				ui.classes(rk .. "_mark", "tg-mark")
				ui.text(rk .. "_mark", "")
			end

			ui.classes(rk .. "_label", "tg-label")
			label(ui, rk, row.title)
			ui.classes(rk .. "_meta", "tg-meta")
			ui.text(rk .. "_meta", if row.panes > 1 then "◫ " .. tostring(row.panes) else "")
			local status = statuses[row.status]
			local detail = ""
			if i == cursor then
				detail = if status then status.label else "↵"
			elseif is_interesting(row.status) then
				detail = "●"
			end
			ui.classes(rk .. "_st", "tg-status " .. (if status then status.class else "tg-muted"))
			ui.text(rk .. "_st", detail)
		end
	end

	if scroll ~= false and cursor >= 1 and cursor <= #entries then
		ui.scroll_into_view("row_" .. tostring(cursor), "nearest")
	end

	ui.classes("foot", if help_open and not query_mode then "tg-foot" else "tg-hidden")
	ui.classes("search_foot", if query_mode then "tg-foot" else "tg-hidden")
end

local function open_search(ui: PaneUI)
	query_mode = true
	help_open = false
	pending_g = false
	render(ui)
	ui.field("query", query)
	ui.focus("query")
end

local function load_model(model: any)
	all_rows = {}
	last_tab = nil
	if type(model) == "table" then
		if type(model.rows) == "table" then
			all_rows = model.rows
		end
		if type(model.last_tab) == "number" then
			last_tab = model.last_tab
		end
	end
end

return {
	mount = function(ui: PaneUI, model: any)
		load_model(model)
		cursor = 1
		filter_on = false
		help_open = false
		query_mode = false
		query = ""
		pending_g = false
		collapsed = {}
		settled = false
		rendered_count = 0
		last_px = nil
		last_py = nil

		local entries = build_visible()
		for i, entry in entries do
			if entry.kind == "tab" and entry.row ~= nil and entry.row.focused then
				cursor = i
				break
			end
		end

		ui.el("backdrop", "", "div")
		ui.classes("backdrop", "tg-backdrop")

		ui.el("card", "backdrop", "div")
		ui.classes("card", "tg-card")
		ui.attr("card", "tabindex", "0")

		ui.el("head", "card", "div")
		ui.classes("head", "tg-head")

		ui.el("title", "head", "span")
		ui.classes("title", "tg-title")
		ui.text("title", "Tab Goto")

		ui.el("badge_active", "head", "span")
		ui.text("badge_active", "Active only")
		ui.el("counts", "head", "span")
		ui.classes("counts", "tg-counts")

		ui.el("waiting", "head", "span")
		ui.el("filter", "head", "span")
		ui.bind("filter", "click")
		ui.el("search_row", "head", "div")
		ui.el("query", "search_row", "input")
		ui.classes("query", "tg-input")
		ui.attr("query", "placeholder", "Filter tabs…")
		ui.el("help", "head", "span")
		ui.bind("help", "click")

		ui.el("list", "card", "div")
		ui.classes("list", "tg-list")

		ui.el("empty", "list", "div")
		ui.text("empty", "No matching tabs")

		add_hints(ui, "foot", {
			{ "j/k", "Move" }, { "h/l", "Fold" }, { "n", "Last" }, { "f", "Active" },
			{ "1–9 0 a–e", "Jump" }, { "gg/G", "First/last" }, { "q/Esc", "Close" }, { "↵", "Go" },
		})
		add_hints(ui, "search_foot", {
			{ "↑/↓", "Move" }, { "Enter", "Select" }, { "Ctrl+U", "Clear" }, { "Esc", "Exit filter" },
		})

		ui.bind("backdrop", "click")
		ui.bind("query", "input")

		-- Navigation and action shortcuts on card (non-editing chords also work in query input).
		ui.shortcut("card", "escape", "esc")
		ui.shortcut("card", "q", "quit")
		ui.shortcut("card", "j", "down")
		ui.shortcut("card", "down", "down")
		ui.shortcut("card", "ctrl+n", "down")
		ui.shortcut("card", "k", "up")
		ui.shortcut("card", "up", "up")
		ui.shortcut("card", "ctrl+p", "up")
		ui.shortcut("card", "g", "g")
		ui.shortcut("card", "shift+g", "bottom")
		ui.shortcut("card", "h", "fold")
		ui.shortcut("card", "left", "fold")
		ui.shortcut("card", "l", "unfold")
		ui.shortcut("card", "right", "unfold")
		ui.shortcut("card", "f", "toggle_filter")
		ui.shortcut("card", "shift+f", "toggle_filter")
		ui.shortcut("card", "/", "search")
		ui.shortcut("card", "shift+/", "help")
		ui.shortcut("card", "n", "last")
		ui.shortcut("card", "enter", "enter")
		ui.shortcut("card", "space", "enter")
		ui.shortcut("query", "ctrl+u", "clear_query")

		for i = 1, #SHORTCUTS do
			local ch = string.sub(SHORTCUTS, i, i)
			ui.shortcut("card", ch, "jump:" .. ch)
		end

		render(ui)

		ui.focus("card")
		ui.after(0, function(u: PaneUI)
			if not settled then
				u.focus(if query_mode then "query" else "card")
			end
		end, "card")
	end,

	update = function(ui: PaneUI, model: any)
		load_model(model)
		render(ui)
	end,

	event = function(ui: PaneUI, ev: PaneEvent)
		if ev.ev == "click" and ev.key == "filter" then
			open_search(ui)
			return
		end
		if ev.ev == "click" and ev.key == "help" then
			help_open = not help_open
			render(ui)
			return
		end
		if ev.ev == "input" and ev.key == "query" then
			query = ev.value
			pending_g = false
			render(ui, true, true)
			return
		end

		if ev.ev == "pointermove" then
			if ev.clientX ~= nil and ev.clientY ~= nil and ev.clientX == last_px and ev.clientY == last_py then
				return
			end
			last_px = ev.clientX
			last_py = ev.clientY

			local idx_str = string.match(ev.key, "^row_(%d+)$")
			local idx = if idx_str ~= nil then tonumber(idx_str) else nil
			if idx ~= nil and idx ~= cursor then
				local entries = build_visible()
				if entries[idx] ~= nil then
					cursor = idx
					render(ui, false)
				end
			end
			return
		end

		if ev.ev == "click" then
			if ev.key == "backdrop" and ev.target == "backdrop" then
				cancel_picker(ui)
				return
			end
			local idx_str = string.match(ev.key, "^row_(%d+)$")
			local idx = if idx_str ~= nil then tonumber(idx_str) else nil
			if idx ~= nil then
				local entries = build_visible()
				local entry = entries[idx]
				if entry ~= nil then
					cursor = idx
					if entry.kind == "group" then
						collapsed[entry.session_id] = not collapsed[entry.session_id]
						render(ui)
					elseif entry.row ~= nil then
						commit_row(ui, entry.row)
					end
				end
			end
			return
		end

		if ev.ev ~= "shortcut" then
			return
		end

		local act = ev.value
		local entries = build_visible()
		clamp_cursor(entries)

		if act ~= "g" then
			pending_g = false
		end

		if act == "clear_query" then
			query = ""
			ui.field("query", "")
			cursor = 1
			render(ui)
			return
		end

		if act == "esc" then
			if query_mode then
				query_mode = false
				render(ui)
				ui.focus("card")
			elseif help_open then
				help_open = false
				render(ui)
			elseif query ~= "" then
				query = ""
				ui.field("query", "")
				cursor = 1
				render(ui)
			else
				cancel_picker(ui)
			end
			return
		end

		if act == "quit" and not query_mode then
			cancel_picker(ui)
			return
		end

		if act == "down" then
			if #entries > 0 then
				cursor = if cursor >= #entries then 1 else cursor + 1
				render(ui)
			end
			return
		elseif act == "up" then
			if #entries > 0 then
				cursor = if cursor <= 1 then #entries else cursor - 1
				render(ui)
			end
			return
		elseif act == "enter" then
			local entry = entries[cursor]
			if entry ~= nil then
				if entry.kind == "group" then
					collapsed[entry.session_id] = not collapsed[entry.session_id]
					render(ui)
				elseif entry.row ~= nil then
					commit_row(ui, entry.row)
				end
			end
			return
		end

		if query_mode then
			return
		end

		if act == "g" then
			if pending_g then
				pending_g = false
				if #entries > 0 then
					cursor = 1
					render(ui)
				end
			else
				pending_g = true
			end
		elseif act == "bottom" then
			if #entries > 0 then
				cursor = #entries
				render(ui)
			end
		elseif act == "fold" then
			local entry = entries[cursor]
			if entry ~= nil then
				collapsed[entry.session_id] = true
				local next_entries = build_visible()
				for i, e in next_entries do
					if e.kind == "group" and e.session_id == entry.session_id then
						cursor = i
						break
					end
				end
				render(ui)
			end
		elseif act == "unfold" then
			local entry = entries[cursor]
			if entry ~= nil then
				collapsed[entry.session_id] = false
				render(ui)
			end
		elseif act == "toggle_filter" then
			filter_on = not filter_on
			render(ui, true, true)
		elseif act == "search" then
			open_search(ui)
		elseif act == "help" then
			help_open = not help_open
			render(ui)
		elseif act == "last" then
			if last_tab ~= nil then
				local last_row = find_row_by_tab(last_tab)
				if last_row ~= nil then
					commit_row(ui, last_row)
				end
			end
		else
			local jump_ch = string.match(act, "^jump:(.)$")
			if jump_ch ~= nil then
				for _, entry in entries do
					if entry.kind == "tab" and entry.shortcut == jump_ch and entry.row ~= nil then
						commit_row(ui, entry.row)
						return
					end
				end
			end
		end
	end,
}
