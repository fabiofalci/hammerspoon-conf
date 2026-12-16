-- Run with:  lua spec/task_core_spec.lua   (from ~/.hammerspoon)
-- or with busted, which provides describe/it/assert itself.

package.path = "./?.lua;" .. package.path

local standalone = describe == nil
local failures, passed = 0, 0
if standalone then
	local prefix = {}
	function describe(name, fn)
		prefix[#prefix + 1] = name
		fn()
		prefix[#prefix] = nil
	end
	function it(name, fn)
		local ok, err = pcall(fn)
		if ok then
			passed = passed + 1
		else
			failures = failures + 1
			print("FAIL: " .. table.concat(prefix, " ") .. " " .. name .. "\n  " .. tostring(err))
		end
	end
end

local function eq(expected, actual)
	if expected ~= actual then
		error(string.format("expected %s, got %s", tostring(expected), tostring(actual)), 2)
	end
end

local core = require("task_core")

local function at(y, mo, d, h, mi, s)
	return os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s or 0 })
end

local function entry(line)
	return assert(core.parseLine(line))
end

local function tmpFile(content)
	local path = os.tmpname()
	local f = assert(io.open(path, "wb"))
	f:write(content)
	f:close()
	return path
end

local function slurp(path)
	local f = assert(io.open(path, "rb"))
	local c = f:read("a")
	f:close()
	return c
end

describe("parseLine / formatLine", function()
	it("parses a task_run.sh line", function()
		local e = entry("12/15/2026 @ 09:12 -> 12/15/2026 @ 09:55|Federated credentials for Dynamics")
		eq(at(2026, 12, 15, 9, 12), e.start)
		eq(at(2026, 12, 15, 9, 55), e.finish)
		eq("Federated credentials for Dynamics", e.name)
		eq("2026-12-15", e.day)
		eq(43, core.minutes(e))
	end)

	it("rejects other lines", function()
		eq(nil, core.parseLine("garbage"))
		eq(nil, core.parseLine("12/15/2026 [1] Some all-day event"))
	end)

	it("round-trips", function()
		local line = "12/15/2026 @ 09:12 -> 12/15/2026 @ 09:55|Name with | pipe"
		local e = entry(line)
		eq("Name with | pipe", e.name)
		eq(line, core.formatLine(e.start, e.finish, e.name))
	end)

	it("strips newlines from names", function()
		eq(
			"12/15/2026 @ 09:00 -> 12/15/2026 @ 09:30|a b",
			core.formatLine(at(2026, 12, 15, 9, 0), at(2026, 12, 15, 9, 30), "a\nb")
		)
	end)

	it("uses the real end date when crossing midnight", function()
		eq(
			"12/15/2026 @ 23:50 -> 12/16/2026 @ 00:20|late",
			core.formatLine(at(2026, 12, 15, 23, 50), at(2026, 12, 16, 0, 20), "late")
		)
	end)
end)

describe("parseDuration", function()
	local now = at(2026, 12, 15, 10, 21, 37)
	local base = at(2026, 12, 15, 10, 21)

	it("accepts minutes in several spellings", function()
		eq(base + 40 * 60, core.parseDuration("40", now))
		eq(base + 40 * 60, core.parseDuration("40m", now))
		eq(base + 40 * 60, core.parseDuration(" 40 min ", now))
		eq(base + 40 * 60, core.parseDuration("40M", now))
	end)

	it("accepts hours", function()
		eq(base + 60 * 60, core.parseDuration("1h", now))
		eq(base + 90 * 60, core.parseDuration("1h30", now))
		eq(base + 90 * 60, core.parseDuration("1h30m", now))
	end)

	it("accepts an absolute end time", function()
		eq(at(2026, 12, 15, 11, 55), core.parseDuration("11:55", now))
		eq(at(2026, 12, 15, 11, 5), core.parseDuration("11:05", now))
	end)

	it("rejects past, invalid and empty input", function()
		local v, err = core.parseDuration("9:55", now)
		eq(nil, v)
		eq("That time has already passed", err)
		eq(nil, (core.parseDuration("25:00", now)))
		eq(nil, (core.parseDuration("0", now)))
		eq(nil, (core.parseDuration("abc", now)))
		eq(nil, (core.parseDuration("", now)))
	end)
end)

