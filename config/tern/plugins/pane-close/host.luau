--!strict

type ConfirmState = {
	token: string,
	target_label: string,
	-- Default to No so accidental Enter never closes a pane.
	choice: "yes" | "no",
	settled: boolean,
}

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
		return { confirmed = false }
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
	return { confirmed = false }
end)

local function finish(state: ConfirmState, confirmed: boolean, cx: BlockCx)
	if not state.settled then
		state.settled = true
		deliver(state.token, { confirmed = confirmed })
	end
	cx:exit(0)
end

local def: BlockDef<ConfirmState> = {
	font = "sans",
	init = function(_cx: BlockCx, args: { string }, _saved: any): ConfirmState
		local token = args[1] or "default"
		local label = if type(args[2]) == "string" and args[2] ~= "" then args[2] else "focused pane"
		return {
			token = token,
			target_label = label,
			choice = "no",
			settled = false,
		}
	end,

	unmount = function(state: ConfirmState, _cx: BlockCx)
		if not state.settled then
			state.settled = true
			deliver(state.token, { confirmed = false })
		end
	end,

	title = function(_state: ConfirmState): string?
		return "Close Pane?"
	end,

	view = function(state: ConfirmState, _cx: BlockCx): BlockView
		local ui = tern.ui

		local yes_btn = ui.button("Yes", {
			variant = if state.choice == "yes" then "danger" else "default",
			keys = { "y" },
			actions = { click = "yes" },
		})
		local no_btn = ui.button("No", {
			variant = if state.choice == "no" then "primary" else "default",
			keys = { "n" },
			actions = { click = "no" },
		})

		return {
			main = ui.col({
				ui.card("Close this pane?", {
					ui.text({ ui.span(state.target_label, "bold") }),
					ui.row({ yes_btn, no_btn }),
				}, { icon = "warning" }),
			}),
			dock = ui.col({
				ui.text({ ui.span("y confirm · n/Esc cancel · h/l/Tab switch · Enter", "muted") }),
			}),
		}
	end,

	key = function(state: ConfirmState, key: Key, cx: BlockCx): boolean?
		if key.name == "y" then
			finish(state, true, cx)
			return true
		elseif key.name == "n" or key.name == "escape" or key.name == "q" then
			finish(state, false, cx)
			return true
		elseif key.name == "left" or key.name == "h" then
			state.choice = "yes"
			return true
		elseif key.name == "right" or key.name == "l" then
			state.choice = "no"
			return true
		elseif key.name == "tab" then
			state.choice = if state.choice == "yes" then "no" else "yes"
			return true
		elseif key.name == "enter" then
			finish(state, state.choice == "yes", cx)
			return true
		end
		return false
	end,

	event = function(state: ConfirmState, ev: UiEvent, cx: BlockCx)
		if ev.ev == "action" then
			if ev.act == "yes" then
				finish(state, true, cx)
			elseif ev.act == "no" then
				finish(state, false, cx)
			end
		end
	end,
}

tern.block.define("confirm", def)
