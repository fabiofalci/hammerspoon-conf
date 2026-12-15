require("shortcuts")
require("raycast")
-- require("menubars")

-- Focus-task menubar (calcurse apts), ⌃⌥⌘T starts/switches a task
local taskMenubar = require("task_menubar").start()
hs.hotkey.bind({ "cmd", "alt", "ctrl" }, "T", taskMenubar.chooseTask)

---@diagnostic disable-next-line: undefined-global
local hs = hs

caffeine = hs.menubar.new()
function setCaffeineDisplay(state)
	if state then
		caffeine:setTitle("A")
	else
		caffeine:setTitle("S")
	end
end

function caffeineClicked()
	setCaffeineDisplay(hs.caffeinate.toggle("displayIdle"))
end

if caffeine then
	caffeine:setClickCallback(caffeineClicked)
	setCaffeineDisplay(hs.caffeinate.get("displayIdle"))
end

hs.loadSpoon("SimpleWindowManager")
hs.window.animationDuration = 0
spoon.SimpleWindowManager:bindHotkeys({
	maximize = { { "cmd", "alt", "ctrl" }, "F" },
	mmaximize = { { "cmd", "alt", "ctrl" }, "G" },
	leftHalf = { { "cmd", "alt", "ctrl" }, "H" },
	rightHalf = { { "cmd", "alt", "ctrl" }, "L" },
})

-- Reload confirmation
hs.hotkey.bind({ "cmd", "alt", "ctrl" }, "R", function()
	hs.reload()
end)
hs.alert.show("Hammerspoon config loaded")

-- ===== Toggle-last-action (⌥B) =====

local toggleStack = {}

local function runTracked(fn)
	table.insert(toggleStack, 1, fn)
	if #toggleStack > 2 then
		table.remove(toggleStack, 3)
	end
	fn()
end

hs.hotkey.bind({ "alt" }, "B", function()
	if #toggleStack < 2 then
		return
	end
	local previous = toggleStack[2]
	previous()
	table.remove(toggleStack, 2)
	table.insert(toggleStack, 1, previous)
end)

-- ===== App hotkeys, migrated from Raycast =====

local function focusApp(name)
	return function()
		hs.application.launchOrFocus(name)
	end
end

hs.hotkey.bind({ "cmd" }, "1", function()
	runTracked(focusApp("Alacritty"))
end)
-- hs.hotkey.bind({ "cmd" }, "2", function()
-- 	runTracked(focusApp("IntelliJ IDEA"))
-- end)
hs.hotkey.bind({ "cmd" }, "3", function()
	runTracked(focusApp("Google Chrome"))
end)
hs.hotkey.bind({ "cmd" }, "4", function()
	runTracked(focusApp("Microsoft Teams"))
end)
hs.hotkey.bind({ "alt" }, "V", function()
	runTracked(focusApp("Cisco AnyConnect Secure Mobility Client"))
end)
hs.hotkey.bind({ "alt" }, "X", function()
	runTracked(focusApp("Claude"))
end)
hs.hotkey.bind({ "alt" }, "D", function()
	runTracked(focusApp("DuckDuckGo"))
end)
hs.hotkey.bind({ "alt" }, "G", function()
	runTracked(focusApp("GitHub"))
end)
hs.hotkey.bind({ "alt" }, "A", function()
	runTracked(focusApp("Microsoft Azure portal (PWA)"))
end)
hs.hotkey.bind({ "alt" }, "C", function()
	runTracked(focusApp("Pipelines"))
end)
hs.hotkey.bind({ "alt" }, "S", function()
	runTracked(focusApp("Slack"))
end)
hs.hotkey.bind({}, "F6", function()
	runTracked(focusApp("YouTube Music"))
end)
