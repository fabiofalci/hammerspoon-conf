-- Menubar UI for the calcurse focus-task workflow (task_run.sh / task_show.sh / task_updatetime.sh).
-- The apts file is the only state: tasks started from the shell show up here too.
-- Logic lives in task_core.lua (unit tested in spec/task_core_spec.lua).

---@diagnostic disable-next-line: undefined-global
local hs = hs
local core = require("task_core")

local M = {}

local APTS_DIR = os.getenv("HOME") .. "/.local/share/calcurse"
local APTS = APTS_DIR .. "/apts"
-- Duration picker: 40 min first, unless that would run past the next fixed
-- end time, then ending at that time comes first.
local DURATION_OPTS = {
	default = 40,
	others = { 25, 60, 90 },
	anchors = { { "09:55", "Standup" }, { "13:00", "Lunch" }, { "18:00", "Clock out" } },
}
-- Menubar title: no countdown, just whether a task is running. Details are in the menu.
local TITLE_BUSY = "● Busy"
local TITLE_FREE = "○ Free"
local DONE_SOUND = "Glass" -- any name from /System/Library/Sounds

M.entries = {}

-- Raw apts line of the task to notify about when it ends: one started or
-- extended from this menu. Kept in hs.settings so it survives config reloads.
local WATCH_KEY = "taskMenubar.watching"
local function watching()
	return hs.settings.get(WATCH_KEY)
end
local function watch(line)
	if line then
		hs.settings.set(WATCH_KEY, line)
	else
		hs.settings.clear(WATCH_KEY)
	end
end

local function hhmm(ts)
	return os.date("%H:%M", ts)
end

local function dayLabel(dayStart)
	return os.date("%a %d %b", dayStart)
end

local function reload()
	M.entries = core.readEntries(APTS)
end

local function fail(msg)
	hs.alert.show("Task: " .. tostring(msg), 4)
end

local function todayMinutes(now)
	local days = core.summarize(M.entries, now, 1)
	return days[1] and days[1].minutes or 0
end

-- Notification via a separate osascript process, like task_run.sh: macOS
-- shows it under Script Editor, so it doesn't depend on Hammerspoon's own
-- notification permission. The sound and on-screen alert are played by
-- Hammerspoon directly, so they work even if the notification is hidden.
local function notifyDone(e)
	print("task_menubar: done " .. e.raw)
	hs.task.new("/usr/bin/osascript", nil, { "-e", core.doneNotificationScript(e) }):start()
	local sound = hs.sound.getByName(DONE_SOUND)
	if sound then
		sound:play()
	end
	hs.alert.show("Done: " .. e.name, 5)
end

