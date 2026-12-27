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
	subtree_files: { FileEntry },
	added: number,
	removed: number,
}

type VisibleRow = {
	kind: "root" | "dir" | "file",
	key: string,
	id: string,
	name: string,
	depth: number,
	parent_dir: string?,
	collapsed: boolean?,
	file_count: number?,
	added: number,
	removed: number,
	file: FileEntry?,
	scope_files: { FileEntry },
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
	cursor: number,
	collapsed: { [string]: boolean },
	folded_cards: { [string]: boolean },
	patches: { [string]: string },
	patch_lines: { [string]: number },
	scroll_pct: number,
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
local STREAM_BUDGET_BYTES = 240000

local function scroll_container_id(state: State): string
	if state.show_tree then
		return "main.diff-split.viewer.patch-scroll"
	end
	return "main.viewer.patch-scroll"
end

local function active_row(state: State): VisibleRow?
	return state.rows[state.cursor]
end

local function scroll_anchor_id(state: State): string
	local row = active_row(state)
	if row ~= nil and #row.scope_files > 0 then
		return scroll_container_id(state) .. ".f1"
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

type ChildNode = {
	sort_key: string,
	kind: "dir" | "file",
	dir: TreeDir?,
	file: FileEntry?,
}

local function sorted_children(dir: TreeDir): { ChildNode }
	local list: { ChildNode } = {}
	for _, sub in dir.dirs do
		table.insert(list, { sort_key = sub.name, kind = "dir", dir = sub, file = nil })
	end
	for _, f in dir.files do
		local parts = split_segments(f.path)
		local base = parts[#parts] or f.path
		table.insert(list, { sort_key = base, kind = "file", dir = nil, file = f })
	end
	table.sort(list, function(a: ChildNode, b: ChildNode): boolean
		if a.sort_key == b.sort_key then
			return a.kind < b.kind
		end
		return a.sort_key < b.sort_key
	end)
	return list
end

local function finalize_tree(dir: TreeDir)
	local subtree: { FileEntry } = {}
	local added = 0
	local removed = 0
	for _, child in sorted_children(dir) do
		if child.kind == "dir" and child.dir ~= nil then
			finalize_tree(child.dir)
			added += child.dir.added
			removed += child.dir.removed
			for _, f in child.dir.subtree_files do
				table.insert(subtree, f)
			end
		elseif child.file ~= nil then
			added += child.file.added or 0
			removed += child.file.removed or 0
			table.insert(subtree, child.file)
		end
	end
	dir.subtree_files = subtree
	dir.added = added
	dir.removed = removed
end

local function build_visible_rows(files: { FileEntry }, query: string, collapsed: { [string]: boolean }): { VisibleRow }
	local root: TreeDir = {
		name = "/",
		path = "/",
		dirs = {},
		files = {},
		subtree_files = {},
		added = 0,
		removed = 0,
	}

	local matched_count = 0
	for _, entry in files do
		if matches_query(entry.path, query) then
			matched_count += 1
			local parts = split_segments(entry.path)
			local node = root
			local acc = ""
			for i = 1, #parts - 1 do
				local seg = parts[i]
				acc = if acc == "" then seg else acc .. "/" .. seg
				local child = node.dirs[seg]
				if child == nil then
					child = {
						name = seg,
						path = acc,
						dirs = {},
						files = {},
						subtree_files = {},
						added = 0,
						removed = 0,
					}
					node.dirs[seg] = child
				end
				node = child
			end
			table.insert(node.files, entry)
		end
	end

	if matched_count == 0 then
		return {}
	end

	finalize_tree(root)

	local rows: { VisibleRow } = {}
	local force_expand = query ~= ""

	local root_collapsed = (not force_expand) and (collapsed["/"] == true)
	table.insert(rows, {
		kind = "root",
		key = "r1",
		id = "/",
		name = "/",
		depth = 0,
		parent_dir = nil,
		collapsed = root_collapsed,
		file_count = #root.subtree_files,
		added = root.added,
		removed = root.removed,
		file = nil,
		scope_files = root.subtree_files,
	})

	local function walk(dir: TreeDir, depth: number, parent_dir: string)
		for _, child in sorted_children(dir) do
			if child.kind == "dir" and child.dir ~= nil then
				local sub = child.dir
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
					file_count = #sub.subtree_files,
					added = sub.added,
					removed = sub.removed,
					file = nil,
					scope_files = sub.subtree_files,
				})
				if not is_collapsed then
					walk(sub, depth + 1, sub.path)
				end
			elseif child.file ~= nil then
				local f = child.file
				local idx = #rows + 1
				table.insert(rows, {
					kind = "file",
					key = "r" .. tostring(idx),
					id = f.path,
					name = child.sort_key,
					depth = depth,
					parent_dir = parent_dir,
					collapsed = nil,
					file_count = 1,
					added = f.added or 0,
					removed = f.removed or 0,
					file = f,
					scope_files = { f },
				})
			end
		end
	end

	if not root_collapsed then
		walk(root, 1, "/")
	end

	return rows
