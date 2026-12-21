--!strict

local active_confirm_pane: number? = nil
local token_seq = 0

local function next_token(cx: WindowCx): string
	token_seq += 1
	return cx:window_key() .. ":" .. tostring(math.floor(tern.now())) .. ":" .. tostring(token_seq)
end

local function pane_label(info: PaneInfo?): string
	if info == nil then
		return "pane"
	end
	if info.title ~= "" then
		return info.title .. " (#" .. tostring(info.pane) .. ")"
	end
	if info.program ~= nil and info.program ~= "" then
		return info.program .. " (#" .. tostring(info.pane) .. ")"
	end
	return "pane #" .. tostring(info.pane)
end

local function open_confirm(cx: WindowCx)
	local target = cx.session:focused()
	if target == nil then
		return
	end

	-- Closing the confirmation float itself should dismiss it directly.
	if active_confirm_pane ~= nil and target == active_confirm_pane then
		cx.layout:close(active_confirm_pane)
		return
	end

	if active_confirm_pane ~= nil and cx.session:pane(active_confirm_pane) ~= nil then
		cx.layout:focus(active_confirm_pane)
		return
	end

	local info = cx.session:pane(target)
	local host_id = cx.hosts:current().id
	local token = next_token(cx)
	local label = pane_label(info)

	local confirm_pane = cx:new_block("pane-close.confirm", { token, label }, "beside")
	if confirm_pane == nil then
		cx:toast("error", "Pane Close", "pane-close.confirm block unavailable on current host")
		return
	end

	active_confirm_pane = confirm_pane
	cx.layout:float(confirm_pane, target, "tr", { focus = true, size = { 44, 10 } })

	cx.hosts:send(host_id, { op = "wait_result", token = token }, { timeout_ms = 600000 })
		:next(function(answer: any, _err: string?, fresh_cx: WindowCx?)
			if active_confirm_pane == confirm_pane then
				active_confirm_pane = nil
			end
			if fresh_cx == nil then
				return
			end
			if fresh_cx.session:pane(confirm_pane) ~= nil then
				fresh_cx.layout:close(confirm_pane)
			end
			if type(answer) == "table" and answer.confirmed == true and fresh_cx.session:pane(target) ~= nil then
				fresh_cx.layout:close(target)
			end
		end)
end

tern.on("pane_closed", function(ev: PaneLifecycleEvent, _cx: WindowCx)
	if active_confirm_pane ~= nil and ev.pane == active_confirm_pane then
		active_confirm_pane = nil
	end
end)

tern.command({
	id = "open",
	title = "Close Pane (Confirm y/n)",
	description = "Open floating confirmation dialog before closing the focused pane.",
	icon = "warning",
	run = open_confirm,
})

tern.override("close_pane", function(cx: WindowCx): boolean?
	local focused = cx.session:focused()
	if focused == nil then
		return false
	end
	if active_confirm_pane ~= nil and focused == active_confirm_pane then
		return false
	end
	local info = cx.session:pane(focused)
	if info ~= nil and info.block == "pane-close.confirm" then
		return false
	end
	open_confirm(cx)
	return true
end)
