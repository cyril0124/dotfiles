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
	collapsed: boolean?,
	added: number,
	removed: number,
	file: FileEntry?,
	scope_files: { FileEntry },
}

type Match = {
	file: FileEntry,
	line: string?,
	number: number?,
	first: number?,
	last: number?,
	card: number?,
}

type Search = {
	kind: "file" | "diff",
	query: string,
	editing: boolean,
	exact: boolean,
	fuzzy: boolean,
	matches: { Match },
	index: number,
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
	search: Search?,
	files: { FileEntry },
	rows: { VisibleRow },
	cursor: number,
	collapsed: { [string]: boolean },
	folded_cards: { [string]: boolean },
	patches: { [string]: string },
	patch_lines: { [string]: number },
	scroll_pct: number?,
	loading_files: boolean,
	not_a_repo: boolean,
	err: string?,
	stopped: boolean,
	list_seq: number,
}

local LIST_ITEM_PREFIX = "main.diff-split.sidebar.files."
local MATCH_LIMIT = 2000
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

local function match_range(text: string, query: string, fuzzy: boolean): (number?, number?)
	local first, last = string.find(text, query, 1, true)
	if first or not fuzzy then
		return first, last
	end
	local pos = 1
	for char in string.gmatch(query, utf8.charpattern) do
		local start, finish = string.find(text, char, pos, true)
		if not start or not finish then
			return nil, nil
		end
		first = first or start
		pos = finish + 1
	end
	return first, pos - 1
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
		-- diffnav mixes root entries but places descendants before files in their parent.
		if dir.path ~= "/" and a.kind ~= b.kind then
			return a.kind == "dir"
		end
		local left, right = string.lower(a.sort_key), string.lower(b.sort_key)
		if left == right then
			return a.sort_key < b.sort_key
		end
		return left < right
	end)
	return list
end

local function compact_directory(dir: TreeDir): TreeDir
	while #dir.files == 0 do
		local name, child = next(dir.dirs)
		if not child or next(dir.dirs, name) ~= nil then
			break
		end
		dir = child
	end
	return dir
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

local function build_visible_rows(files: { FileEntry }, collapsed: { [string]: boolean }): { VisibleRow }
	local root: TreeDir = {
		name = "/",
		path = "/",
		dirs = {},
		files = {},
		subtree_files = {},
		added = 0,
		removed = 0,
	}

	if #files == 0 then
		return {}
	end
	for _, entry in files do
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

	finalize_tree(root)

	local rows: { VisibleRow } = {}
	local root_collapsed = collapsed["/"] == true
	table.insert(rows, {
		kind = "root",
		key = "r1",
		id = "/",
		name = "/",
		depth = 0,
		collapsed = root_collapsed,
		added = root.added,
		removed = root.removed,
		file = nil,
		scope_files = root.subtree_files,
	})

	local function walk(dir: TreeDir, depth: number)
		for _, child in sorted_children(dir) do
			if child.kind == "dir" and child.dir ~= nil then
				local sub = compact_directory(child.dir)
				local label = if dir.path == "/" then sub.path else string.sub(sub.path, #dir.path + 2)
				local is_collapsed = collapsed[sub.path] == true
				local idx = #rows + 1
				table.insert(rows, {
					kind = "dir",
					key = "r" .. tostring(idx),
					id = sub.path,
					name = label,
					depth = depth,
					collapsed = is_collapsed,
					added = sub.added,
					removed = sub.removed,
					file = nil,
					scope_files = sub.subtree_files,
				})
				if not is_collapsed then
					walk(sub, depth + 1)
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
					collapsed = nil,
					added = f.added or 0,
					removed = f.removed or 0,
					file = f,
					scope_files = { f },
				})
			end
		end
	end

	if not root_collapsed then
		walk(root, 1)
	end

	return rows
end

local function patch_key(side: Side, path: string): string
	return side .. "\0" .. path
end

local function is_card_folded(state: State, entry: FileEntry, single_file: boolean, used_bytes: number): boolean
	if single_file or entry.binary then
		return false
	end
	local explicit = state.folded_cards[entry.path]
	if explicit ~= nil then
		return explicit
	end
	local key = patch_key(state.side, entry.path)
	local patch = state.patches[key] or ""
	local lines = state.patch_lines[key] or 0
	return lines > LARGE_FILE_LINES or #patch > LARGE_FILE_BYTES or used_bytes + #patch > STREAM_BUDGET_BYTES
end

local function reset_diff_scroll(state: State)
	state.scroll_pct = nil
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
		state.search = nil
		reset_diff_scroll(state)
	end