end

local function patch_key(side: Side, path: string): string
	return side .. "\0" .. path
end

local function is_card_folded(state: State, entry: FileEntry, single_file: boolean): boolean
	local explicit = state.folded_cards[entry.path]
	if explicit ~= nil then
		return explicit
	end
	if single_file or entry.binary then
		return false
	end
	local key = patch_key(state.side, entry.path)
	local patch = state.patches[key] or ""
	local lines = state.patch_lines[key] or 0
	return lines > LARGE_FILE_LINES or #patch > LARGE_FILE_BYTES
end

local function reset_diff_scroll(state: State)
	state.scroll_pct = 0
	scroll_diff(state, state.cx, "start")
end

local function select_row(state: State, idx: number)
	if #state.rows == 0 then
		state.cursor = 0
		return
	end
	local prev = active_row(state)
	local clamped = math.clamp(idx, 1, #state.rows)
	state.cursor = clamped
	local cur = state.rows[clamped]
	if prev == nil or cur == nil or prev.id ~= cur.id then
		reset_diff_scroll(state)
	end
end

local function rebuild_rows(state: State, keep_row_id: string?)
	local prev = active_row(state)
	local rows = build_visible_rows(state.files, state.query, state.collapsed)
	state.rows = rows
	if #rows == 0 then
		state.cursor = 0
		reset_diff_scroll(state)
		return
	end
	if keep_row_id ~= nil then
		for i, row in rows do
			if row.id == keep_row_id then
				state.cursor = i
				if prev == nil or prev.id ~= row.id then
					reset_diff_scroll(state)
				end
				return
			end
		end
	end
	state.cursor = 1
	if prev == nil or prev.id ~= rows[1].id then
		reset_diff_scroll(state)
	end
end

local function step_file(state: State, dir: number)
	if #state.rows == 0 then
		return
	end
	local i = state.cursor + dir
	while i >= 1 and i <= #state.rows do
		if state.rows[i].kind == "file" then
			select_row(state, i)
			return
		end
		i += dir
	end
end

local function jump_to_parent_dir(state: State, parent_path: string?)
	if parent_path == nil then
		return
	end
	for i, row in state.rows do
		if row.id == parent_path then
			select_row(state, i)
			return
		end
	end
end

local function toggle_dir(state: State, dir_path: string, force_collapse: boolean?)
	if state.query ~= "" then
		return
	end
	local next_state = if force_collapse ~= nil then force_collapse else not (state.collapsed[dir_path] == true)
	state.collapsed[dir_path] = if next_state then true else nil
	rebuild_rows(state, dir_path)
end

local function load_files(state: State)
	state.list_seq += 1
	local seq = state.list_seq
	state.loading_files = true
	state.err = nil
	state.files = {}
	state.rows = {}
	state.cursor = 0
	reset_diff_scroll(state)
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
		rebuild_rows(state, "/")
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

local function open_current_target(state: State, cx: BlockCx)
	local row = active_row(state)
	if row == nil then
		return
	end
	if row.file ~= nil then
		cx:open(state.repo .. "/" .. row.file.path)
	elseif #row.scope_files > 0 then
		cx:open(state.repo .. "/" .. row.scope_files[1].path)
	end
end

local function copy_current_path(state: State, cx: BlockCx)
	local row = active_row(state)
	if row == nil then
		return
	end
	local path = if row.kind == "root" then state.repo else row.id
	cx:copy(path)
	cx:toast("info", "Copied path", path)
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
		if row.kind == "root" or row.kind == "dir" then
			local icon = if row.collapsed then "folder" else "folder-open"
			local count = row.file_count or 0
			table.insert(
				items,
				ui.node("item", {
					key = row.key,
					role = depth_role,
					label = { ui.span(row.name, if row.kind == "root" then "strong" else "muted strong") },
					value = { ui.span(tostring(count), "dim mono") },
					icon = icon,
					tone = if row.kind == "root" then "accent" else "muted",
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

local function build_diff_stream_cards(state: State, scope_files: { FileEntry }): { Node }
	local cards: { Node } = {}
	local used_bytes = 0
	local single_file = #scope_files == 1

	for i, entry in scope_files do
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
		local folded = is_card_folded(state, entry, single_file)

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
		elseif
			not single_file
			and used_bytes + #patch > STREAM_BUDGET_BYTES
			and i > 1
			and state.folded_cards[entry.path] ~= false
		then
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
				collapsible = not single_file,
				collapsed = folded,
			}, card_children)
		)
	end

	return cards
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
					help_row({ "j", "k", "up", "down" }, "Move across dirs & files (tree), or scroll line (diff)"),
					help_row({ "n", "p", "N" }, "Next / previous file (skip folders)"),
					help_row({ "h", "l", "left", "right" }, "Collapse / expand folder or jump to parent"),
					help_row({ "enter" }, "Toggle folder, or open file in editor"),
					help_row({ "g", "G" }, "Top / bottom of active panel"),
					help_row({ "ctrl+d", "ctrl+u" }, "Scroll diff half page down / up"),
					help_row({ "J", "K" }, "Scroll diff line down / up"),
					help_row({ "tab", "H", "L" }, "Switch focus between file tree and diff panel"),
					help_row({ "e" }, "Toggle file tree sidebar"),
					help_row({ "t", "/" }, "Filter files"),
					help_row({ "s" }, "Toggle side-by-side / unified diff"),
					help_row({ "S" }, "Switch staged / unstaged"),
					help_row({ "z" }, "Fold / expand large file cards in current view"),
					help_row({ "w" }, "Toggle line wrap"),
					help_row({ "y" }, "Copy selected file or folder path"),
					help_row({ "o" }, "Open file in editor"),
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
			cursor = 0,
			collapsed = {},
			folded_cards = {},
			patches = {},
			patch_lines = {},
			scroll_pct = 0,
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
		local row = active_row(state)
		local selected_id = if row ~= nil then LIST_ITEM_PREFIX .. row.key else nil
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
		elseif row == nil or #row.scope_files == 0 then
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
			stream_children = build_diff_stream_cards(state, row.scope_files)
		end

		local viewer_head_left: { Span | string } = {}
		local viewer_head_right: { Span | string } = {}
		if row ~= nil then
			if row.kind == "file" and row.file ~= nil then
				local f = row.file
				local _, _, badge_token = status_style(f.status)
				table.insert(viewer_head_left, ui.span(f.status, badge_token))
				table.insert(viewer_head_left, "  ")
				if f.old_path ~= nil then
					table.insert(viewer_head_left, ui.span(f.old_path .. " -> ", "muted path"))
				end
				table.insert(viewer_head_left, ui.span(f.path, "strong path"))
				if f.binary then
					table.insert(viewer_head_right, ui.span("binary", "muted"))
				else
					if (f.added or 0) > 0 then
						table.insert(viewer_head_right, ui.span("+" .. tostring(f.added), "success mono"))
					end
					if (f.removed or 0) > 0 then
						if #viewer_head_right > 0 then
							table.insert(viewer_head_right, " ")
						end
						table.insert(viewer_head_right, ui.span("-" .. tostring(f.removed), "error mono"))
					end
				end
			else
				local label = if row.kind == "root" then "/" else row.id .. "/"
				table.insert(viewer_head_left, ui.span(label, "strong path"))
				table.insert(viewer_head_left, "  ")
				table.insert(viewer_head_left, ui.span(tostring(#row.scope_files) .. " files", "muted mono"))
				if row.added > 0 then
					table.insert(viewer_head_right, ui.span("+" .. tostring(row.added), "success mono"))
				end
				if row.removed > 0 then
					if #viewer_head_right > 0 then
						table.insert(viewer_head_right, " ")
					end
					table.insert(viewer_head_right, ui.span("-" .. tostring(row.removed), "error mono"))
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
				.. (if state.focus == "diff" then "scroll" else "tree")
				.. "  n/p file  h/l fold  ^d/^u half-page  Tab panel  e tree  t filter  s "
				.. state.mode
				.. "  S side  y copy  o open  ? help  q quit"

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
					rebuild_rows(state, "/")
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
					rebuild_rows(state, "/")
				end
				state.searching = false
				cx:frame({ { "focus", tern.json.null } })
				return true
			elseif key.name == "enter" then
				state.searching = false
				cx:frame({ { "focus", tern.json.null } })
				return true
			elseif key.name == "backspace" then
				state.query = pop_utf8_char(state.query)
				rebuild_rows(state, nil)
				return true
			elseif key.name == "down" then
				select_row(state, state.cursor + 1)
				return true
			elseif key.name == "up" then
				select_row(state, state.cursor - 1)
				return true
			elseif key.text ~= nil and key.text ~= "" then
				local cleaned = string.gsub(key.text, "[\r\n]", "")
				if cleaned ~= "" then
					state.query = state.query .. cleaned
					rebuild_rows(state, nil)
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
				rebuild_rows(state, "/")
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
				select_row(state, state.cursor + 1)
			end
		elseif key.name == "up" or k == "k" then
			if state.focus == "diff" then
				scroll_diff(state, cx, "line-up")
			else
				select_row(state, state.cursor - 1)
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
				select_row(state, 1)
			end
		elseif key.name == "end" or k == "G" then
			if state.focus == "diff" then
				scroll_diff(state, cx, "end")
			else
				select_row(state, #state.rows)
			end
		elseif key.name == "left" or k == "h" then
			if state.focus == "tree" then
				local row = active_row(state)
				if row ~= nil then
					if (row.kind == "dir" or row.kind == "root") and not row.collapsed then
						toggle_dir(state, row.id, true)
					else
						jump_to_parent_dir(state, row.parent_dir)
					end
				end
			end
		elseif key.name == "right" or k == "l" then
			if state.focus == "tree" then
				local row = active_row(state)
				if row ~= nil and (row.kind == "dir" or row.kind == "root") then
					if row.collapsed then
						toggle_dir(state, row.id, false)
					else
						select_row(state, state.cursor + 1)
					end
				end
			end
		elseif key.name == "enter" then
			local row = active_row(state)
			if state.focus == "tree" and row ~= nil and (row.kind == "dir" or row.kind == "root") then
				toggle_dir(state, row.id, nil)
			else
				open_current_target(state, cx)
			end
		elseif k == "z" then
			local row = active_row(state)
			if row ~= nil then
				local single = #row.scope_files == 1
				for _, f in row.scope_files do
					state.folded_cards[f.path] = not is_card_folded(state, f, single)
				end
			end
		elseif k == "o" then
			open_current_target(state, cx)
		elseif k == "y" then
			copy_current_path(state, cx)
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
			local max_scroll = math.max(1, content_h - view_h)
			state.scroll_pct = math.clamp(math.floor((top / max_scroll) * 100 + 0.5), 0, 100)
		elseif ev.ev == "toggle" and type(ev.id) == "string" then
			local order_idx = tonumber(string.match(ev.id, "%.f(%d+)$"))
			local row = active_row(state)
			if order_idx ~= nil and row ~= nil then
				local entry = row.scope_files[order_idx]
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
					if row.kind == "dir" or row.kind == "root" then
						if ev.ev == "activate" or idx == state.cursor then
							toggle_dir(state, row.id, nil)
						else
							select_row(state, idx)
						end
					else
						select_row(state, idx)
						if ev.ev == "activate" then
							open_current_target(state, cx)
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
