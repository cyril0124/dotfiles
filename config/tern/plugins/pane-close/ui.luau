--!strict

-- Default to "no" so accidental Enter never closes a pane.
local choice: "yes" | "no" = "no"
local settled = false

local function render_buttons(ui: PaneUI)
	ui.classes("yes", if choice == "yes" then "pc-btn pc-yes pc-selected" else "pc-btn pc-yes")
	ui.classes("no", if choice == "no" then "pc-btn pc-no pc-selected" else "pc-btn pc-no")
end

local function decide(ui: PaneUI, answer: "yes" | "no")
	if settled then
		return
	end
	settled = true
	ui.send("confirm", "decision", answer)
end

local function select_choice(ui: PaneUI, next_choice: "yes" | "no")
	choice = next_choice
	render_buttons(ui)
	ui.focus(next_choice)
end

return {
	mount = function(ui: PaneUI, model: any)
		choice = "no"
		settled = false

		local label = if type(model) == "table" and type(model.label) == "string" and model.label ~= ""
			then model.label
			else "focused pane"

		ui.el("backdrop", "", "div")
		ui.classes("backdrop", "pc-backdrop")

		ui.el("card", "backdrop", "div")
		ui.classes("card", "pc-card")
		ui.attr("card", "tabindex", "0")

		ui.el("title", "card", "div")
		ui.classes("title", "pc-title")
		ui.text("title", "Close this pane?")

		ui.el("target", "card", "div")
		ui.classes("target", "pc-target")
		ui.text("target", label)

		ui.el("actions", "card", "div")
		ui.classes("actions", "pc-actions")

		ui.el("yes", "actions", "button")
		ui.attr("yes", "type", "button")
		ui.text("yes", "Yes (y)")

		ui.el("no", "actions", "button")
		ui.attr("no", "type", "button")
		ui.text("no", "No (n)")

		ui.el("hint", "card", "div")
		ui.classes("hint", "pc-hint")
		ui.text("hint", "y confirm · n/Esc cancel · h/l/Tab switch · Enter")

		render_buttons(ui)

		ui.bind("backdrop", "click")
		ui.bind("yes", "click")
		ui.bind("no", "click")
		ui.bind("yes", "focus")
		ui.bind("no", "focus")

		ui.shortcut("card", "y", "yes")
		ui.shortcut("card", "shift+y", "yes")
		ui.shortcut("card", "n", "no")
		ui.shortcut("card", "shift+n", "no")
		ui.shortcut("card", "q", "no")
		ui.shortcut("card", "escape", "no")
		ui.shortcut("card", "left", "select_yes")
		ui.shortcut("card", "h", "select_yes")
		ui.shortcut("card", "right", "select_no")
		ui.shortcut("card", "l", "select_no")
		ui.shortcut("card", "enter", "submit")

		ui.focus("no")
		ui.after(0, function(u: PaneUI)
			if not settled then
				u.focus(choice)
			end
		end, "card")
	end,

	update = function(ui: PaneUI, model: any)
		if type(model) == "table" and type(model.label) == "string" and model.label ~= "" then
			ui.text("target", model.label)
		end
	end,

	event = function(ui: PaneUI, ev: PaneEvent)
		if ev.ev == "click" then
			if ev.key == "backdrop" and ev.target == "backdrop" then
				decide(ui, "no")
			elseif ev.key == "yes" then
				decide(ui, "yes")
			elseif ev.key == "no" then
				decide(ui, "no")
			end
		elseif ev.ev == "focus" then
			if ev.key == "yes" then
				choice = "yes"
				render_buttons(ui)
			elseif ev.key == "no" then
				choice = "no"
				render_buttons(ui)
			end
		elseif ev.ev == "shortcut" then
			if ev.value == "yes" then
				decide(ui, "yes")
			elseif ev.value == "no" then
				decide(ui, "no")
			elseif ev.value == "select_yes" then
				select_choice(ui, "yes")
			elseif ev.value == "select_no" then
				select_choice(ui, "no")
			elseif ev.value == "submit" then
				decide(ui, choice)
			end
		end
	end,
}