end

local function rebuild_rows(state: State, keep_row_id: string?)
	local prev = active_row(state)
	local rows = build_visible_rows(state.files, state.collapsed)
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

local function toggle_dir(state: State, dir_path: string)
	state.collapsed[dir_path] = if state.collapsed[dir_path] then nil else true
	rebuild_rows(state, dir_path)
end

local function load_files(state: State, keep_row_id: string?)
	state.search = nil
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
		rebuild_rows(state, keep_row_id or "/")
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

local function find_matches(state: State, search: Search)
	search.index = 1
	search.matches = {}
	local query = if search.exact then search.query else string.lower(search.query)
	if search.kind == "file" then
		for _, file in state.files do
			if match_range(string.lower(file.path), query, true) then
				table.insert(search.matches, { file = file })
			end
		end
		return
	end

	local row = active_row(state)
	if not row or query == "" then
		return
	end
	for card, file in row.scope_files do
		local patch = state.patches[patch_key(state.side, file.path)] or ""
		local old, new = 0, 0
		local in_hunk = false
		for line in string.gmatch(patch, "[^\n]+") do
			local prefix = string.sub(line, 1, 1)
			if prefix == "@" then
				local a, b = string.match(line, "^@@ %-(%d+)%S* %+(%d+)")
				old, new = tonumber(a) or 0, tonumber(b) or 0
				in_hunk = a ~= nil
			elseif in_hunk and (prefix == " " or prefix == "+" or prefix == "-") then
				local body = string.sub(line, 2)
				local first, last = match_range(if search.exact then body else string.lower(body), query, search.fuzzy)
				if first and last then
					table.insert(search.matches, {
						file = file,
						card = card,
						line = line,
						number = if prefix == "-" then old else new,
						first = first + 1,
						last = last + 1,
					})
					if #search.matches == MATCH_LIMIT then
						return
					end
				end
				if prefix ~= "+" then
					old += 1
				end
				if prefix ~= "-" then
					new += 1
				end
			end
		end
	end
end

local function reveal_match(state: State, search: Search, delta: number)
	if #search.matches == 0 then
		return
	end
	search.index = (search.index - 1 + delta) % #search.matches + 1
	local match = search.matches[search.index]
	if match.card then
		state.folded_cards[match.file.path] = false
		state.cx:frame({ { "reveal", scroll_container_id(state) .. ".f" .. tostring(match.card), "start" } })
	end
end

