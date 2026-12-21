--!strict

local MOUNT_ID = "confirm"
local pending_target: number? = nil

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

local function close_modal()
	pending_target = nil
	tern.ui.unmount(MOUNT_ID)
end

local function open_confirm(cx: WindowCx)
	local target = cx.session:focused()
	if target == nil then
		return
	end

	-- Pressing close again while the modal is open dismisses it.
	if pending_target ~= nil then
		close_modal()
		return
	end

	local info = cx.session:pane(target)
	pending_target = target

	tern.ui.mount(MOUNT_ID, {
		ui = "main",
		slot = "overlay.modal",
		model = { label = pane_label(info) },
		event = function(ev: { key: string, ev: string, value: string, [string]: any }, fresh_cx: WindowCx)
			if ev.ev ~= "decision" then
				return
			end
			local pane_to_close = pending_target
			close_modal()
			if ev.value == "yes" and pane_to_close ~= nil and fresh_cx.session:pane(pane_to_close) ~= nil then
				fresh_cx.layout:close(pane_to_close)
			end
		end,
		closed = function(_reason: "dismissed" | "detached" | "failed", _err: string?, _fresh_cx: WindowCx)
			pending_target = nil
		end,
	})
end

tern.command({
	id = "open",
	title = "Close Pane (Confirm y/n)",
	description = "Open modal confirmation dialog before closing the focused pane.",
	icon = "warning",
	run = open_confirm,
})

tern.override("close_pane", function(cx: WindowCx): boolean?
	if cx.session:focused() == nil then
		return false
	end
	open_confirm(cx)
	return true
end)
