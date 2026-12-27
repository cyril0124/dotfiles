--!strict

local ui = tern.ui

type Side = "staged" | "unstaged"
type DiffMode = "auto" | "split" | "unified"

type FileEntry = {
	path: string,
	old_path: string?,
	added: number?,
	removed: number?,
	binary: boolean,
}

type State = {
	cx: BlockCx,
	repo: string,
	side: Side,
	mode: DiffMode,
	wrap: boolean,
	files: { FileEntry },
	selected: number,
	patches: { [string]: string },
	loading_files: boolean,
	loading_patch: boolean,
	not_a_repo: boolean,
	err: string?,
	stopped: boolean,
	list_seq: number,
	patch_seq: number,
}

local LIST_ITEM_PREFIX = "main.diff-split.sidebar.files.f"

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
				added = if binary then nil else tonumber(add_str),
				removed = if binary then nil else tonumber(del_str),
				binary = binary,
			})
		end
	end
	return entries
end

local function split_path(path: string): (string, string?)
	local dir, base = string.match(path, "^(.+)/([^/]+)$")
	if base ~= nil then
		return base, dir
	end
	return path, nil
end

local function patch_key(side: Side, path: string): string
	return side .. "\0" .. path
end

local function load_patch(state: State, entry: FileEntry)
	if entry.binary then
		state.loading_patch = false
		state.cx:render()
		return
	end
	local key = patch_key(state.side, entry.path)
	if state.patches[key] ~= nil then
		state.loading_patch = false
		state.cx:render()
		return
	end
	state.patch_seq += 1
	local seq = state.patch_seq
	state.loading_patch = true
	state.cx:render()

	local argv: { string } = { "git", "diff" }
	if state.side == "staged" then
		table.insert(argv, "--staged")
	end
	table.insert(argv, "--no-color")
	table.insert(argv, "--ignore-submodules=dirty")
	table.insert(argv, "--")
	if entry.old_path ~= nil then
		table.insert(argv, entry.old_path)
	end
	table.insert(argv, entry.path)

	tern.process.run(argv, { cwd = state.repo, timeout_ms = 10000 }, function(res: ProcessResult)
		if state.stopped or seq ~= state.patch_seq then
			return
		end
		state.loading_patch = false
		if res.status ~= 0 then
			state.err = if res.stderr ~= "" then res.stderr else "git diff failed"
		else
			state.err = nil
			state.patches[key] = res.stdout
		end
		state.cx:render()
	end)
end

