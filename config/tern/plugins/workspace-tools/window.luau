--!strict

local function current_tab_and_peers(cx: WindowCx): (TabInfo?, { TabInfo })
	local focused = cx.session:focused()
	if focused == nil then
		return nil, {}
	end
	local tab_id = cx.session:tab_of(focused)
	if tab_id == nil then
		return nil, {}
	end

	local all_tabs = cx.session:tabs()
	local current: TabInfo? = nil
	for _, t in all_tabs do
		if t.id == tab_id then
			current = t
			break
		end
	end
	if current == nil then
		return nil, {}
	end

	local peers: { TabInfo } = {}
	for _, t in all_tabs do
		if t.session == current.session then
			table.insert(peers, t)
		end
	end
	table.sort(peers, function(a: TabInfo, b: TabInfo): boolean
		return a.position < b.position
	end)
	return current, peers
end

local function move_tab(cx: WindowCx, where: "left" | "right" | "head" | "tail")
	local current, peers = current_tab_and_peers(cx)
	if current == nil or #peers < 2 then
		return
	end
	local target_pos = current.position
	if where == "left" then
		target_pos = math.max(1, current.position - 1)
	elseif where == "right" then
		target_pos = math.min(#peers, current.position + 1)
	elseif where == "head" then
		target_pos = 1
	elseif where == "tail" then
		target_pos = #peers
	end
	if target_pos ~= current.position then
		cx.layout:order_tab(current.id, target_pos)
	end
end

local function cycle_agent(cx: WindowCx, step: number)
	local agents = cx.agents:list()
	if #agents == 0 then
		cx:toast("info", "No active agents")
		return
	end
	table.sort(agents, function(a: AgentBlock, b: AgentBlock): boolean
		return a.pane < b.pane
	end)

	local focused = cx.session:focused()
	local idx = 0
	for i, a in agents do
		if a.pane == focused then
			idx = i
			break
		end
	end

	local next_idx = if idx == 0
		then (if step > 0 then 1 else #agents)
		else ((idx - 1 + step) % #agents) + 1
	cx.layout:focus(agents[next_idx].pane)
end

local function cycle_session(cx: WindowCx, step: number)
	local sessions = cx.sessions:list()
	if #sessions < 2 then
		return
	end
	local cur = cx.sessions:current()
	local idx = 1
	for i, s in sessions do
		if s.id == cur.id then
			idx = i
			break
		end
	end
	local next_idx = ((idx - 1 + step) % #sessions) + 1
	cx.sessions:switch(sessions[next_idx].id)
end

local function resolve_tiled_owner(cx: WindowCx, pane_id: number): number
	local tab = cx.session:tab_of(pane_id)
	if tab == nil then
		return pane_id
	end
	local layout = cx.session:layout(tab)
	if layout == nil then
		return pane_id
	end
	for _, f in layout.floats do
		if f.pane == pane_id then
			return f.over
		end
	end
	return pane_id
end

local function open_float_command(cx: WindowCx, command: string?, size: { number })
	local focused = cx.session:focused()
	if focused == nil then
		return
	end
	local info = cx.session:pane(focused)
	local cwd = if info ~= nil and info.cwd ~= nil and info.cwd ~= "" then info.cwd else nil
	local owner = resolve_tiled_owner(cx, focused)
	local launch: Launch = { cwd = cwd, command = command }
	local pane = cx.layout:split(owner, "right", launch, { focus = true })
	if pane == nil then
		return
	end
	cx.layout:float(pane, owner, "br", { focus = true, size = size })
	cx.layout:focus(pane)
end

local DIFF_BLOCK_KIND = "workspace-tools.diff-viewer"

local function has_side_changes(status: GitStatus, side: "staged" | "unstaged"): boolean
	if side == "staged" then
		return #status.staged > 0
	end
	for _, f in status.unstaged do
		if f.unstaged ~= "untracked" and f.unstaged ~= "?" then
			return true
		end
	end
	return false
end

local function open_native_diff(cx: WindowCx, side: "staged" | "unstaged")
	if cx.session:focused() == nil then
		return
	end
	cx.git:repo("@focused"):next(function(repo: GitRepo?, _repo_err: string?, repo_cx: WindowCx?)
		if repo_cx == nil then
			return
		end
		if repo == nil then
			repo_cx:toast("info", "Not a git repository.")
			return
		end
		local root = repo.root
		repo_cx.git:status(repo):next(function(status: GitStatus?, status_err: string?, status_cx: WindowCx?)
			if status_cx == nil then
				return
			end
			if status == nil then
				status_cx:toast("error", "Git status failed", status_err)
				return
			end
			if not has_side_changes(status, side) then
				status_cx:toast("info", if side == "staged" then "No staged changes." else "No unstaged changes.")
				return
			end
			if status_cx:new_block(DIFF_BLOCK_KIND, { root, side }, "over") == nil then
				status_cx:toast("error", "Diff viewer block is not loaded", "Run: tern plugin reload workspace-tools")
			end
		end)
	end)
end

type BlockChoice = PickItem & {
	command: string,
	is_shell: boolean?,
}

type OpenMode = "tab" | "down" | "right"

local BLOCK_ITEMS: { BlockChoice } = {
	{ label = "Shell", detail = "Terminal shell", icon = "terminal", command = "new_tab", is_shell = true },
	{ label = "Agent", detail = "AI coding agent", icon = "sparkle", command = "new_agent_block" },
	{ label = "Browser", detail = "Web browser", icon = "globe", command = "new_browser_block" },
	{ label = "Git", detail = "Repository diff and history", icon = "branch", command = "new_git_block" },
	{ label = "Note", detail = "Markdown note", icon = "note", command = "new_note" },
	{ label = "Board", detail = "Kanban task board", icon = "kanban", command = "new_board_block" },
	{ label = "Canvas", detail = "Whiteboard canvas", icon = "canvas", command = "new_canvas_block" },
	{ label = "Notebook", detail = "Interactive notebook", icon = "code", command = "new_notebook" },
	{ label = "Database", detail = "In-memory SQLite", icon = "database", command = "new_memory_database" },
	{ label = "Task Manager", detail = "Process monitor", icon = "activity", command = "new_task_manager_block" },
	{ label = "Screen", detail = "Screen sharing", icon = "monitor", command = "new_screen_block" },
}

local function open_choice(cx: WindowCx, choice: BlockChoice, mode: OpenMode)
	if choice.is_shell then
		if mode == "tab" then
			cx:command("new_tab")
		elseif mode == "down" then
			cx:command("split_down")
		else
			cx:command("split_right")
		end
		return
	end

	local focused = cx.session:focused()
	local owner = if focused ~= nil then resolve_tiled_owner(cx, focused) else nil
	local before_tabs = #cx.session:tabs()
	local before_panes: { [number]: boolean } = {}
	for _, p in cx.session:panes() do
		before_panes[p.pane] = true
	end

	cx:command(choice.command)

	local created: number? = nil
	for _, p in cx.session:panes() do
		if not before_panes[p.pane] then
			created = p.pane
			break
		end
	end
	if created == nil then
		return
	end

	if mode == "tab" then
		if #cx.session:tabs() == before_tabs then
			cx.layout:move_to_new_tab(created, nil, { focus = true })
		end
	elseif owner ~= nil and created ~= owner then
		cx.layout:move(created, owner, mode, { focus = true })
	end
end

local function open_block_picker(cx: WindowCx, mode: OpenMode)
	local placeholder = if mode == "tab"
		then "New tab…"
		elseif mode == "down" then "Split down…"
		else "Split right…"
	local icon = if mode == "tab"
		then "plus"
		elseif mode == "down" then "split-down"
		else "split"
	local action = if mode == "tab"
		then "open tab"
		elseif mode == "down" then "split down"
		else "split right"

	cx:pick({
		placeholder = placeholder,
		icon = icon,
		action = action,
		items = BLOCK_ITEMS,
	}):next(function(choice: PickItem?, _err: string?, fresh_cx: WindowCx?)
		if choice ~= nil and fresh_cx ~= nil then
			open_choice(fresh_cx, choice :: BlockChoice, mode)
		end
	end)
end

tern.command({
	id = "new-tab-picker",
	title = "New Tab…",
	description = "Pick a block type (Shell, Agent, Browser, Git, ...) and open it in a new tab.",
	icon = "plus",
	run = function(cx: WindowCx)
		open_block_picker(cx, "tab")
	end,
})

tern.command({
	id = "split-down-picker",
	title = "Split Down…",
	description = "Pick a block type (Shell, Agent, Browser, Git, ...) and split it below.",
	icon = "split-down",
	run = function(cx: WindowCx)
		open_block_picker(cx, "down")
	end,
})

tern.command({
	id = "split-right-picker",
	title = "Split Right…",
	description = "Pick a block type (Shell, Agent, Browser, Git, ...) and split it to the right.",
	icon = "split",
	run = function(cx: WindowCx)
		open_block_picker(cx, "right")
	end,
})

tern.command({
	id = "move-tab-left",
	title = "Move Tab Left",
	icon = "columns",
	run = function(cx: WindowCx)
		move_tab(cx, "left")
	end,
})

tern.command({
	id = "move-tab-right",
	title = "Move Tab Right",
	icon = "columns",
	run = function(cx: WindowCx)
		move_tab(cx, "right")
	end,
})

tern.command({
	id = "move-tab-head",
	title = "Move Tab to Start",
	icon = "columns",
	run = function(cx: WindowCx)
		move_tab(cx, "head")
	end,
})

tern.command({
	id = "move-tab-tail",
	title = "Move Tab to End",
	icon = "columns",
	run = function(cx: WindowCx)
		move_tab(cx, "tail")
	end,
})

tern.command({
	id = "next-agent",
	title = "Next Agent",
	icon = "sparkle",
	run = function(cx: WindowCx)
		cycle_agent(cx, 1)
	end,
})

tern.command({
	id = "prev-agent",
	title = "Previous Agent",
	icon = "sparkle",
	run = function(cx: WindowCx)
		cycle_agent(cx, -1)
	end,
})

tern.command({
	id = "next-session",
	title = "Next Session",
	icon = "folder",
	run = function(cx: WindowCx)
		cycle_session(cx, 1)
	end,
})

tern.command({
	id = "prev-session",
	title = "Previous Session",
	icon = "folder",
	run = function(cx: WindowCx)
		cycle_session(cx, -1)
	end,
})

tern.command({
	id = "scratch-float",
	title = "Scratch Terminal (Float)",
	icon = "terminal",
	run = function(cx: WindowCx)
		open_float_command(cx, nil, { 0.8, 0.8 })
	end,
})

tern.command({
	id = "diff-staged",
	title = "Git Diff Staged (Native)",
	icon = "branch",
	run = function(cx: WindowCx)
		open_native_diff(cx, "staged")
	end,
})

tern.command({
	id = "diff-unstaged",
	title = "Git Diff Unstaged (Native)",
	icon = "branch",
	run = function(cx: WindowCx)
		open_native_diff(cx, "unstaged")
	end,
})