local function tick()
	local now = os.time()
	local cur = core.current(M.entries, now)
	local title, tooltip
	if cur then
		title, tooltip = TITLE_BUSY, cur.name .. " — until " .. hhmm(cur.finish)
	else
		title, tooltip = TITLE_FREE, "Focused today: " .. core.formatMinutes(todayMinutes(now))
	end
	if title ~= M.title then
		M.title = title
		M.menubar:setTitle(title)
	end
	if tooltip ~= M.tooltip then
		M.tooltip = tooltip
		M.menubar:setTooltip(tooltip)
	end

	local last = M.entries[#M.entries]
	if last and last.raw == watching() and last.finish <= now then
		watch(nil)
		if core.shouldNotify(last, now) then
			notifyDone(last)
		end
	end
end

-- Changes the end time of the last task (task_updatetime.sh). A future end
-- (extending) gets the end-of-task notification; ending it now does not.
local function setLastEnd(e, finish)
	if finish <= e.start then
		return fail("end would be before the start (" .. hhmm(e.start) .. ")")
	end
	local line = core.formatLine(e.start, finish, e.name)
	local ok, err = core.replaceLastLine(APTS, line, e.raw)
	if not ok then
		return fail(err)
	end
	watch(finish > os.time() and line or nil)
	reload()
	tick()
end

local function startTask(name, finish)
	local now = os.time()
	local start = core.floorMinute(now)
	local cur = core.current(M.entries, now)
	if cur then
		-- switching: close the running task now
		local closed = core.formatLine(cur.start, math.max(start, cur.start), cur.name)
		local ok, err = core.replaceLastLine(APTS, closed, cur.raw)
		if not ok then
			return fail(err)
		end
	end
	local line = core.formatLine(start, finish, name)
	local ok, err = core.appendLine(APTS, line)
	if not ok then
		return fail(err)
	end
	watch(line)
	reload()
	tick()
	hs.alert.show(string.format("%s until %s", name, hhmm(finish)), 2)
end

local function durationChoices(now)
	local out = {}
	for _, o in ipairs(core.durationOptions(now, DURATION_OPTS)) do
		local mins = core.formatMinutes(math.floor((o.finish - core.floorMinute(now)) / 60))
		if o.label then
			out[#out + 1] = { text = "Until " .. o.spec .. " · " .. o.label, subText = mins, spec = o.spec }
		else
			out[#out + 1] = { text = mins, subText = "until " .. hhmm(o.finish), spec = o.spec }
		end
	end
	return out
end

local function chooseDuration(name)
	local chooser
	chooser = hs.chooser.new(function(choice)
		if not choice or not choice.spec then
			return
		end
		local finish, err = core.parseDuration(choice.spec, os.time())
		if not finish then
			return fail(err)
		end
		startTask(name, finish)
	end)
	chooser:placeholderText("“" .. name .. "” for how long? 40, 1h30, 10:45")
	chooser:choices(durationChoices(os.time()))
	chooser:queryChangedCallback(function(q)
		local now = os.time()
		if q == "" then
			chooser:choices(durationChoices(now))
			return
		end
		local finish, err = core.parseDuration(q, now)
		if finish then
			chooser:choices({
				{
					text = "Until " .. hhmm(finish),
					subText = core.formatMinutes(math.floor((finish - core.floorMinute(now)) / 60)),
					spec = q,
				},
			})
		else
			chooser:choices({ { text = err, valid = false } })
		end
	end)
	chooser:show()
end

local function chooseTask()
	local names = core.recentNames(M.entries, 40)
	local function choicesFor(q)
		local out, exact = {}, false
		local lq = q:lower()
		for _, n in ipairs(names) do
			if lq == "" or n:lower():find(lq, 1, true) then
				out[#out + 1] = { text = n, name = n }
			end
			if n:lower() == lq then
				exact = true
			end
		end
		if q ~= "" and not exact then
			table.insert(out, 1, { text = q, subText = "New task", name = q })
		end
		return out
	end

	local chooser
	chooser = hs.chooser.new(function(choice)
		if not choice then
			return
		end
		-- let this chooser close before opening the next one
		hs.timer.doAfter(0.1, function()
			chooseDuration(choice.name)
		end)
	end)
	local cur = core.current(M.entries, os.time())
	chooser:placeholderText(cur and ("Switch from “" .. cur.name .. "” to…") or "Task name")
	chooser:choices(choicesFor(""))
	chooser:queryChangedCallback(function(q)
		chooser:choices(choicesFor(q))
	end)
	chooser:show()
end
M.chooseTask = chooseTask

local function dayMenu(tasks)
	local items, total = {}, 0
	for _, e in ipairs(tasks) do
		local m = core.minutes(e)
		total = total + m
		items[#items + 1] = {
			title = string.format("%s–%s  %s  (%s)", hhmm(e.start), hhmm(e.finish), e.name, core.formatMinutes(m)),
			fn = function() end,
		}
	end
	items[#items + 1] = { title = "-" }
	items[#items + 1] = {
		title = string.format("Total %s · %d tasks", core.formatMinutes(total), #tasks),
		disabled = true,
	}
	items[#items + 1] = {
		title = "Copy for standup",
		fn = function()
			hs.pasteboard.setContents(core.standupText(tasks))
			hs.alert.show("Copied", 1)
		end,
	}
	return items
end

local function extendMenu(e, now)
	local base = core.extendBase(e, now)
	local items = {}
	for _, m in ipairs({ 5, 10, 15, 30 }) do
		items[#items + 1] = {
			title = "+" .. m .. " min → " .. hhmm(base + m * 60),
			fn = function()
				setLastEnd(e, core.extendBase(e, os.time()) + m * 60)
			end,
		}
	end
	return items
end

local function buildMenu()
	reload()
	local now = os.time()
	local items = {}
	local function add(item)
		items[#items + 1] = item
	end

	local cur = core.current(M.entries, now)
	local last = M.entries[#M.entries]

	if cur then
		add({ title = cur.name, disabled = true })
		add({
			title = string.format("Until %s · %s left", hhmm(cur.finish), core.formatMinutes(core.minutesLeft(cur, now))),
			disabled = true,
		})
		add({ title = "-" })
		add({
			title = "Finish now",
			fn = function()
				setLastEnd(cur, core.floorMinute(os.time()))
			end,
		})
		add({ title = "Extend", menu = extendMenu(cur, now) })
		add({ title = "Switch task…", fn = chooseTask })
	else
		add({ title = "Start task…", fn = chooseTask })
		if last then
			local cont = {}
			for _, c in ipairs(durationChoices(now)) do
				cont[#cont + 1] = {
					title = c.text .. "  (" .. c.subText .. ")",
					fn = function()
						startTask(last.name, assert(core.parseDuration(c.spec, os.time())))
					end,
				}
			end
			add({ title = "Continue “" .. last.name .. "”", menu = cont })
			local nowMin = core.floorMinute(now)
			if nowMin > last.start then
				add({
					title = string.format("Extend “%s” (ended %s)", last.name, hhmm(last.finish)),
					menu = extendMenu(last, now),
				})
			end
			if nowMin > last.start and nowMin ~= last.finish then
				add({
					title = string.format("Set last task end to now (%s → %s)", hhmm(last.finish), hhmm(nowMin)),
					fn = function()
						setLastEnd(last, core.floorMinute(os.time()))
					end,
				})
			end
		end
	end

	add({ title = "-" })

	local prev = core.lastWorkday(M.entries, now)
	if prev then
		local tasks = core.tasksOn(M.entries, prev)
		add({ title = "Standup: " .. dayLabel(tasks[1].start), menu = dayMenu(tasks) })
	end

	local today = core.tasksOn(M.entries, core.dayKey(now))
	if #today > 0 then
		add({ title = "Today: " .. core.formatMinutes(todayMinutes(now)), menu = dayMenu(today) })
	end

	local days, total = core.summarize(M.entries, now, 7)
	local week = {}
	for _, d in ipairs(days) do
		week[#week + 1] = {
			title = string.format("%s   %s   %d tasks", dayLabel(d.start), core.formatMinutes(d.minutes), d.count),
			menu = dayMenu(d.tasks),
		}
	end
	week[#week + 1] = { title = "-" }
	week[#week + 1] = { title = "Total " .. core.formatMinutes(total), disabled = true }
	add({ title = "Last 7 days: " .. core.formatMinutes(total), menu = week })

	return items
end

function M.start()
	reload()
	M.menubar = hs.menubar.new(true, "task-menubar")
	M.menubar:setMenu(buildMenu)
	M.watcher = hs.pathwatcher
		.new(APTS_DIR, function(paths)
			for _, p in ipairs(paths) do
				if p:sub(-5) == "/apts" then
					reload()
					tick()
					return
				end
			end
		end)
		:start()
	M.timer = hs.timer.doEvery(1, tick)
	tick()
	return M
end

return M