local function pick_file(state: State, file: FileEntry)
	state.search = nil
	state.show_tree = true
	state.focus = "tree"
	state.collapsed["/"] = nil
	for parent in state.collapsed do
		if string.sub(file.path, 1, #parent + 1) == parent .. "/" then
			state.collapsed[parent] = nil
		end
	end
	rebuild_rows(state, file.path)
end

local function search_key(state: State, search: Search, key: Key): boolean
	if key.name == "escape" or ((key.ctrl or key.meta) and key.name == "c") then
		state.search = nil
		return true
	end
	if not search.editing then
		local k = key.text or key.name
		if k == "n" or k == "N" or k == "p" then
			reveal_match(state, search, if k == "n" then 1 else -1)
			return true
		elseif k == "/" then
			search.editing = true
			return true
		end
		return false
	end
	if key.ctrl or key.meta then
		if key.name == "u" then
			search.query = ""
		elseif key.name == "s" and search.kind == "diff" then
			search.exact = not search.exact
		elseif key.name == "f" and search.kind == "diff" then
			search.fuzzy = not search.fuzzy
		else
			return false
		end
	elseif key.name == "enter" then
		local match = search.matches[search.index]
		if match and search.kind == "file" then
			pick_file(state, match.file)
		elseif match then
			search.editing = false
			reveal_match(state, search, 0)
		elseif search.query == "" then
			state.search = nil
		end
		return true
	elseif key.name == "up" or key.name == "down" then
		reveal_match(state, search, if key.name == "down" then 1 else -1)
		return true
	elseif key.name == "backspace" then
		search.query = pop_utf8_char(search.query)
	elseif key.text ~= nil then
		search.query ..= string.gsub(key.text, "[\r\n]", "")
	else
		return false
	end
	find_matches(state, search)
	return true
end

-- Tern items have no inline padding. The stylesheet sums eight bit tokens in data-role.
local function tree_depth_role(depth: number): string
	local role = "tree-d" .. tostring(depth) .. "-"
	local bit = 1
	while bit <= depth do
		if bit32.btest(depth, bit) then
			role ..= "b" .. tostring(bit) .. "-"
		end
		bit *= 2
	end
	return role
end

local function build_tree_items(state: State): { Node }
	local search = state.search
	if search and search.kind == "file" then
		local files: { Node } = {}
		for i, match in search.matches do
			local icon, tone = status_style(match.file.status)
			local directory, name = string.match(match.file.path, "^(.+)/([^/]+)$")
			table.insert(files, ui.node("item", {
				key = "p" .. tostring(i),
				label = name or match.file.path,
				detail = directory,
				icon = icon,
				tone = tone,
			}))
		end
		return files
	end
	local items: { Node } = {}
	for _, row in state.rows do
		local depth_role = tree_depth_role(math.min(row.depth, 255))
		if row.kind == "root" or row.kind == "dir" then
			local icon = if row.collapsed then "folder" else "folder-open"
			table.insert(
				items,
				ui.node("item", {
					key = row.key,
					role = depth_role,
					label = { ui.span(row.name, if row.kind == "root" then "strong" else "muted strong") },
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
		local folded = is_card_folded(state, entry, single_file, used_bytes)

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
		else
			used_bytes += #patch
			card_children = {
				ui.node("diff", {
					key = "d",
					actions = { line = "focus-diff" },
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
				collapsible = not single_file and not entry.binary,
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

local function tool(action: string, title: string, label: string?, icon: string?, disabled: boolean?): Node
	return ui.button(label, {
		key = action,
		role = "dv-tool",
		title = title,
		aria = title,
		size = "sm",
		icon = icon,
		disabled = disabled,
		actions = { click = action },
	})
end

local function start_search(state: State, kind: "file" | "diff")
	if not active_row(state) then
		return
	end
	local search: Search = {
		kind = kind,
		query = "",
		editing = true,
		fuzzy = false,
		exact = false,
		matches = {},
		index = 1,
	}
	state.search = search
	find_matches(state, search)
end

local function toggle_tree(state: State)
	state.search = nil
	state.show_tree = not state.show_tree
	state.focus = if state.show_tree then "tree" else "diff"
end

local function toggle_mode(state: State)
	state.mode = if state.mode == "split" then "unified" else "split"
end

local function refresh(state: State, switch_side: boolean)
	local row = active_row(state)
	if switch_side then
		state.side = if state.side == "staged" then "unstaged" else "staged"
		state.collapsed = {}
		state.folded_cards = {}
	end
	state.patches = {}
	state.patch_lines = {}
	load_files(state, if row and not switch_side then row.id else nil)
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
					help_row({ "j", "k", "↑", "↓" }, "Move in tree or scroll diff"),
					help_row({ "n", "p", "N" }, "Next / previous file or search hit"),
					help_row({ "h", "l", "Enter" }, "Collapse / expand / toggle directory"),
					help_row({ "g", "G" }, "First / last row"),
					help_row({ "Ctrl+d", "Ctrl+u" }, "Scroll half a page"),
					help_row({ "J", "K" }, "Scroll diff one line"),
					help_row({ "Tab", "H", "L" }, "Switch panel / tree / diff"),
					help_row({ "t" }, "Find file · Enter to jump"),
					help_row({ "/" }, "Search diff · Ctrl+S case · Ctrl+F fuzzy"),
					help_row({ "s", "S" }, "Switch layout / staged changes"),
					help_row({ "e", "w", "z" }, "Toggle tree / wrap / expand next card"),
					help_row({ "y", "o", "r" }, "Copy path / open file / refresh"),
					help_row({ "?", "F1" }, "Toggle help"),
					help_row({ "q", "Esc" }, "Close help, cancel search or quit"),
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
			search = nil,
			files = {},
			rows = {},
			cursor = 0,
			collapsed = {},
			folded_cards = {},
			patches = {},
			patch_lines = {},
			scroll_pct = nil,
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
		local search = state.search
		local picking = search ~= nil and search.kind == "file"
		if search and picking then
			selected_id = if #search.matches > 0 then LIST_ITEM_PREFIX .. "p" .. tostring(search.index) else nil
		end
		local max_lines = math.max(4, cx.rows - (if picking then 12 else 10))
		local side_head_role = if state.focus == "tree" then "dv-head-active" else "dv-head"
		local viewer_head_role = if state.focus == "diff" then "dv-head-active" else "dv-head"

		local side_button = tool("side", "Switch staged / unstaged (S)", string.upper(state.side))
		local sidebar_children: { Node } = {
			ui.node("row", { key = "side-head", role = side_head_role, gap = "xs", align = "center" }, {
				side_button,
				ui.node("text", { grow = 1, truncate = "end", spans = { ui.span(tostring(#state.files), "muted mono") } }),
				tool("refresh", "Refresh (r)", nil, "refresh"),
				tool("files", "Find file (t)", nil, "search", row == nil),
			}),
		}

		if picking and search then
			table.insert(sidebar_children, ui.node("row", { key = "picker", gap = "xs", align = "center" }, {
				ui.node("input", {
					key = "search",
					grow = 1,
					text = search.query,
					cursor = #search.query,
					placeholder = "Find file…",
				}),
				tool("cancel", "Close search (Esc)", nil, "x"),
			}))
		end

		local empty_label = if picking then "No matching files" else "No " .. state.side .. " changes"

		table.insert(
			sidebar_children,
			ui.node("list", {
				key = "files",
				selected = selected_id,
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
					title = "No " .. state.side .. " changes",
					text = "Press S to switch to " .. other_side .. ", or q / Esc to close.",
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
				table.insert(viewer_head_left, ui.span(tostring(#row.scope_files) .. (if #row.scope_files == 1 then " file" else " files"), "muted mono"))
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
			if state.scroll_pct ~= nil then
				table.insert(viewer_head_right, ui.span(tostring(state.scroll_pct) .. "%  ", "muted mono"))
			end
		else
			table.insert(viewer_head_left, ui.span(state.repo, "muted path"))
		end

		local header: { Node } = {
			tool("tree", "Toggle file tree (e)", nil, "sidebar"),
			ui.node("text", { grow = 1, truncate = "middle", spans = viewer_head_left }),
			ui.text(viewer_head_right),
		}
		if not state.show_tree and not picking then
			table.insert(header, side_button)
		end
		table.insert(header, tool("find", "Search diff (/)", nil, "search", row == nil))
		table.insert(header, tool("mode", "Switch layout (s)", state.mode))
		local viewer_children: { Node } = {
			ui.node("row", { key = "viewer-head", role = viewer_head_role, gap = "xs", align = "center" }, header),
		}
		if search and search.kind == "diff" then
			local count = #search.matches
			local mode = if search.fuzzy then "Fuzzy" else "Find"
			if search.exact then
				mode ..= " Aa"
			end
			local status = if search.query ~= "" then "No matches" else ""
			if count > 0 then
				status = tostring(search.index) .. "/" .. tostring(count) .. (if count == MATCH_LIMIT then "+" else "")
			end
			table.insert(viewer_children, ui.node("row", { key = "matches", gap = "xs", align = "center" }, {
				ui.node("input", {
					key = "find",
					grow = 1,
					text = search.query,
					cursor = #search.query,
					prompt = { ui.span(mode .. " " .. status .. "  ", "accent strong") },
					placeholder = "Search diff…",
				}),
				tool("prev", "Previous match", nil, "arrow-up", count == 0),
				tool("next", "Next match", nil, "arrow-down", count == 0),
				tool("cancel", "Close search (Esc)", nil, "x"),
			}))
			local hit = search.matches[search.index]
			if hit and hit.line and hit.first and hit.last then
				table.insert(viewer_children, ui.text({
					ui.span(hit.file.path .. ":" .. tostring(hit.number) .. "  ", "muted path"),
					ui.span(string.sub(hit.line, 1, hit.first - 1), "mono"),
					ui.span(string.sub(hit.line, hit.first, hit.last), "strong accent mono"),
					ui.span(string.sub(hit.line, hit.last + 1), "mono"),
				}))
			end
		end
		local search_lines = if search and search.kind == "diff" then 3 else 0
		local stream_lines = math.max(6, math.floor(cx.rows * 0.94) - 10 - search_lines)
		table.insert(viewer_children, ui.node("scroll", {
			key = "patch-scroll",
			grow = 1,
			gap = "sm",
			report = true,
			max = { h = tostring(stream_lines) .. "lines" },
		}, stream_children))
		local viewer = ui.node("col", { key = "viewer", role = "dv-viewer", grow = 1 }, viewer_children)

		local content: Node
		if state.show_tree or picking then
			content = ui.node("split", {
				key = "diff-split",
				grow = 1,
				sizes = { 0.28, 0.72 },
				min = { "24ch", "40ch" },
			}, { sidebar, viewer })
		else
			content = viewer
		end

		local dock_text = if state.show_help then "Esc  close help"
			elseif picking then "↑↓  move   Enter  select   Esc  cancel"
			elseif search and search.editing then "Ctrl+S  case   Ctrl+F  fuzzy   Enter  apply"
			elseif search then "n/N  match   /  edit   Esc  clear"
			else tostring(#state.files) .. (if #state.files == 1 then " file" else " files") .. "   +" .. tostring(total_add) .. "  -" .. tostring(total_del)
		local dock = ui.node("row", { justify = "between" }, {
			ui.node("text", { truncate = "end", spans = { ui.span(dock_text, "muted") } }),
			ui.text({ ui.span("F1 / ?  help", "muted") }),
		})

		return {
			main = ui.col({ content }),
			dock = dock,
			layer = if state.show_help then build_help_layer() else nil,
		}
	end,

	key = function(state: State, key: Key, cx: BlockCx): boolean?
		if key.alt then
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

		local search = state.search
		if search and (search_key(state, search, key) or search.editing) then
			return true
		end

		if key.ctrl or key.meta then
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
			start_search(state, if k == "t" then "file" else "diff")
			return true
		elseif k == "e" then
			toggle_tree(state)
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
		elseif key.name == "left" or k == "h" or key.name == "right" or k == "l" or key.name == "enter" then
			local row = active_row(state)
			if state.focus == "tree" and row and row.kind ~= "file" then
				local collapse = key.name == "left" or k == "h"
				if key.name == "enter" or collapse ~= row.collapsed then
					toggle_dir(state, row.id)
				end
			end
		elseif k == "z" then
			local row = active_row(state)
			if row and #row.scope_files > 1 then
				local used_bytes = 0
				for i, file in row.scope_files do
					if is_card_folded(state, file, false, used_bytes) then
						state.folded_cards[file.path] = false
						cx:frame({ { "reveal", scroll_container_id(state) .. ".f" .. tostring(i), "start" } })
						break
					end
					if not file.binary then
						used_bytes += #(state.patches[patch_key(state.side, file.path)] or "")
					end
				end
			end
		elseif k == "o" then
			open_current_target(state, cx)
		elseif k == "y" then
			copy_current_path(state, cx)
		elseif k == "s" then
			toggle_mode(state)
		elseif k == "S" then
			refresh(state, true)
		elseif k == "w" then
			state.wrap = not state.wrap
		elseif k == "r" then
			refresh(state, false)
		else
			return false
		end
		return true
	end,

	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if ev.ev == "action" then
			local action = ev.act
			if action == "close-help" then
				state.show_help = false
			elseif action == "files" or action == "find" then
				start_search(state, if action == "files" then "file" else "diff")
			elseif action == "cancel" then
				state.search = nil
			elseif action == "prev" or action == "next" then
				if state.search then
					reveal_match(state, state.search, if action == "next" then 1 else -1)
				end
			elseif action == "mode" then
				toggle_mode(state)
			elseif action == "tree" then
				toggle_tree(state)
			elseif action == "refresh" or action == "side" then
				refresh(state, action == "side")
			elseif action == "focus-diff" then
				state.focus = "diff"
			end
		elseif ev.ev == "focus" and state.search then
			state.search.editing = true
		elseif ev.ev == "scroll" and ev.id == scroll_container_id(state) and type(ev.value) == "table" then
			local top = tonumber(ev.value.top) or 0
			local view_h = if type(ev.value.view) == "table" then tonumber(ev.value.view.h) or 0 else 0
			local content_h = if type(ev.value.content) == "table" then tonumber(ev.value.content.h) or 0 else 0
			if content_h > 0 and view_h > 0 then
				state.scroll_pct = math.clamp(math.floor((top + view_h) * 100 / content_h + 0.5), 0, 100)
			end
		elseif ev.ev == "toggle" and type(ev.id) == "string" then
			local order_idx = tonumber(string.match(ev.id, "%.f(%d+)$"))
			local row = active_row(state)
			if order_idx ~= nil and row ~= nil then
				local entry = row.scope_files[order_idx]
				if entry ~= nil then
					state.focus = "diff"
					state.folded_cards[entry.path] = ev.collapsed == true
				end
			end
		elseif (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
			local search = state.search
			if search and search.kind == "file" then
				local i = tonumber(string.match(ev.item, "%.p(%d+)$"))
				if i and search.matches[i] then
					pick_file(state, search.matches[i].file)
				end
				return
			end
			local idx = tonumber(string.match(ev.item, "%.r(%d+)$"))
			if idx ~= nil then
				state.focus = "tree"
				local row = state.rows[idx]
				if ev.ev == "activate" then
					if row and row.kind == "file" and idx == state.cursor then
						open_current_target(state, cx)
					end
				elseif row and row.kind ~= "file" and idx == state.cursor then
					toggle_dir(state, row.id)
				elseif row then
					select_row(state, idx)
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
