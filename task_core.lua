-- Pure logic for the task menubar: parsing/writing calcurse `apts` lines.
-- No Hammerspoon dependency, so it can be unit tested with plain Lua (see spec/).
--
-- Line format (same as task_run.sh writes):
--   12/15/2026 @ 09:12 -> 12/15/2026 @ 09:55|Task name

local M = {}

local LINE_PAT = "^(%d%d)/(%d%d)/(%d%d%d%d) @ (%d%d):(%d%d) %-> (%d%d)/(%d%d)/(%d%d%d%d) @ (%d%d):(%d%d)|(.*)$"

local function mktime(mo, d, y, h, mi)
	return os.time({
		year = tonumber(y),
		month = tonumber(mo),
		day = tonumber(d),
		hour = tonumber(h),
		min = tonumber(mi),
		sec = 0,
	})
end

function M.floorMinute(ts)
	return ts - (ts % 60)
end

function M.startOfDay(ts)
	local t = os.date("*t", ts)
	return os.time({ year = t.year, month = t.month, day = t.day, hour = 0, min = 0, sec = 0 })
end

function M.dayKey(ts)
	return os.date("%Y-%m-%d", ts)
end

function M.parseLine(line)
	local m1, d1, y1, h1, n1, m2, d2, y2, h2, n2, name = line:match(LINE_PAT)
	if not m1 then
		return nil
	end
	local start = mktime(m1, d1, y1, h1, n1)
	return {
		raw = line,
		start = start,
		finish = mktime(m2, d2, y2, h2, n2),
		name = name,
		day = M.dayKey(start),
	}
end

function M.formatLine(start, finish, name)
	name = (name or ""):gsub("[\r\n]+", " ")
	return os.date("%m/%d/%Y @ %H:%M", start) .. " -> " .. os.date("%m/%d/%Y @ %H:%M", finish) .. "|" .. name
end

-- Planned duration in whole minutes (what calcurse / task_show.sh count).
function M.minutes(entry)
	return math.max(0, math.floor((entry.finish - entry.start) / 60))
end

function M.formatMinutes(m)
	local h, r = math.floor(m / 60), m % 60
	if h > 0 then
		return string.format("%dh%02dm", h, r)
	end
	return string.format("%dm", r)
end

-- Whole minutes left in a task, rounded up (so it never says 0m while running).
function M.minutesLeft(entry, now)
	return math.max(0, math.ceil((entry.finish - now) / 60))
end

-- Where "+N min" counts from: the planned end while running, now once it has ended.
function M.extendBase(entry, now)
	return math.max(entry.finish, M.floorMinute(now))
end

-- Notify for a watched task once it ends, but not hours later (e.g. Hammerspoon
-- was not running at the time): stale ends are dropped silently.
M.NOTIFY_GRACE = 5 * 60
function M.shouldNotify(entry, now)
	return entry.finish <= now and now - entry.finish <= M.NOTIFY_GRACE
end

-- Turns user input into an end timestamp, minute precision like now_plus.
-- Accepts: "40", "40m", "40min", "1h", "1h30", "1h30m", or an absolute "9:55"/"09:55".
function M.parseDuration(input, now)
	local s = (input or ""):lower():gsub("%s+", "")
	if s == "" then
		return nil, "Type a duration (40, 1h30) or an end time (10:45)"
	end

	local h, mi = s:match("^(%d%d?):(%d%d)$")
	if h then
		h, mi = tonumber(h), tonumber(mi)
		if h > 23 or mi > 59 then
			return nil, "Invalid time"
		end
		local t = os.date("*t", now)
		local finish = os.time({ year = t.year, month = t.month, day = t.day, hour = h, min = mi, sec = 0 })
		if finish <= now then
			return nil, "That time has already passed"
		end
		return finish
	end

	local mins
	local n = s:match("^(%d+)$") or s:match("^(%d+)m$") or s:match("^(%d+)min$")
	if n then
		mins = tonumber(n)
	else
		local hh = s:match("^(%d+)h$")
		if hh then
			mins = tonumber(hh) * 60
		else
			local h2, m2 = s:match("^(%d+)h(%d+)m?$")
			if h2 then
				mins = tonumber(h2) * 60 + tonumber(m2)
			end
		end
	end

	if not mins then
		return nil, "Not understood: use 40, 40m, 1h30 or 10:45"
	end
	if mins <= 0 then
		return nil, "Duration must be positive"
	end
	return M.floorMinute(now) + mins * 60
end

