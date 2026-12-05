--!strict
local RunService = game:GetService("RunService")
local Probe = {}

function Probe.Sample(seconds: number): any
	local frames, gcDrops = {}, 0
	local startKB = collectgarbage("count")
	local lastKB, peakKB = startKB, startKB
	local t0 = os.clock()
	local connection = RunService.Heartbeat:Connect(function(dt)
		table.insert(frames, dt)
		local kb = collectgarbage("count")
		if kb < lastKB - 256 then gcDrops += 1 end
		peakKB = math.max(peakKB, kb)
		lastKB = kb
	end)
	while os.clock() - t0 < seconds do task.wait(0.25) end
	connection:Disconnect()
	table.sort(frames)
	local n = #frames
	return { fps = n / seconds, p50 = frames[math.max(1, n // 2)], p99 = frames[math.max(1, math.floor(n * 0.99))], max = frames[n], heapGrowthKBps = (lastKB - startKB) / seconds, gcDrops = gcDrops, peakKB = peakKB }
end

return Probe
