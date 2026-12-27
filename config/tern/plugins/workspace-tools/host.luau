--!strict

local ui = tern.ui

type Side = "staged" | "unstaged"
type DiffMode = "split" | "unified"
type FocusPanel = "tree" | "diff"

type FileEntry = {
	path: string,
	old_path: string?,
	status: string,
	added: number?,
	removed: number?,
	binary: boolean,
}

type TreeDir = {
	name: string,
	path: string,
	dirs: { [string]: TreeDir },
	files: { FileEntry },
	file_count: number,
}

type VisibleRow = {
	kind: "dir" | "file",
	key: string,
	id: string,
	name: string,
	depth: number,
	parent_dir: string?,
	collapsed: boolean?,
	file_count: number?,
	file: FileEntry?,
	file_order: number?,
}

type State = {
	cx: BlockCx,
	repo: string,
	side: Side,
	mode: DiffMode,
	wrap: boolean,
	show_tree: boolean,
	focus: FocusPanel,
	show_help: boolean,
	query: string,
	searching: boolean,
	files: { FileEntry },
	rows: { VisibleRow },
	ordered_files: { FileEntry },
	cursor: number,
	active_file: FileEntry?,
	active_order: number,
	collapsed: { [string]: boolean },
	folded_cards: { [string]: boolean },
	patches: { [string]: string },
	patch_lines: { [string]: number },
	scroll_pct: number,
	suppress_scroll_sync_until: number,
	loading_files: boolean,
	not_a_repo: boolean,
	err: string?,
	stopped: boolean,
	list_seq: number,
}

local LIST_ITEM_PREFIX = "main.diff-split.sidebar.files."
local SEARCH_INPUT_ID = "main.diff-split.sidebar.search"
local LARGE_FILE_LINES = 600
local LARGE_FILE_BYTES = 49152
local STREAM_BUDGET_BYTES = 220000

local function scroll_container_id(state: State): string
	if state.show_tree then
		return "main.diff-split.viewer.patch-scroll"
	end
	return "main.viewer.patch-scroll"
end

local function file_card_id(state: State, order_idx: number): string
	return scroll_container_id(state) .. ".f" .. tostring(order_idx)
end

local function scroll_anchor_id(state: State): string
	if #state.ordered_files > 0 then
		return file_card_id(state, 1)
	end
	return scroll_container_id(state) .. ".empty-state"
end

local function scroll_diff(state: State, cx: BlockCx, dir: "line-up" | "line-down" | "page-up" | "page-down" | "start" | "end")
	cx:frame({ { "scroll", scroll_anchor_id(state), dir } })
end

local function scroll_half_page(state: State, cx: BlockCx, dir: "line-down" | "line-up")
	local steps = math.clamp(math.floor((cx.rows - 8) / 2), 6, 16)
	local target = scroll_anchor_id(state)
	local ops: { any } = {}
	for _ = 1, steps do
		table.insert(ops, { "scroll", target, dir })
	end
	cx:frame(ops)
end

local function reveal_file_card(state: State, cx: BlockCx, order_idx: number)
	if order_idx < 1 or order_idx > #state.ordered_files then
		return
	end
	state.suppress_scroll_sync_until = tern.now() + 260
	cx:frame({ { "reveal", file_card_id(state, order_idx), "start" } })
end

local function parse_numstat_z(stdout: string): { FileEntry }
	local entries: { FileEntry } = {}
	local i = 1
	local len = #stdout
	while i <= len do
		local nul = string.find(stdout, "\0", i, true)
		if nul == nil then
			break
		end
		local record = string.sub(stdout, i, nul - 1)
		i = nul + 1
		local t1 = string.find(record, "\t", 1, true)
		local t2 = if t1 ~= nil then string.find(record, "\t", t1 + 1, true) else nil
		if t1 ~= nil and t2 ~= nil then
			local add_str = string.sub(record, 1, t1 - 1)
			local del_str = string.sub(record, t1 + 1, t2 - 1)
			local path = string.sub(record, t2 + 1)
			local old_path: string? = nil
			if path == "" then
				local old_nul = string.find(stdout, "\0", i, true)
				if old_nul == nil then
					break
				end
				old_path = string.sub(stdout, i, old_nul - 1)
				i = old_nul + 1
				local new_nul = string.find(stdout, "\0", i, true)
				if new_nul == nil then
					break
				end
				path = string.sub(stdout, i, new_nul - 1)
				i = new_nul + 1
			end
			local binary = add_str == "-" or del_str == "-"
			table.insert(entries, {
				path = path,
				old_path = old_path,
				status = if old_path ~= nil then "R" else "M",
				added = if binary then nil else tonumber(add_str),
				removed = if binary then nil else tonumber(del_str),
				binary = binary,
			})
		end
	end
	return entries
end

local function parse_name_status_z(stdout: string): { [string]: string }
	local statuses: { [string]: string } = {}
	local i = 1
	local len = #stdout
	while i <= len do
		local nul = string.find(stdout, "\0", i, true)
		if nul == nil then
			break
		end
		local raw_code = string.sub(stdout, i, nul - 1)
		i = nul + 1
		local code = string.sub(raw_code, 1, 1)
		if code == "R" or code == "C" then
			local old_nul = string.find(stdout, "\0", i, true)
			if old_nul == nil then
				break
			end
			i = old_nul + 1
			local new_nul = string.find(stdout, "\0", i, true)
			if new_nul == nil then
				break
			end
			local new_path = string.sub(stdout, i, new_nul - 1)
			i = new_nul + 1
			statuses[new_path] = code
		elseif code ~= "" then
			local path_nul = string.find(stdout, "\0", i, true)
			if path_nul == nil then
				break
			end
			local path = string.sub(stdout, i, path_nul - 1)
			i = path_nul + 1
			statuses[path] = code
		end
	end
	return statuses