describe("durationOptions", function()
	local opts = {
		default = 40,
		others = { 25, 40, 60 },
		anchors = { { "09:55", "Standup" }, { "13:00", "Lunch" }, { "18:00", "Clock out" } },
	}
	local function specs(list)
		local out = {}
		for _, o in ipairs(list) do
			out[#out + 1] = o.spec
		end
		return table.concat(out, ",")
	end

	it("puts 40 first when it ends before the next anchor", function()
		local list = core.durationOptions(at(2026, 12, 15, 10, 21, 30), opts)
		eq("40,13:00,25,60", specs(list))
		eq(at(2026, 12, 15, 11, 1), list[1].finish)
		eq("Lunch", list[2].label)
		eq(nil, list[1].label)
	end)

	it("puts the anchor first when 40 would run past it", function()
		eq("09:55,40,25,60", specs(core.durationOptions(at(2026, 12, 15, 9, 20), opts)))
		eq("13:00,40,25,60", specs(core.durationOptions(at(2026, 12, 15, 12, 30), opts)))
		eq("18:00,40,25,60", specs(core.durationOptions(at(2026, 12, 15, 17, 30), opts)))
	end)

	it("puts the anchor first when 40 ends exactly on it", function()
		eq("13:00,40,25,60", specs(core.durationOptions(at(2026, 12, 15, 12, 20), opts)))
	end)

	it("drops anchors that have passed", function()
		eq("40,25,60", specs(core.durationOptions(at(2026, 12, 15, 18, 30), opts)))
	end)
end)

describe("formatting", function()
	it("formats minutes", function()
		eq("43m", core.formatMinutes(43))
		eq("4h38m", core.formatMinutes(278))
		eq("1h05m", core.formatMinutes(65))
		eq("0m", core.formatMinutes(0))
	end)

	it("rounds minutes left up", function()
		local e = { start = at(2026, 12, 15, 10, 21), finish = at(2026, 12, 15, 11, 1) }
		eq(40, core.minutesLeft(e, at(2026, 12, 15, 10, 21)))
		eq(8, core.minutesLeft(e, at(2026, 12, 15, 10, 53, 30)))
		eq(1, core.minutesLeft(e, at(2026, 12, 15, 11, 0, 59)))
		eq(0, core.minutesLeft(e, at(2026, 12, 15, 11, 5)))
	end)
end)

local sample = {
	entry("12/11/2026 @ 09:00 -> 12/11/2026 @ 09:40|Promotions changes"), -- Friday
	entry("12/11/2026 @ 10:00 -> 12/11/2026 @ 10:30|Code review"),
	entry("12/11/2026 @ 11:00 -> 12/11/2026 @ 11:20|Promotions changes"),
	entry("12/14/2026 @ 09:00 -> 12/14/2026 @ 10:00|Federated credentials"), -- Monday
	entry("12/15/2026 @ 09:12 -> 12/15/2026 @ 09:55|Federated credentials"), -- Tuesday
	entry("12/15/2026 @ 10:21 -> 12/15/2026 @ 11:01|Fabric multiple env"),
}

describe("current", function()
	it("is the last task when now is inside it", function()
		eq(sample[6], core.current(sample, at(2026, 12, 15, 10, 30)))
	end)
	it("is nil after the end and before the start", function()
		eq(nil, core.current(sample, at(2026, 12, 15, 11, 1)))
		eq(nil, core.current(sample, at(2026, 12, 15, 10, 0)))
		eq(nil, core.current({}, at(2026, 12, 15, 10, 0)))
	end)
end)

describe("extendBase", function()
	local e = entry("12/15/2026 @ 15:33 -> 12/15/2026 @ 16:13|Task")
	it("is the planned end while running", function()
		eq(e.finish, core.extendBase(e, at(2026, 12, 15, 16, 0, 20)))
	end)
	it("is now (to the minute) once ended", function()
		eq(at(2026, 12, 15, 16, 15), core.extendBase(e, at(2026, 12, 15, 16, 15, 29)))
		eq(e.finish, core.extendBase(e, at(2026, 12, 15, 16, 13, 10)))
	end)
end)

describe("shouldNotify", function()
	local e = entry("12/15/2026 @ 15:33 -> 12/15/2026 @ 16:13|Task")
	it("waits until the end", function()
		eq(false, core.shouldNotify(e, at(2026, 12, 15, 16, 12, 59)))
		eq(true, core.shouldNotify(e, at(2026, 12, 15, 16, 13)))
		eq(true, core.shouldNotify(e, at(2026, 12, 15, 16, 18)))
	end)
	it("drops stale ends", function()
		eq(false, core.shouldNotify(e, at(2026, 12, 15, 16, 18, 1)))
	end)
end)

describe("recentNames", function()
	it("lists distinct names newest first", function()
		local names = core.recentNames(sample)
		eq(4, #names)
		eq("Fabric multiple env", names[1])
		eq("Federated credentials", names[2])
		eq("Promotions changes", names[3])
		eq("Code review", names[4])
	end)
	it("honours the limit", function()
		eq(2, #core.recentNames(sample, 2))
	end)
end)

describe("summarize", function()
	it("totals per day for the window, today included", function()
		local days, total = core.summarize(sample, at(2026, 12, 15, 12, 0), 7)
		eq(3, #days)
		eq("2026-12-11", days[1].day)
		eq(90, days[1].minutes)
		eq(3, days[1].count)
		eq(60, days[2].minutes)
		eq("2026-12-15", days[3].day)
		eq(83, days[3].minutes)
		eq(2, days[3].count)
		eq(233, total)
	end)
	it("excludes days outside the window", function()
		local days, total = core.summarize(sample, at(2026, 12, 15, 12, 0), 2)
		eq(2, #days)
		eq("2026-12-14", days[1].day)
		eq(143, total)
	end)
end)

describe("lastWorkday", function()
	it("is yesterday when it has tasks", function()
		eq("2026-12-14", core.lastWorkday(sample, at(2026, 12, 15, 8, 0)))
	end)
	it("skips the weekend back to Friday", function()
		eq("2026-12-11", core.lastWorkday({ sample[1], sample[2], sample[3] }, at(2026, 12, 14, 8, 0)))
	end)
	it("is nil without history", function()
		eq(nil, core.lastWorkday({}, at(2026, 12, 14, 8, 0)))
	end)
end)

describe("standup", function()
	it("groups a day's tasks by name", function()
		local tasks = core.tasksOn(sample, "2026-12-11")
		eq(3, #tasks)
		eq("- Promotions changes (1h00m)\n- Code review (30m)", core.standupText(tasks))
	end)
end)

describe("notification script", function()
	it("quotes AppleScript strings", function()
		eq('"plain"', core.appleScriptString("plain"))
		eq('"say \\"hi\\""', core.appleScriptString('say "hi"'))
		eq('"back\\\\slash"', core.appleScriptString("back\\slash"))
	end)
	it("builds the done notification", function()
		local e = entry('12/16/2026 @ 09:06 -> 12/16/2026 @ 09:55|Fix "quotes"')
		eq(
			'display notification "09:06–09:55 (49m)" with title "Done: Fix \\"quotes\\""',
			core.doneNotificationScript(e)
		)
	end)
end)

describe("file access", function()
	local a = "12/15/2026 @ 09:12 -> 12/15/2026 @ 09:55|First"
	local b = "12/15/2026 @ 10:21 -> 12/15/2026 @ 11:01|Second"

	it("reads entries, skipping unparseable lines", function()
		local p = tmpFile(a .. "\nnot a task\n" .. b .. "\n")
		local es = core.readEntries(p)
		eq(2, #es)
		eq("Second", es[2].name)
		eq(0, #core.readEntries(p .. ".missing"))
		os.remove(p)
	end)

	it("appends, adding a missing trailing newline", function()
		local p = tmpFile(a)
		assert(core.appendLine(p, b))
		eq(a .. "\n" .. b .. "\n", slurp(p))
		os.remove(p)
	end)

	it("appends to an empty file", function()
		local p = tmpFile("")
		assert(core.appendLine(p, a))
		eq(a .. "\n", slurp(p))
		os.remove(p)
	end)

	it("replaces the last line like task_updatetime.sh", function()
		local p = tmpFile(a .. "\n" .. b .. "\n")
		local c = "12/15/2026 @ 10:21 -> 12/15/2026 @ 10:50|Second"
		assert(core.replaceLastLine(p, c, b))
		eq(a .. "\n" .. c .. "\n", slurp(p))
		os.remove(p)
	end)

	it("replaces the only line", function()
		local p = tmpFile(a .. "\n")
		assert(core.replaceLastLine(p, b))
		eq(b .. "\n", slurp(p))
		os.remove(p)
	end)

	it("refuses when the last line changed", function()
		local p = tmpFile(a .. "\n" .. b .. "\n")
		local ok, err = core.replaceLastLine(p, "x", a)
		eq(nil, ok)
		assert(err:find("changed"))
		eq(a .. "\n" .. b .. "\n", slurp(p))
		os.remove(p)
	end)
end)

if standalone then
	print(string.format("%d passed, %d failed", passed, failures))
	os.exit(failures == 0 and 0 or 1)
end
