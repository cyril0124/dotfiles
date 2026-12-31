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
}

local SHORTCUTS = "1234567890abcde"

local all_rows: { TabRow } = {}
local last_tab: number? = nil
local cursor = 1
local filter_on = false
local query_mode = false
local query = ""
local pending_g = false
local collapsed: { [number]: boolean } = {}
local settled = false
local rendered_count = 0
local last_px: number? = nil
local last_py: number? = nil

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

local function status_class(status: string): string
	if status == "working" then
		return "tg-status tg-st-working"
	elseif status == "waiting_input" then
		return "tg-status tg-st-waiting"
	elseif status == "idle" then
		return "tg-status tg-st-idle"
	elseif status == "exited" then
		return "tg-status tg-st-exited"
	end
	return "tg-status"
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
		table.insert(entries, {
			kind = "group",
			session_id = sid,
			session_name = sname,
			tab_count = #rows,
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
	ui.el(rk .. "_key", rk, "span")
	ui.el(rk .. "_mark", rk, "span")
	ui.el(rk .. "_label", rk, "span")
	ui.el(rk .. "_meta", rk, "span")
	ui.el(rk .. "_st", rk, "span")
	ui.bind(rk, "click")
	ui.bind(rk, "pointermove")
end

local function render(ui: PaneUI, scroll: boolean?)
	local entries = build_visible()
	clamp_cursor(entries)

	if filter_on then
		ui.classes("badge_active", "tg-badge tg-badge-warn")
	else
		ui.classes("badge_active", "tg-hidden")
	end

	if not query_mode and query ~= "" then
		ui.classes("badge_query", "tg-badge tg-badge-accent")
		ui.text("badge_query", "filter: " .. query)
	else
		ui.classes("badge_query", "tg-hidden")
	end

	if query_mode then
		ui.classes("search_row", "tg-search")
	else
		ui.classes("search_row", "tg-hidden")
	end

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
			ui.classes(rk .. "_mark", "tg-hidden")
			ui.classes(rk .. "_label", "tg-label")
			local marker = if collapsed[entry.session_id] then "▸ " else "▾ "
			ui.text(rk .. "_label", marker .. entry.session_name)
			ui.classes(rk .. "_meta", "tg-meta")
			ui.text(rk .. "_meta", tostring(entry.tab_count or 0))
			ui.classes(rk .. "_st", "tg-hidden")
		elseif entry.row ~= nil then
			local row = entry.row
			ui.classes(rk, "tg-row tg-row-tab" .. sel)

			ui.classes(rk .. "_key", "tg-key")
			ui.text(rk .. "_key", if entry.shortcut ~= nil then "[" .. entry.shortcut .. "]" else "")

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
			ui.text(rk .. "_label", row.title)

			if row.panes > 1 then
				ui.classes(rk .. "_meta", "tg-meta")
				ui.text(rk .. "_meta", tostring(row.panes) .. " panes")
			else
				ui.classes(rk .. "_meta", "tg-hidden")
			end

			local st = status_label(row.status)
			if st ~= "" then
				ui.classes(rk .. "_st", status_class(row.status))
				ui.text(rk .. "_st", st)
			else
				ui.classes(rk .. "_st", "tg-hidden")
			end
		end
	end

	if scroll ~= false and cursor >= 1 and cursor <= #entries then
		ui.scroll_into_view("row_" .. tostring(cursor), "nearest")
	end

	if query_mode then
		ui.text("foot", "type to filter · ↑/↓ move · Enter select · Ctrl+U clear · Esc exit filter")
	else
		ui.text("foot", "j/k move · 1-9,0,a-e jump · n last · h/l fold · / filter · f active · q/Esc close")
	end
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
		ui.text("badge_active", "active only")

		ui.el("badge_query", "head", "span")

		ui.el("search_row", "card", "div")
		ui.el("query", "search_row", "input")
		ui.classes("query", "tg-input")
		ui.attr("query", "placeholder", "Filter tabs...")

		ui.el("list", "card", "div")
		ui.classes("list", "tg-list")

		ui.el("empty", "list", "div")
		ui.text("empty", "No matching tabs")

		ui.el("foot", "card", "div")
		ui.classes("foot", "tg-foot")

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
		if ev.ev == "input" and ev.key == "query" then
			query = ev.value
			cursor = 1
			pending_g = false
			render(ui)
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
			cursor = 1
			render(ui)
		elseif act == "search" then
			query_mode = true
			render(ui)
			ui.field("query", query)
			ui.focus("query")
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