end

local function extract_chunk_path(chunk: string): string?
	local rename_to = string.match(chunk, "\nrename to ([^\n]+)")
	if rename_to ~= nil then
		return rename_to
	end
	local plus_path = string.match(chunk, "\n%+%+%+ b/([^\n]+)")
	if plus_path ~= nil then
		return plus_path
	end
	local minus_path = string.match(chunk, "\n%-%-%- a/([^\n]+)")
	if minus_path ~= nil then
		return minus_path
	end
	local first_line = string.match(chunk, "^([^\n]+)")
	if first_line ~= nil then
		local b_path = string.match(first_line, " b/(.+)$")
		if b_path ~= nil then
			return b_path
		end
	end
	return nil
end

local function split_unified_diff(stdout: string, entries: { FileEntry }): { [string]: string }
	local result: { [string]: string } = {}
	if stdout == "" then
		return result
	end

	local chunks: { string } = {}
	local start_idx = string.find(stdout, "diff --git ", 1, true)
	if start_idx == nil then
		return result
	end

	while start_idx ~= nil do
		local next_idx = string.find(stdout, "\ndiff --git ", start_idx + 1, true)
		if next_idx ~= nil then
			table.insert(chunks, string.sub(stdout, start_idx, next_idx))
			start_idx = next_idx + 1
		else
			table.insert(chunks, string.sub(stdout, start_idx))
			start_idx = nil
		end
	end

	local entry_set: { [string]: boolean } = {}
	for _, e in entries do
		entry_set[e.path] = true
	end

	for i, chunk in chunks do
		local path = extract_chunk_path(chunk)
		if path ~= nil and entry_set[path] then
			result[path] = chunk
		elseif #chunks == #entries and entries[i] ~= nil then
			result[entries[i].path] = chunk
		end
	end
	return result
end

local function count_lines(text: string): number
	local n = 0
	for _ in string.gmatch(text, "\n") do
		n += 1
	end
	return n
end

local function split_segments(path: string): { string }
	local parts: { string } = {}
	for part in string.gmatch(path, "[^/]+") do
		table.insert(parts, part)
	end
	return parts
end

local function matches_query(path: string, query: string): boolean
	if query == "" then
		return true
	end
	local lower_path = string.lower(path)
	local lower_q = string.lower(query)
	if string.find(lower_path, lower_q, 1, true) ~= nil then
		return true
	end
	local pos = 1
	for i = 1, #lower_q do
		local ch = string.sub(lower_q, i, i)
		local found = string.find(lower_path, ch, pos, true)
		if found == nil then
			return false
		end
		pos = found + 1
	end
	return true
end

local function compact_dir(dir: TreeDir): TreeDir
	local child_dirs: { TreeDir } = {}
	for _, sub in dir.dirs do
		table.insert(child_dirs, sub)
	end
	while #dir.files == 0 and #child_dirs == 1 do
		local only = child_dirs[1]
		dir = {
			name = if dir.name == "" then only.name else dir.name .. "/" .. only.name,
			path = only.path,
			dirs = only.dirs,
			files = only.files,
			file_count = only.file_count,
		}
		child_dirs = {}
		for _, sub in dir.dirs do
			table.insert(child_dirs, sub)
		end
	end
	return dir
end

local function count_tree_files(dir: TreeDir): number
	local total = #dir.files
	for _, sub in dir.dirs do
		total += count_tree_files(sub)
	end
	dir.file_count = total
	return total
end

