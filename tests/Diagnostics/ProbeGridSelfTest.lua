--!strict
-- PROBE GRID SELF TEST (v14.4). Nothing in the library requires this file: it only runs when you call it.
-- Regression test for a worker bug: a probe worker that still held slots of an OLD (bigger) probe grid asked TraceCore
-- for them after the grid had shrunk (when the probe grid resolution is reduced) and stopped with "buffer access out of bounds".
--
-- Studio command bar (or any script):
--   require(game.ReplicatedStorage.RayPartTracerDiagnostics.ProbeGridSelfTest).Run()   -- dev.project.json only
-- Returns { passed = n, failed = n, lines = { string } } and prints one line per check.

local Library = game:GetService("ReplicatedStorage"):WaitForChild("RayPartTracer")
local Core = require(Library:WaitForChild("TraceCore") :: ModuleScript) :: any

local SelfTest = {}

function SelfTest.Run()
	local passed, failed = 0, 0
	local lines: { string } = {}
	local function check(name: string, ok: boolean)
		if ok then
			passed += 1
		else
			failed += 1
		end
		local line = (if ok then "PASS  " else "FAIL  ") .. name
		table.insert(lines, line)
		print(line)
	end

	Core.ProbeConfigure(6, 16, 8, 16) -- 2048 slots
	local ok0, rec0 = pcall(Core.ProbeRecord, 1500)
	check("big grid: a record for slot 1500", ok0 and #rec0 > 0)

	Core.ProbeConfigure(8, 12, 6, 12) -- 864 slots: the grid shrank
	local ok1, rec1 = pcall(Core.ProbeRecord, 1500)
	check("small grid: slot 1500 of the OLD grid does not raise an error", ok1)
	check("small grid: ... and gives no record", ok1 and rec1 == "")
	local ok2, rec2 = pcall(Core.ProbeRecord, 863)
	check("small grid: the last slot (863) still gives a record", ok2 and #rec2 > 0)
	local ok3, rec3 = pcall(Core.ProbeRecord, 864)
	check("small grid: slot 864 is outside and gives no record", ok3 and rec3 == "")
	local ok4, rec4 = pcall(Core.ProbeRecord, -1)
	check("a negative slot gives no record", ok4 and rec4 == "")

	return { passed = passed, failed = failed, lines = lines }
end

return SelfTest