-- Duration options in picking order; the first is what Enter picks.
-- opts.default: usual length in minutes; opts.others: other lengths;
-- opts.anchors: fixed end times { {"09:55", "Standup"}, ... }.
-- Normally the default comes first, but when it would run past the next
-- anchor (standup, lunch, clock out), ending at that anchor comes first.
-- Returns { {spec, finish, label}, ... }: spec is parseDuration input,
-- label is the anchor's name (nil for plain lengths).
function M.durationOptions(now, opts)
	local base = M.floorMinute(now)
	local nextAnchor
	for _, a in ipairs(opts.anchors or {}) do
		local finish = M.parseDuration(a[1], now)
		if finish and (not nextAnchor or finish < nextAnchor.finish) then
			nextAnchor = { spec = a[1], finish = finish, label = a[2] }
		end
	end

	local function len(m)
		return { spec = tostring(m), finish = base + m * 60 }
	end

	local out = {}
	local default = len(opts.default)
	if nextAnchor and nextAnchor.finish <= default.finish then
		out[1], out[2] = nextAnchor, default
	else
		out[1] = default
		out[2] = nextAnchor
	end
	for _, m in ipairs(opts.others or {}) do
		if m ~= opts.default then
			out[#out + 1] = len(m)
		end
	end
	return out
end

-- The task in progress: the last line, if now is inside its interval.
function M.current(entries, now)
	local last = entries[#entries]
	if last and last.start <= now and now < last.finish then
		return last
	end
	return nil
end

-- Distinct task names, most recent first.
function M.recentNames(entries, limit)
	local seen, out = {}, {}
	for i = #entries, 1, -1 do
		local name = entries[i].name
		if name ~= "" and not seen[name] then
			seen[name] = true
			out[#out + 1] = name
			if limit and #out >= limit then
				break
			end
		end
	end
	return out
end

-- Per-day totals for the last `days` days (today included), oldest first.
-- Returns { {day, start, minutes, count, tasks}, ... }, totalMinutes
function M.summarize(entries, now, days)
	local t = os.date("*t", now)
	local from = os.time({ year = t.year, month = t.month, day = t.day - (days - 1), hour = 0, min = 0, sec = 0 })
	local byDay, order, total = {}, {}, 0
	for _, e in ipairs(entries) do
		if e.start >= from then
			local d = byDay[e.day]
			if not d then
				d = { day = e.day, start = M.startOfDay(e.start), minutes = 0, count = 0, tasks = {} }
				byDay[e.day] = d
				order[#order + 1] = d
			end
			local m = M.minutes(e)
			d.minutes = d.minutes + m
			d.count = d.count + 1
			d.tasks[#d.tasks + 1] = e
			total = total + m
		end
	end
	table.sort(order, function(a, b)
		return a.day < b.day
	end)
	return order, total
end

function M.tasksOn(entries, day)
	local out = {}
	for _, e in ipairs(entries) do
		if e.day == day then
			out[#out + 1] = e
		end
	end
	return out
end

-- Most recent day before today that has tasks (Friday on a Monday, etc).
function M.lastWorkday(entries, now)
	local today = M.startOfDay(now)
	for i = #entries, 1, -1 do
		if entries[i].start < today then
			return entries[i].day
		end
	end
	return nil
end

-- Tasks merged by name, in order of first appearance: { {name, minutes, count}, ... }
function M.groupByName(tasks)
	local idx, out = {}, {}
	for _, e in ipairs(tasks) do
		local g = idx[e.name]
		if not g then
			g = { name = e.name, minutes = 0, count = 0 }
			idx[e.name] = g
			out[#out + 1] = g
		end
		g.minutes = g.minutes + M.minutes(e)
		g.count = g.count + 1
	end
	return out
end

function M.standupText(tasks)
	local lines = {}
	for _, g in ipairs(M.groupByName(tasks)) do
		lines[#lines + 1] = string.format("- %s (%s)", g.name, M.formatMinutes(g.minutes))
	end
	return table.concat(lines, "\n")
end

-- A Lua string as an AppleScript string literal.
function M.appleScriptString(s)
	return '"' .. s:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

-- osascript source for a "task done" notification (as task_run.sh sends).
function M.doneNotificationScript(entry)
	local text = string.format(
		"%s–%s (%s)",
		os.date("%H:%M", entry.start),
		os.date("%H:%M", entry.finish),
		M.formatMinutes(M.minutes(entry))
	)
	return "display notification " .. M.appleScriptString(text) .. " with title " .. M.appleScriptString("Done: " .. entry.name)
end

-- ===== File access =====

function M.readEntries(path)
	local entries = {}
	local f = io.open(path, "r")
	if not f then
		return entries
	end
	for line in f:lines() do
		local e = M.parseLine(line)
		if e then
			entries[#entries + 1] = e
		end
	end
	f:close()
	return entries
end

local function readAll(path)
	local f, err = io.open(path, "rb")
	if not f then
		return nil, err
	end
	local content = f:read("a")
	f:close()
	return content
end

function M.appendLine(path, line)
	local content = readAll(path) or ""
	local f, err = io.open(path, "a")
	if not f then
		return nil, err
	end
	local sep = (content ~= "" and content:sub(-1) ~= "\n") and "\n" or ""
	f:write(sep .. line .. "\n")
	f:close()
	return true
end

-- Replaces the last line (what task_updatetime.sh does). If expectedRaw is
-- given, refuses when the last line isn't that, so a concurrent edit is never clobbered.
function M.replaceLastLine(path, newLine, expectedRaw)
	local content, err = readAll(path)
	if not content then
		return nil, err
	end
	local body = content:gsub("\n+$", "")
	local prefix, last = body:match("^(.*\n)([^\n]*)$")
	if not prefix then
		prefix, last = "", body
	end
	if expectedRaw and last ~= expectedRaw then
		return nil, "apts changed since it was read; try again"
	end
	local tmp = path .. ".hs-tmp"
	local f, werr = io.open(tmp, "wb")
	if not f then
		return nil, werr
	end
	f:write(prefix .. newLine .. "\n")
	f:close()
	local ok, rerr = os.rename(tmp, path)
	if not ok then
		return nil, rerr
	end
	return true
end

return M