local function build_visible_rows(
	files: { FileEntry },
	query: string,
	collapsed: { [string]: boolean }
): ({ VisibleRow }, { FileEntry })
	local root: TreeDir = { name = "", path = "", dirs = {}, files = {}, file_count = 0 }
	for _, entry in files do
		if matches_query(entry.path, query) then
			local parts = split_segments(entry.path)
			local node = root
			local acc = ""
			for i = 1, #parts - 1 do
				local seg = parts[i]
				acc = if acc == "" then seg else acc .. "/" .. seg
				local child = node.dirs[seg]
				if child == nil then
					child = { name = seg, path = acc, dirs = {}, files = {}, file_count = 0 }
					node.dirs[seg] = child
				end
				node = child
			end
			table.insert(node.files, entry)
		end
	end

	count_tree_files(root)

	local rows: { VisibleRow } = {}
	local ordered_files: { FileEntry } = {}
	local force_expand = query ~= ""

	local function walk(dir: TreeDir, depth: number, parent_dir: string?)
		local subdirs: { TreeDir } = {}
		for _, sub in dir.dirs do
			table.insert(subdirs, compact_dir(sub))
		end
		table.sort(subdirs, function(a: TreeDir, b: TreeDir): boolean
			return a.name < b.name
		end)

		local dir_files: { FileEntry } = {}
		for _, f in dir.files do
			table.insert(dir_files, f)
		end
		table.sort(dir_files, function(a: FileEntry, b: FileEntry): boolean
			return a.path < b.path
		end)

		for _, sub in subdirs do
			local is_collapsed = (not force_expand) and (collapsed[sub.path] == true)
			local idx = #rows + 1
			table.insert(rows, {
				kind = "dir",
				key = "r" .. tostring(idx),
				id = sub.path,
				name = sub.name,
				depth = depth,
				parent_dir = parent_dir,
				collapsed = is_collapsed,
				file_count = sub.file_count,
				file = nil,
				file_order = nil,
			})
			if not is_collapsed then
				walk(sub, depth + 1, sub.path)
			end
		end

		for _, f in dir_files do
			local parts = split_segments(f.path)
			local base = parts[#parts] or f.path
			local idx = #rows + 1
			table.insert(ordered_files, f)
			local order_idx = #ordered_files
			table.insert(rows, {
				kind = "file",
				key = "r" .. tostring(idx),
				id = f.path,
				name = base,
				depth = depth,
				parent_dir = parent_dir,
				collapsed = nil,
				file_count = nil,
				file = f,
				file_order = order_idx,
			})
		end
	end

	walk(root, 0, nil)
	return rows, ordered_files
end

local function patch_key(side: Side, path: string): string
	return side .. "\0" .. path
end

local function is_card_folded(state: State, entry: FileEntry): boolean
	local explicit = state.folded_cards[entry.path]
	if explicit ~= nil then
		return explicit
	end
	if entry.binary then
		return false
	end
	local key = patch_key(state.side, entry.path)
	local patch = state.patches[key] or ""
	local lines = state.patch_lines[key] or 0
	return lines > LARGE_FILE_LINES or #patch > LARGE_FILE_BYTES
end

local function estimate_card_weight(state: State, entry: FileEntry): number
	if entry.binary or is_card_folded(state, entry) then
		return 4
	end
	local key = patch_key(state.side, entry.path)
	local raw_lines = state.patch_lines[key] or 1
	local body_rows = if state.mode == "split" then math.max(2, math.ceil(raw_lines * 0.62)) else math.max(2, raw_lines)
	return 3 + body_rows
end

local function find_row_for_file(rows: { VisibleRow }, path: string): (number?, number?)
	for i, row in rows do
		if row.kind == "file" and row.id == path then
			return i, row.file_order
		end
	end
	return nil, nil
end

local function first_file_row_index(rows: { VisibleRow }): number
	for i, row in rows do
		if row.kind == "file" then
			return i
		end
	end
	return if #rows > 0 then 1 else 0
end

local function last_file_row_index(rows: { VisibleRow }): number
	for i = #rows, 1, -1 do
		if rows[i].kind == "file" then
			return i
		end
	end
	return if #rows > 0 then #rows else 0
end

local function set_active_row(state: State, idx: number, should_reveal: boolean)
	if #state.rows == 0 then
		state.cursor = 0
		state.active_file = nil
		state.active_order = 0
		return
	end
	local clamped = math.clamp(idx, 1, #state.rows)
	state.cursor = clamped
	local row = state.rows[clamped]
	if row ~= nil and row.file ~= nil and row.file_order ~= nil then
		state.active_file = row.file
		state.active_order = row.file_order
		if should_reveal then
			reveal_file_card(state, state.cx, row.file_order)
		end
	end
end

local function rebuild_rows(state: State, keep_row_id: string?, should_reveal: boolean)
	local rows, ordered_files = build_visible_rows(state.files, state.query, state.collapsed)
	state.rows = rows
	state.ordered_files = ordered_files
	if #rows == 0 then
		state.cursor = 0
		state.active_file = nil
		state.active_order = 0
		return
	end
	if keep_row_id ~= nil then
		for i, row in rows do
			if row.id == keep_row_id then
				set_active_row(state, i, should_reveal)
				return
			end
		end
	end
	local file_idx = first_file_row_index(rows)
	set_active_row(state, file_idx, should_reveal)
end

local function step_file(state: State, dir: number)
	if #state.rows == 0 then
		return
	end
	local i = state.cursor + dir
	while i >= 1 and i <= #state.rows do
		if state.rows[i].kind == "file" then
			set_active_row(state, i, true)
			return
		end
		i += dir
	end
end

local function load_files(state: State)
	state.list_seq += 1
	local seq = state.list_seq
	state.loading_files = true
	state.err = nil
	state.files = {}
	state.rows = {}
	state.ordered_files = {}
	state.cursor = 0
	state.active_file = nil
	state.active_order = 0
	state.scroll_pct = 0
	state.cx:render()

	local numstat_argv: { string } = { "git", "diff" }
	local status_argv: { string } = { "git", "diff" }
	local diff_argv: { string } = { "git", "-c", "core.quotepath=false", "diff" }
	if state.side == "staged" then
		table.insert(numstat_argv, "--staged")
		table.insert(status_argv, "--staged")
		table.insert(diff_argv, "--staged")
	end
	table.insert(numstat_argv, "--numstat")
	table.insert(numstat_argv, "-z")
	table.insert(numstat_argv, "--ignore-submodules=dirty")

	table.insert(status_argv, "--name-status")
	table.insert(status_argv, "-z")
	table.insert(status_argv, "--ignore-submodules=dirty")

	table.insert(diff_argv, "--no-color")
	table.insert(diff_argv, "--ignore-submodules=dirty")

	local parsed_entries: { FileEntry }? = nil
	local status_map: { [string]: string }? = nil
	local full_diff_text: string? = nil
	local fatal_err: string? = nil

	local function finish_if_ready()
		if state.stopped or seq ~= state.list_seq then
			return
		end
		if fatal_err ~= nil then
			state.loading_files = false
			state.err = fatal_err
			state.cx:render()
			return
		end
		if parsed_entries == nil or status_map == nil or full_diff_text == nil then
			return
		end
		for _, entry in parsed_entries do
			local code = status_map[entry.path]
			if code ~= nil then
				entry.status = code
			end
		end
		local split_patches = split_unified_diff(full_diff_text, parsed_entries)
		for path, chunk in split_patches do
			local key = patch_key(state.side, path)
			state.patches[key] = chunk
			state.patch_lines[key] = count_lines(chunk)
		end
		state.loading_files = false
		state.files = parsed_entries
		rebuild_rows(state, nil, false)
		state.cx:render()
	end

	tern.process.run(numstat_argv, { cwd = state.repo, timeout_ms = 10000 }, function(res: ProcessResult)
		if state.stopped or seq ~= state.list_seq then
			return
		end
		if res.status ~= 0 then
			fatal_err = if res.stderr ~= "" then res.stderr else "git diff --numstat failed"
		else
			parsed_entries = parse_numstat_z(res.stdout)
		end
		finish_if_ready()
	end)

	tern.process.run(status_argv, { cwd = state.repo, timeout_ms = 10000 }, function(res: ProcessResult)
		if state.stopped or seq ~= state.list_seq then
			return
		end
		status_map = if res.status == 0 then parse_name_status_z(res.stdout) else {}
		finish_if_ready()
	end)

	tern.process.run(diff_argv, { cwd = state.repo, timeout_ms = 15000 }, function(res: ProcessResult)
		if state.stopped or seq ~= state.list_seq then
			return
		end
		if res.status ~= 0 then
			fatal_err = if res.stderr ~= "" then res.stderr else "git diff failed"
		else
			full_diff_text = res.stdout
		end
		finish_if_ready()
	end)
end

local function resolve_repo_and_load(state: State, start_cwd: string)
	state.list_seq += 1
	local seq = state.list_seq
	state.loading_files = true
	state.not_a_repo = false
	state.err = nil

	tern.process.run(
		{ "git", "rev-parse", "--show-toplevel" },
		{ cwd = start_cwd, timeout_ms = 5000 },
		function(res: ProcessResult)
			if state.stopped or seq ~= state.list_seq then
				return
			end
			if res.status ~= 0 then
				state.loading_files = false
				state.not_a_repo = true
				state.cx:render()
				return
			end
			local root = string.gsub(res.stdout, "%s+$", "")
			if root == "" then
				state.loading_files = false
				state.not_a_repo = true
				state.cx:render()
				return
			end
			state.repo = root
			load_files(state)
		end
	)
end

local function toggle_dir(state: State, dir_path: string, force_collapse: boolean?)
	if state.query ~= "" then
		return
	end
	local next_state = if force_collapse ~= nil then force_collapse else not (state.collapsed[dir_path] == true)
	state.collapsed[dir_path] = if next_state then true else nil
	rebuild_rows(state, dir_path, false)
end

local function open_active_file(state: State, cx: BlockCx)
	local entry = state.active_file
	if entry == nil then
		return
	end
	cx:open(state.repo .. "/" .. entry.path)
end

local function copy_active_path(state: State, cx: BlockCx)
	local entry = state.active_file
	if entry == nil then
		return
	end
	cx:copy(entry.path)
	cx:toast("info", "Copied path", entry.path)
end

local function status_style(code: string): (string, string, string)
	if code == "A" then
		return "file-plus", "success", "success strong mono"
	elseif code == "D" then
		return "trash", "error", "error strong mono"
	elseif code == "R" or code == "C" then
		return "file-code", "info", "info strong mono"
	end
	return "file-code", "warning", "warning strong mono"
end

local function pop_utf8_char(text: string): string
	local len = #text
	if len == 0 then
		return ""
	end
	local i = len
	while i > 1 do
		local b = string.byte(text, i)
		if b < 0x80 or b >= 0xC0 then
			break
		end
		i -= 1
	end
	return string.sub(text, 1, i - 1)
end

local function build_tree_items(state: State): { Node }
	local items: { Node } = {}
	for _, row in state.rows do
		local depth_role = "tree-d" .. tostring(math.min(row.depth, 6))
		if row.kind == "dir" then
			local icon = if row.collapsed then "folder" else "folder-open"
			local count = row.file_count or 0
			table.insert(
				items,
				ui.node("item", {
					key = row.key,
					role = depth_role,
					label = { ui.span(row.name, "muted strong") },
					value = { ui.span(tostring(count), "dim mono") },
					icon = icon,
					tone = "muted",
				})
			)
		else
			local entry = row.file :: FileEntry
			local icon, tone, badge_token = status_style(entry.status)
			local value: { Span | string } = { ui.span(entry.status, badge_token) }
			if entry.binary then
				table.insert(value, " ")
				table.insert(value, ui.span("bin", "muted"))
			else
				if (entry.added or 0) > 0 then
					table.insert(value, " ")
					table.insert(value, ui.span("+" .. tostring(entry.added), "success mono"))
				end
				if (entry.removed or 0) > 0 then
					table.insert(value, " ")
					table.insert(value, ui.span("-" .. tostring(entry.removed), "error mono"))
				end
			end
			local detail = if entry.old_path ~= nil then "<- " .. entry.old_path else nil
			table.insert(
				items,
				ui.node("item", {
					key = row.key,
					role = depth_role,
					label = row.name,
					detail = detail,
					value = value,
					icon = icon,
					tone = tone,
				})
			)
		end
	end
	return items
end

local function build_diff_stream_cards(state: State): { Node }
	local cards: { Node } = {}
	local used_bytes = 0

	for i, entry in state.ordered_files do
		local icon, tone, badge_token = status_style(entry.status)
		local head_spans: { Span | string } = {
			ui.span(entry.status, badge_token),
			"  ",
		}
		if entry.old_path ~= nil then
			table.insert(head_spans, ui.span(entry.old_path .. " -> ", "muted path"))
		end
		table.insert(head_spans, ui.span(entry.path, "strong path"))

		local meta_parts: { string } = {}
		if entry.binary then
			table.insert(meta_parts, "binary")
		else
			if (entry.added or 0) > 0 then
				table.insert(meta_parts, "+" .. tostring(entry.added))
			end
			if (entry.removed or 0) > 0 then
				table.insert(meta_parts, "-" .. tostring(entry.removed))
			end
		end
		local meta = table.concat(meta_parts, " ")

		local key = patch_key(state.side, entry.path)
		local patch = state.patches[key] or ""
		local lines = state.patch_lines[key] or 0
		local folded = is_card_folded(state, entry)

		local card_children: { Node }
		if entry.binary then
			card_children = {
				ui.text({ ui.span("Binary file changed", "muted") }),
			}
		elseif folded then
			local note = "Folded (" .. tostring(lines) .. " lines) — click header or press z to expand"
			card_children = {
				ui.text({ ui.span(note, "muted") }),
			}
		elseif used_bytes + #patch > STREAM_BUDGET_BYTES and i > 1 and state.folded_cards[entry.path] ~= false then
			local note = "Deferred for smooth scrolling (" .. tostring(lines) .. " lines) — click header or press z to expand"
			card_children = {
				ui.text({ ui.span(note, "muted") }),
			}
			folded = true
		else
			used_bytes += #patch
			card_children = {
				ui.node("diff", {
					key = "d",
					text = patch,
					path = entry.path,
					mode = state.mode,
					wrap = state.wrap,
				}),
			}
		end

		table.insert(
			cards,
			ui.node("card", {
				key = "f" .. tostring(i),
				icon = icon,
				tone = tone,
				head = head_spans,
				meta = meta,
				collapsible = true,
				collapsed = folded,
			}, card_children)
		)
	end

	return cards
end

local function sync_active_from_scroll(state: State, top: number, view_h: number, content_h: number)
	local max_scroll = math.max(1, content_h - view_h)
	state.scroll_pct = math.clamp(math.floor((top / max_scroll) * 100 + 0.5), 0, 100)

	if tern.now() < state.suppress_scroll_sync_until or #state.ordered_files == 0 or content_h <= 0 then
		return
	end

	local total_weight = 0
	local weights: { number } = {}
	for i, entry in state.ordered_files do
		local w = estimate_card_weight(state, entry)
		weights[i] = w
		total_weight += w
	end
	if total_weight <= 0 then
		return
	end

	local probe_ratio = math.clamp((top + 28) / content_h, 0, 0.9999)
	local target_weight = probe_ratio * total_weight
	local acc = 0
	local matched = state.ordered_files[1]
	local matched_order = 1
	for i, entry in state.ordered_files do
		acc += weights[i]
		if target_weight <= acc then
			matched = entry
			matched_order = i
			break
		end
	end

	if state.active_file == nil or state.active_file.path ~= matched.path then
		state.active_file = matched
		state.active_order = matched_order
		local row_idx = find_row_for_file(state.rows, matched.path)
		if row_idx ~= nil then
			state.cursor = row_idx
		end
	end
end

local function total_stats(files: { FileEntry }): (number, number)
	local added = 0
	local removed = 0
	for _, f in files do
		added += f.added or 0
		removed += f.removed or 0
	end
	return added, removed
end

local function help_row(keys: { string }, desc: string): { k: { Span | string }, v: string }
	local k: { Span | string } = {}
	for i, key_name in keys do
		if i > 1 then
			table.insert(k, " ")
		end
		table.insert(k, ui.span(key_name, "key"))
	end
	return { k = k, v = desc }
end

local function build_help_layer(): Node
	return ui.col({
		ui.node("overlay", {
			key = "help-modal",
			head = "Git Diff Shortcuts",
			anchor = "center",
			size = "md",
			modal = true,
			actions = { outside = "close-help" },
		}, {
			ui.node("kv", {
				items = {
					help_row({ "j", "k", "up", "down" }, "Jump next / prev file (tree), or scroll line (diff)"),
					help_row({ "n", "p", "N" }, "Jump next / prev file in continuous stream"),
					help_row({ "g", "G" }, "Jump to top / bottom of stream or tree"),
					help_row({ "ctrl+d", "ctrl+u" }, "Scroll diff stream half page down / up"),
					help_row({ "J", "K" }, "Scroll diff stream line down / up"),
					help_row({ "tab", "H", "L" }, "Switch focus between file tree and diff stream"),
					help_row({ "e" }, "Toggle file tree sidebar"),
					help_row({ "t", "/" }, "Filter files"),
					help_row({ "s" }, "Toggle side-by-side / unified diff"),
					help_row({ "S" }, "Switch staged / unstaged"),
					help_row({ "z" }, "Fold / expand current file card"),
					help_row({ "w" }, "Toggle line wrap"),
					help_row({ "y" }, "Copy current file path"),
					help_row({ "o", "enter" }, "Open current file in editor"),
					help_row({ "r" }, "Refresh git diff"),
					help_row({ "?", "f1" }, "Toggle this help"),
					help_row({ "q", "escape" }, "Close help, clear filter, or exit"),
				},
			}),
		}),
	})
end

tern.block.define("diff-viewer", {
	font = "sans",

	init = function(cx: BlockCx, args: { string }, saved: any): State
		local start_cwd = args[1]
		if start_cwd == nil or start_cwd == "" then
			start_cwd = if type(saved) == "table" and type(saved.repo) == "string" then saved.repo else (cx.cwd or ".")
		end
		local raw_side = args[2]
		if raw_side ~= "staged" and raw_side ~= "unstaged" then
			raw_side = if type(saved) == "table" and (saved.side == "staged" or saved.side == "unstaged")
				then saved.side
				else "unstaged"
		end
		local mode: DiffMode = if type(saved) == "table" and (saved.mode == "split" or saved.mode == "unified")
			then saved.mode
			else "split"
		local wrap = if type(saved) == "table" and type(saved.wrap) == "boolean" then saved.wrap else true
		local show_tree = if type(saved) == "table" and type(saved.show_tree) == "boolean" then saved.show_tree else true

		local state: State = {
			cx = cx,
			repo = start_cwd,
			side = raw_side :: Side,
			mode = mode,
			wrap = wrap,
			show_tree = show_tree,
			focus = if show_tree then "tree" else "diff",
			show_help = false,
			query = "",
			searching = false,
			files = {},
			rows = {},
			ordered_files = {},
			cursor = 0,
			active_file = nil,
			active_order = 0,
			collapsed = {},
			folded_cards = {},
			patches = {},
			patch_lines = {},
			scroll_pct = 0,
			suppress_scroll_sync_until = 0,
			loading_files = true,
			not_a_repo = false,
			err = nil,
			stopped = false,
			list_seq = 0,
		}
		resolve_repo_and_load(state, start_cwd)
		return state
	end,

	title = function(state: State): string?
		if state.not_a_repo then
			return "Git Diff (not a repo)"
		end
		return "Git Diff (" .. state.side .. " · " .. tostring(#state.files) .. ")"
	end,

	view = function(state: State, cx: BlockCx): BlockView
		if state.not_a_repo then
			return {
				main = ui.col({
					ui.node("empty", {
						key = "not-repo",
						grow = 1,
						icon = "branch",
						title = "Not a git repository",
						text = state.repo,
					}),
				}),
				dock = ui.col({
					ui.text({ ui.span("q / Esc / Enter / Space close", "muted") }),
				}),
			}
		end

		local total_add, total_del = total_stats(state.files)
		local active = state.active_file
		local cursor_row = state.rows[state.cursor]
		local selected_id = if cursor_row ~= nil then LIST_ITEM_PREFIX .. cursor_row.key else nil
		local show_search = state.searching or state.query ~= ""
		local max_lines = math.max(6, cx.rows - (if show_search then 12 else 10))
		local side_head_role = if state.focus == "tree" then "dv-head-active" else "dv-head"
		local viewer_head_role = if state.focus == "diff" then "dv-head-active" else "dv-head"

		local sidebar_children: { Node } = {
			ui.node("row", { key = "side-head", role = side_head_role, justify = "between", align = "center" }, {
				ui.text({
					ui.span(if state.side == "staged" then "STAGED" else "UNSTAGED", "strong accent"),
					ui.span("  " .. tostring(#state.files), "muted mono"),
				}),
				ui.text({
					ui.span("+" .. tostring(total_add), "success mono"),
					" ",
					ui.span("-" .. tostring(total_del), "error mono"),
				}),
			}),
		}

		if show_search then
			table.insert(
				sidebar_children,
				ui.node("input", {
					key = "search",
					text = state.query,
					cursor = #state.query,
					placeholder = "Filter files…",
					prompt = { ui.span("/", "muted") },
				})
			)
		end

		local empty_label = if state.query ~= ""
			then "No files match '" .. state.query .. "'"
			else "No " .. state.side .. " changes"

		table.insert(
			sidebar_children,
			ui.node("list", {
				key = "files",
				selected = selected_id,
				filter = state.query,
				max = { lines = max_lines },
				empty = { ui.span(empty_label, "muted") },
			}, build_tree_items(state))
		)

		local sidebar = ui.node("col", { key = "sidebar", role = "dv-sidebar" }, sidebar_children)

		local stream_children: { Node }
		if state.err ~= nil then
			stream_children = {
				ui.node("empty", {
					key = "empty-state",
					grow = 1,
					tone = "error",
					title = "Git diff failed",
					text = state.err,
				}),
			}
		elseif state.loading_files then
			stream_children = {
				ui.progress(nil, "Loading diff…"),
			}
		elseif #state.ordered_files == 0 then
			local other_side = if state.side == "staged" then "unstaged" else "staged"
			stream_children = {
				ui.node("empty", {
					key = "empty-state",
					grow = 1,
					icon = "branch",
					title = if state.query ~= "" then "No matching files" else "No " .. state.side .. " changes",
					text = if state.query ~= ""
						then "Press Esc to clear filter."
						else "Press S to switch to " .. other_side .. ", or q / Esc to close.",
				}),
			}
		else
			stream_children = build_diff_stream_cards(state)
		end

		local viewer_head_left: { Span | string } = {}
		local viewer_head_right: { Span | string } = {}
		if active ~= nil then
			local _, _, badge_token = status_style(active.status)
			table.insert(viewer_head_left, ui.span(tostring(state.active_order) .. "/" .. tostring(#state.ordered_files), "muted mono"))
			table.insert(viewer_head_left, "  ")
			table.insert(viewer_head_left, ui.span(active.status, badge_token))
			table.insert(viewer_head_left, "  ")
			if active.old_path ~= nil then
				table.insert(viewer_head_left, ui.span(active.old_path .. " -> ", "muted path"))
			end
			table.insert(viewer_head_left, ui.span(active.path, "strong path"))
			if active.binary then
				table.insert(viewer_head_right, ui.span("binary", "muted"))
			else
				if (active.added or 0) > 0 then
					table.insert(viewer_head_right, ui.span("+" .. tostring(active.added), "success mono"))
				end
				if (active.removed or 0) > 0 then
					if #viewer_head_right > 0 then
						table.insert(viewer_head_right, " ")
					end
					table.insert(viewer_head_right, ui.span("-" .. tostring(active.removed), "error mono"))
				end
			end
			if #viewer_head_right > 0 then
				table.insert(viewer_head_right, "  ")
			end
			table.insert(viewer_head_right, ui.span(tostring(state.scroll_pct) .. "%", "muted mono"))
			table.insert(viewer_head_right, "  ")
			table.insert(viewer_head_right, ui.span(state.mode, "dim mono"))
		else
			table.insert(viewer_head_left, ui.span(state.repo, "muted path"))
		end

		local viewer = ui.node("col", { key = "viewer", role = "dv-viewer", grow = 1 }, {
			ui.node("row", { key = "viewer-head", role = viewer_head_role, justify = "between", align = "center" }, {
				ui.node("text", { truncate = "middle", spans = viewer_head_left }),
				ui.text(viewer_head_right),
			}),
			ui.node("scroll", {
				key = "patch-scroll",
				grow = 1,
				gap = "sm",
				report = true,
				max = { h = tostring(math.max(8, cx.rows - 10)) .. "lines" },
			}, stream_children),
		})

		local content: Node
		if state.show_tree then
			content = ui.node("split", {
				key = "diff-split",
				grow = 1,
				sizes = { 0.28, 0.72 },
				min = { "24ch", "40ch" },
			}, { sidebar, viewer })
		else
			content = viewer
		end

		local dock_text = if state.searching
			then "Type to filter  Enter apply  Esc clear  ^u reset"
			elseif state.show_help then "Press ? / F1 / Esc to close help"
			else "j/k "
				.. (if state.focus == "diff" then "scroll" else "file")
				.. "  ^d/^u half-page  Tab panel  e tree  t filter  s "
				.. state.mode
				.. "  S side  z fold  y copy  o open  ? help  q quit"

		local dock = ui.col({
			ui.text({ ui.span(dock_text, "muted") }),
		})

		return {
			main = ui.col({ content }),
			dock = dock,
			layer = if state.show_help then build_help_layer() else nil,
		}
	end,

	key = function(state: State, key: Key, cx: BlockCx): boolean?
		if key.alt or key.meta then
			return false
		end

		if state.show_help then
			local hk = key.text or key.name
			if key.name == "escape" or key.name == "f1" or hk == "?" or hk == "q" then
				state.show_help = false
				return true
			end
			return false
		end

		if state.searching then
			if key.ctrl then
				if key.name == "u" then
					state.query = ""
					rebuild_rows(state, nil, true)
					return true
				elseif key.name == "c" then
					state.searching = false
					cx:frame({ { "focus", tern.json.null } })
					return true
				end
				return false
			end
			if key.name == "escape" then
				if state.query ~= "" then
					state.query = ""
					rebuild_rows(state, nil, true)
				end
				state.searching = false
				cx:frame({ { "focus", tern.json.null } })
				return true
			elseif key.name == "enter" then
				state.searching = false
				cx:frame({ { "focus", tern.json.null } })
				if state.active_order > 0 then
					reveal_file_card(state, cx, state.active_order)
				end
				return true
			elseif key.name == "backspace" then
				state.query = pop_utf8_char(state.query)
				rebuild_rows(state, nil, true)
				return true
			elseif key.name == "down" then
				step_file(state, 1)
				return true
			elseif key.name == "up" then
				step_file(state, -1)
				return true
			elseif key.text ~= nil and key.text ~= "" then
				local cleaned = string.gsub(key.text, "[\r\n]", "")
				if cleaned ~= "" then
					state.query = state.query .. cleaned
					rebuild_rows(state, nil, true)
					return true
				end
			end
			return false
		end

		if key.ctrl then
			if key.name == "d" then
				scroll_half_page(state, cx, "line-down")
				return true
			elseif key.name == "u" then
				scroll_half_page(state, cx, "line-up")
				return true
			end
			return false
		end

		local k = key.text or key.name
		if k == "q" then
			state.stopped = true
			cx:exit(0)
			return true
		elseif key.name == "escape" then
			if state.query ~= "" then
				state.query = ""
				rebuild_rows(state, nil, true)
				return true
			end
			state.stopped = true
			cx:exit(0)
			return true
		elseif state.not_a_repo then
			if key.name == "enter" or key.name == "space" then
				state.stopped = true
				cx:exit(0)
				return true
			end
			return false
		elseif k == "?" or key.name == "f1" then
			state.show_help = true
			return true
		elseif k == "t" or k == "/" then
			state.show_tree = true
			state.focus = "tree"
			state.searching = true
			cx:frame({ { "focus", SEARCH_INPUT_ID } })
			return true
		elseif k == "e" then
			state.show_tree = not state.show_tree
			state.focus = if state.show_tree then "tree" else "diff"
			return true
		elseif key.name == "tab" then
			if state.show_tree then
				state.focus = if state.focus == "tree" then "diff" else "tree"
			end
			return true
		elseif k == "H" then
			if state.show_tree then
				state.focus = "tree"
			end
			return true
		elseif k == "L" then
			state.focus = "diff"
			return true
		elseif key.name == "down" or k == "j" then
			if state.focus == "diff" then
				scroll_diff(state, cx, "line-down")
			else
				step_file(state, 1)
			end
		elseif key.name == "up" or k == "k" then
			if state.focus == "diff" then
				scroll_diff(state, cx, "line-up")
			else
				step_file(state, -1)
			end
		elseif k == "n" or k == "]" then
			step_file(state, 1)
		elseif k == "p" or k == "N" or k == "[" then
			step_file(state, -1)
		elseif k == "J" then
			scroll_diff(state, cx, "line-down")
		elseif k == "K" then
			scroll_diff(state, cx, "line-up")
		elseif key.name == "page_down" or key.name == "space" or k == " " then
			scroll_diff(state, cx, "page-down")
		elseif key.name == "page_up" then
			scroll_diff(state, cx, "page-up")
		elseif key.name == "home" or k == "g" then
			if state.focus == "diff" then
				scroll_diff(state, cx, "start")
			else
				set_active_row(state, first_file_row_index(state.rows), true)
			end
		elseif key.name == "end" or k == "G" then
			if state.focus == "diff" then
				scroll_diff(state, cx, "end")
			else
				set_active_row(state, last_file_row_index(state.rows), true)
			end
		elseif k == "z" then
			if state.active_file ~= nil then
				local p = state.active_file.path
				state.folded_cards[p] = not is_card_folded(state, state.active_file)
			end
		elseif k == "o" or key.name == "enter" then
			open_active_file(state, cx)
		elseif k == "y" then
			copy_active_path(state, cx)
		elseif k == "s" then
			state.mode = if state.mode == "split" then "unified" else "split"
		elseif k == "S" then
			state.side = if state.side == "staged" then "unstaged" else "staged"
			state.collapsed = {}
			state.folded_cards = {}
			state.patches = {}
			state.patch_lines = {}
			load_files(state)
		elseif k == "w" then
			state.wrap = not state.wrap
		elseif k == "r" then
			state.patches = {}
			state.patch_lines = {}
			load_files(state)
		else
			return false
		end
		return true
	end,

	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if ev.ev == "action" and ev.act == "close-help" then
			state.show_help = false
		elseif ev.ev == "scroll" and ev.id == scroll_container_id(state) and type(ev.value) == "table" then
			local top = tonumber(ev.value.top) or 0
			local view_h = if type(ev.value.view) == "table" then tonumber(ev.value.view.h) or 0 else 0
			local content_h = if type(ev.value.content) == "table" then tonumber(ev.value.content.h) or 0 else 0
			sync_active_from_scroll(state, top, view_h, content_h)
		elseif ev.ev == "toggle" and type(ev.id) == "string" then
			local order_idx = tonumber(string.match(ev.id, "%.f(%d+)$"))
			if order_idx ~= nil then
				local entry = state.ordered_files[order_idx]
				if entry ~= nil then
					state.folded_cards[entry.path] = ev.collapsed == true
				end
			end
		elseif (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
			local idx = tonumber(string.match(ev.item, "%.r(%d+)$"))
			if idx ~= nil then
				state.focus = "tree"
				local row = state.rows[idx]
				if row ~= nil then
					if row.kind == "dir" then
						toggle_dir(state, row.id, nil)
					else
						set_active_row(state, idx, true)
						if ev.ev == "activate" then
							open_active_file(state, cx)
						end
					end
				end
			end
		end
	end,

	save = function(state: State): any
		return {
			repo = state.repo,
			side = state.side,
			mode = state.mode,
			wrap = state.wrap,
			show_tree = state.show_tree,
		}
	end,

	unmount = function(state: State)
		state.stopped = true
	end,
})