local function load_files(state: State)
	state.list_seq += 1
	local seq = state.list_seq
	state.loading_files = true
	state.loading_patch = false
	state.err = nil
	state.files = {}
	state.selected = 1
	state.cx:render()

	local argv: { string } = { "git", "diff" }
	if state.side == "staged" then
		table.insert(argv, "--staged")
	end
	table.insert(argv, "--numstat")
	table.insert(argv, "-z")
	table.insert(argv, "--ignore-submodules=dirty")

	tern.process.run(argv, { cwd = state.repo, timeout_ms = 10000 }, function(res: ProcessResult)
		if state.stopped or seq ~= state.list_seq then
			return
		end
		state.loading_files = false
		if res.status ~= 0 then
			state.err = if res.stderr ~= "" then res.stderr else "git diff --numstat failed"
			state.cx:render()
			return
		end
		state.files = parse_numstat_z(res.stdout)
		state.selected = 1
		if #state.files > 0 then
			load_patch(state, state.files[1])
		else
			state.cx:render()
		end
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

local function select_index(state: State, idx: number)
	if #state.files == 0 then
		return
	end
	local clamped = math.clamp(idx, 1, #state.files)
	if clamped == state.selected then
		return
	end
	state.selected = clamped
	load_patch(state, state.files[clamped])
end

local function open_current_file(state: State, cx: BlockCx)
	local entry = state.files[state.selected]
	if entry == nil then
		return
	end
	cx:open(state.repo .. "/" .. entry.path)
end

local function build_file_items(state: State): { Node }
	local items: { Node } = {}
	for i, entry in state.files do
		local base, dir = split_path(entry.path)
		local value: { Span | string } = {}
		if entry.binary then
			table.insert(value, ui.span("bin", "muted"))
		else
			if (entry.added or 0) > 0 then
				table.insert(value, ui.span("+" .. tostring(entry.added), "success mono"))
			end
			if (entry.removed or 0) > 0 then
				if #value > 0 then
					table.insert(value, " ")
				end
				table.insert(value, ui.span("-" .. tostring(entry.removed), "error mono"))
			end
		end
		table.insert(
			items,
			ui.node("item", {
				key = "f" .. tostring(i),
				label = base,
				detail = dir,
				value = value,
				icon = "file-code",
			})
		)
	end
	return items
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
		local mode: DiffMode = if type(saved) == "table"
				and (saved.mode == "auto" or saved.mode == "split" or saved.mode == "unified")
			then saved.mode
			else "auto"
		local wrap = if type(saved) == "table" and type(saved.wrap) == "boolean" then saved.wrap else true

		local state: State = {
			cx = cx,
			repo = start_cwd,
			side = raw_side :: Side,
			mode = mode,
			wrap = wrap,
			files = {},
			selected = 1,
			patches = {},
			loading_files = true,
			loading_patch = false,
			not_a_repo = false,
			err = nil,
			stopped = false,
			list_seq = 0,
			patch_seq = 0,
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

		local entry = state.files[state.selected]
		local selected_id = if entry ~= nil then LIST_ITEM_PREFIX .. tostring(state.selected) else nil
		local max_lines = math.max(8, cx.rows - 6)

		local sidebar = ui.node("col", { key = "sidebar" }, {
			ui.text({
				ui.span(if state.side == "staged" then "STAGED" else "UNSTAGED", "strong accent"),
				ui.span("  " .. tostring(#state.files) .. " files", "muted"),
			}),
			ui.node("list", {
				key = "files",
				selected = selected_id,
				max = { lines = max_lines },
				empty = { ui.span("No " .. state.side .. " changes", "muted") },
			}, build_file_items(state)),
		})

		local body: Node
		if state.err ~= nil then
			body = ui.node("empty", { key = "patch", grow = 1, tone = "error", title = "Git diff failed", text = state.err })
		elseif state.loading_files or state.loading_patch then
			body = ui.progress(nil, "Loading diff…")
		elseif entry == nil then
			local other_side = if state.side == "staged" then "unstaged" else "staged"
			body = ui.node("empty", {
				key = "patch",
				grow = 1,
				icon = "branch",
				title = "No " .. state.side .. " changes",
				text = "Press s to switch to " .. other_side .. ", or q / Esc to close.",
			})
		elseif entry.binary then
			body = ui.node("empty", {
				key = "patch",
				grow = 1,
				icon = "file",
				title = "Binary file",
				text = entry.path,
			})
		else
			local patch = state.patches[patch_key(state.side, entry.path)] or ""
			body = ui.node("diff", {
				key = "patch",
				text = patch,
				path = entry.path,
				mode = state.mode,
				wrap = state.wrap,
				actions = { line = "open-line" },
			})
		end

		local header_path = if entry ~= nil
			then (if entry.old_path ~= nil then entry.old_path .. " -> " .. entry.path else entry.path)
			else state.repo
		local viewer = ui.node("col", { key = "viewer", grow = 1 }, {
			ui.text({ ui.span(header_path, "strong path") }),
			ui.node("scroll", { key = "patch-scroll", grow = 1 }, { body }),
		})

		local split = ui.node("split", {
			key = "diff-split",
			grow = 1,
			sizes = { 0.28, 0.72 },
			min = { "22ch", "40ch" },
		}, { sidebar, viewer })

		local dock = ui.col({
			ui.text({
				ui.span("j/k file  s side  m mode(" .. state.mode .. ")  w wrap  e edit  r refresh  q close", "muted"),
			}),
		})

		return { main = ui.col({ split }), dock = dock }
	end,

	key = function(state: State, key: Key, cx: BlockCx): boolean?
		if key.ctrl or key.alt or key.meta then
			return false
		end
		local k = key.text or key.name
		if key.name == "escape" or k == "q" then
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
		elseif key.name == "down" or k == "j" then
			select_index(state, state.selected + 1)
		elseif key.name == "up" or k == "k" then
			select_index(state, state.selected - 1)
		elseif key.name == "home" or k == "g" then
			select_index(state, 1)
		elseif key.name == "end" or k == "G" then
			select_index(state, #state.files)
		elseif key.name == "tab" or k == "s" then
			state.side = if state.side == "staged" then "unstaged" else "staged"
			load_files(state)
		elseif k == "m" then
			state.mode = if state.mode == "auto" then "split" elseif state.mode == "split" then "unified" else "auto"
		elseif k == "w" then
			state.wrap = not state.wrap
		elseif k == "r" then
			state.patches = {}
			load_files(state)
		elseif k == "e" or key.name == "enter" then
			open_current_file(state, cx)
		else
			return false
		end
		return true
	end,

	event = function(state: State, ev: UiEvent, cx: BlockCx)
		if (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
			local idx = tonumber(string.match(ev.item, "%.f(%d+)$"))
			if idx ~= nil then
				select_index(state, idx)
				if ev.ev == "activate" then
					open_current_file(state, cx)
				end
			end
		elseif ev.ev == "action" and ev.act == "open-line" then
			open_current_file(state, cx)
		end
	end,

	save = function(state: State): any
		return { repo = state.repo, side = state.side, mode = state.mode, wrap = state.wrap }
	end,

	unmount = function(state: State)
		state.stopped = true
	end,
})
