-- mock.lua: a small, deterministic stand-in for the parts of Roblox that the RayPartTracer main thread touches.
-- It runs under the plain `luau` binary. Every call that matters is written to M.TRACE, so two versions of the
-- library can be compared line by line (tools/harness.py).
local M = {}
local TRACE = {}
M.TRACE = TRACE
M.NOW = 1000.0 -- virtual clock (seconds); only the scenario moves it
M.ACTOR_START = nil -- set by the scenario: function(actor) called when an Actor enters the game tree

local function emit(s) TRACE[#TRACE + 1] = (tostring(s):gsub("\n", "\\n")) end
M.emit = emit

-- ------------------------------------------------------------------------------------------------ formatting
local function fnum(n)
	if n ~= n then return "nan" end
	if n == math.huge then return "inf" end
	if n == -math.huge then return "-inf" end
	if n == math.floor(n) and math.abs(n) < 1e15 then return string.format("%d", n) end
	return string.format("%.5g", n)
end
local fmt
fmt = function(v, depth)
	depth = depth or 0
	local t = type(v)
	if t == "number" then return fnum(v) end
	if t == "string" then
		if #v > 40 then
			local s = 0
			for i = 1, #v, 7 do s = (s * 31 + string.byte(v, i)) % 2147483647 end
			return string.format("str(%d:%d)", #v, s)
		end
		return string.format("%q", v)
	end
	if t == "boolean" or t == "nil" then return tostring(v) end
	if t == "function" then return "fn" end
	if t == "thread" then return "thread" end
	if t == "buffer" then
		local n = buffer.len(v)
		local s = 0
		for i = 0, n - 1, 3 do s = (s * 31 + buffer.readu8(v, i)) % 2147483647 end
		return string.format("buf(%d:%d)", n, s)
	end
	if t == "table" then
		local mt = getmetatable(v)
		if mt and mt.__tag then return mt.__tag(v) end
		if depth >= 4 then return "{..}" end
		local parts = {}
		local n = #v
		for i = 1, math.min(n, 6) do parts[#parts + 1] = fmt(v[i], depth + 1) end
		if n > 6 then parts[#parts + 1] = "..(" .. n .. ")" end
		local keys = {}
		for k in pairs(v) do
			if type(k) ~= "number" or k > n or k < 1 then keys[#keys + 1] = k end
		end
		table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
		for _, k in ipairs(keys) do
			if type(v[k]) ~= "function" then parts[#parts + 1] = tostring(k) .. "=" .. fmt(v[k], depth + 1) end
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return t
end
M.fmt = fmt
local function fmtArgs(...)
	local n = select("#", ...)
	local out = {}
	for i = 1, n do out[i] = fmt((select(i, ...))) end
	return table.concat(out, ", ")
end

-- ------------------------------------------------------------------------------------------------ warn
function warn(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	emit("WARN " .. table.concat(parts, " "):sub(1, 400))
end

-- ------------------------------------------------------------------------------------------------ typeof
local realType = type
function typeof(v)
	local mt = getmetatable(v)
	if realType(v) == "table" and mt and mt.__typename then return mt.__typename end
	return realType(v)
end

-- ------------------------------------------------------------------------------------------------ Vector2 / Vector3
local V2 = {}
V2.__typename = "Vector2"
V2.__tag = function(v) return "V2(" .. fnum(v.X) .. "," .. fnum(v.Y) .. ")" end
local function vec2(x, y) return setmetatable({ X = x, Y = y }, V2) end
V2.__index = function(t, k)
	if k == "Magnitude" then return math.sqrt(t.X * t.X + t.Y * t.Y) end
	if k == "Unit" then
		local m = math.sqrt(t.X * t.X + t.Y * t.Y)
		if m == 0 then return t end
		return vec2(t.X / m, t.Y / m)
	end
	return V2[k]
end
function V2.Dot(a, b) return a.X * b.X + a.Y * b.Y end
function V2.Lerp(a, b, t) return vec2(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t) end
V2.__add = function(a, b) return vec2(a.X + b.X, a.Y + b.Y) end
V2.__sub = function(a, b) return vec2(a.X - b.X, a.Y - b.Y) end
V2.__unm = function(a) return vec2(-a.X, -a.Y) end
V2.__mul = function(a, b)
	if realType(a) == "number" then return vec2(a * b.X, a * b.Y) end
	if realType(b) == "number" then return vec2(a.X * b, a.Y * b) end
	return vec2(a.X * b.X, a.Y * b.Y)
end
V2.__div = function(a, b)
	if realType(b) == "number" then return vec2(a.X / b, a.Y / b) end
	return vec2(a.X / b.X, a.Y / b.Y)
end
V2.__eq = function(a, b) return a.X == b.X and a.Y == b.Y end
Vector2 = { new = function(x, y) return vec2(x or 0, y or 0) end, zero = vec2(0, 0), one = vec2(1, 1), xAxis = vec2(1, 0), yAxis = vec2(0, 1) }

local V3 = {}
V3.__typename = "Vector3"
V3.__tag = function(v) return "V3(" .. fnum(v.X) .. "," .. fnum(v.Y) .. "," .. fnum(v.Z) .. ")" end
local function vec3(x, y, z) return setmetatable({ X = x, Y = y, Z = z }, V3) end
V3.__index = function(t, k)
	if k == "Magnitude" then return math.sqrt(t.X * t.X + t.Y * t.Y + t.Z * t.Z) end
	if k == "Unit" then
		local m = math.sqrt(t.X * t.X + t.Y * t.Y + t.Z * t.Z)
		if m == 0 then return t end
		return vec3(t.X / m, t.Y / m, t.Z / m)
	end
	return V3[k]
end
function V3.Dot(a, b) return a.X * b.X + a.Y * b.Y + a.Z * b.Z end
function V3.Cross(a, b) return vec3(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X) end
function V3.Lerp(a, b, t) return vec3(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t, a.Z + (b.Z - a.Z) * t) end
function V3.Abs(a) return vec3(math.abs(a.X), math.abs(a.Y), math.abs(a.Z)) end
function V3.Max(a, b) return vec3(math.max(a.X, b.X), math.max(a.Y, b.Y), math.max(a.Z, b.Z)) end
function V3.Min(a, b) return vec3(math.min(a.X, b.X), math.min(a.Y, b.Y), math.min(a.Z, b.Z)) end
function V3.FuzzyEq(a, b, e) e = e or 1e-5 return math.abs(a.X - b.X) <= e and math.abs(a.Y - b.Y) <= e and math.abs(a.Z - b.Z) <= e end
V3.__add = function(a, b) return vec3(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end
V3.__sub = function(a, b) return vec3(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end
V3.__unm = function(a) return vec3(-a.X, -a.Y, -a.Z) end
V3.__mul = function(a, b)
	if realType(a) == "number" then return vec3(a * b.X, a * b.Y, a * b.Z) end
	if realType(b) == "number" then return vec3(a.X * b, a.Y * b, a.Z * b) end
	return vec3(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
end
V3.__div = function(a, b)
	if realType(b) == "number" then return vec3(a.X / b, a.Y / b, a.Z / b) end
	return vec3(a.X / b.X, a.Y / b.Y, a.Z / b.Z)
end
V3.__idiv = function(a, b) return vec3(a.X // b, a.Y // b, a.Z // b) end
V3.__eq = function(a, b) return a.X == b.X and a.Y == b.Y and a.Z == b.Z end
local NORMALS = { Right = { 1, 0, 0 }, Top = { 0, 1, 0 }, Back = { 0, 0, 1 }, Left = { -1, 0, 0 }, Bottom = { 0, -1, 0 }, Front = { 0, 0, -1 } }
Vector3 = {
	FromNormalId = function(id) local n = NORMALS[id.Name] return vec3(n[1], n[2], n[3]) end,
	FromAxis = function(id) local n = NORMALS[id.Name == "X" and "Right" or id.Name == "Y" and "Top" or "Back"] return vec3(math.abs(n[1]), math.abs(n[2]), math.abs(n[3])) end,
	new = function(x, y, z) return vec3(x or 0, y or 0, z or 0) end,
	zero = vec3(0, 0, 0), one = vec3(1, 1, 1), xAxis = vec3(1, 0, 0), yAxis = vec3(0, 1, 0), zAxis = vec3(0, 0, 1),
}

-- ------------------------------------------------------------------------------------------------ CFrame
local C = {}
C.__typename = "CFrame"
local function cf(p, r) return setmetatable({ p = p, r = r }, C) end -- r = { r11, r12, r13, r21, ... r33 } row-major
local IDENT = { 1, 0, 0, 0, 1, 0, 0, 0, 1 }
C.__tag = function(c) return "CF(" .. fnum(c.p.X) .. "," .. fnum(c.p.Y) .. "," .. fnum(c.p.Z) .. ";" .. fnum(c.r[3]) .. "," .. fnum(c.r[6]) .. "," .. fnum(c.r[9]) .. ")" end
local function mm(a, b)
	local o = {}
	for i = 0, 2 do for j = 0, 2 do
		o[i * 3 + j + 1] = a[i * 3 + 1] * b[j + 1] + a[i * 3 + 2] * b[j + 4] + a[i * 3 + 3] * b[j + 7]
	end end
	return o
end
local function mv(r, v) return vec3(r[1] * v.X + r[2] * v.Y + r[3] * v.Z, r[4] * v.X + r[5] * v.Y + r[6] * v.Z, r[7] * v.X + r[8] * v.Y + r[9] * v.Z) end
local function mvT(r, v) return vec3(r[1] * v.X + r[4] * v.Y + r[7] * v.Z, r[2] * v.X + r[5] * v.Y + r[8] * v.Z, r[3] * v.X + r[6] * v.Y + r[9] * v.Z) end
local function transpose(r) return { r[1], r[4], r[7], r[2], r[5], r[8], r[3], r[6], r[9] } end
C.__index = function(c, k)
	if k == "Position" then return c.p end
	if k == "X" then return c.p.X end
	if k == "Y" then return c.p.Y end
	if k == "Z" then return c.p.Z end
	if k == "RightVector" then return vec3(c.r[1], c.r[4], c.r[7]) end
	if k == "UpVector" then return vec3(c.r[2], c.r[5], c.r[8]) end
	if k == "LookVector" then return vec3(-c.r[3], -c.r[6], -c.r[9]) end
	if k == "Rotation" then return cf(vec3(0, 0, 0), c.r) end
	return C[k]
end
function C.Inverse(c) local rt = transpose(c.r) return cf(-mv(rt, c.p), rt) end
function C.PointToWorldSpace(c, v) return mv(c.r, v) + c.p end
function C.PointToObjectSpace(c, v) return mvT(c.r, v - c.p) end
function C.VectorToWorldSpace(c, v) return mv(c.r, v) end
function C.VectorToObjectSpace(c, v) return mvT(c.r, v) end
function C.ToWorldSpace(c, o) return cf(mv(c.r, o.p) + c.p, mm(c.r, o.r)) end
function C.ToObjectSpace(c, o) return c:Inverse() * o end
function C.GetComponents(c) return c.p.X, c.p.Y, c.p.Z, table.unpack(c.r) end
function C.Lerp(a, b, t) return cf(a.p:Lerp(b.p, t), t < 0.5 and a.r or b.r) end
C.__mul = function(a, b)
	if getmetatable(b) == V3 then return mv(a.r, b) + a.p end
	return cf(mv(a.r, b.p) + a.p, mm(a.r, b.r))
end
C.__add = function(a, v) return cf(a.p + v, a.r) end
C.__sub = function(a, v) return cf(a.p - v, a.r) end
C.__eq = function(a, b)
	if a.p ~= b.p then return false end
	for i = 1, 9 do if a.r[i] ~= b.r[i] then return false end end
	return true
end
local function lookAt(from, to, up)
	up = up or vec3(0, 1, 0)
	local z = (from - to).Unit
	local x = up:Cross(z)
	if x.Magnitude < 1e-6 then x = vec3(1, 0, 0) end
	x = x.Unit
	local y = z:Cross(x)
	return cf(from, { x.X, y.X, z.X, x.Y, y.Y, z.Y, x.Z, y.Z, z.Z })
end
CFrame = {
	identity = cf(vec3(0, 0, 0), IDENT),
	new = function(a, b, c3)
		if a == nil then return cf(vec3(0, 0, 0), IDENT) end
		if realType(a) == "number" then return cf(vec3(a, b, c3), IDENT) end
		if b ~= nil and getmetatable(b) == V3 then return lookAt(a, b) end
		return cf(a, IDENT)
	end,
	lookAt = lookAt,
	Angles = function(rx, ry, rz)
		local cx, sx, cy, sy, cz, sz = math.cos(rx), math.sin(rx), math.cos(ry), math.sin(ry), math.cos(rz), math.sin(rz)
		local Rx = { 1, 0, 0, 0, cx, -sx, 0, sx, cx }
		local Ry = { cy, 0, sy, 0, 1, 0, -sy, 0, cy }
		local Rz = { cz, -sz, 0, sz, cz, 0, 0, 0, 1 }
		return cf(vec3(0, 0, 0), mm(mm(Rx, Ry), Rz))
	end,
	fromMatrix = function(pos, x, y, z) return cf(pos, { x.X, y.X, z.X, x.Y, y.Y, z.Y, x.Z, y.Z, z.Z }) end,
}
CFrame.fromEulerAnglesXYZ = CFrame.Angles
CFrame.fromOrientation = CFrame.Angles

-- ------------------------------------------------------------------------------------------------ Color3, UDim, misc values
local Col = {}
Col.__typename = "Color3"
Col.__tag = function(c) return "C3(" .. fnum(c.R) .. "," .. fnum(c.G) .. "," .. fnum(c.B) .. ")" end
Col.__index = function(c, k)
	if k == "r" then return c.R end
	if k == "g" then return c.G end
	if k == "b" then return c.B end
	return Col[k]
end
function Col.Lerp(a, b, t) return setmetatable({ R = a.R + (b.R - a.R) * t, G = a.G + (b.G - a.G) * t, B = a.B + (b.B - a.B) * t }, Col) end
function Col.ToHSV(c) return 0, 0, math.max(c.R, c.G, c.B) end
function Col.ToHex(c) return string.format("%02X%02X%02X", math.floor(c.R * 255 + 0.5), math.floor(c.G * 255 + 0.5), math.floor(c.B * 255 + 0.5)) end
Col.__eq = function(a, b) return a.R == b.R and a.G == b.G and a.B == b.B end
Color3 = {
	new = function(r, g, b) return setmetatable({ R = r or 0, G = g or 0, B = b or 0 }, Col) end,
	fromRGB = function(r, g, b) return setmetatable({ R = (r or 0) / 255, G = (g or 0) / 255, B = (b or 0) / 255 }, Col) end,
	fromHSV = function(h, s, v) return setmetatable({ R = v, G = v * (1 - s), B = v * (1 - s * h) }, Col) end,
	fromHex = function(hex) local n = tonumber(hex:gsub("#", ""), 16) or 0 return setmetatable({ R = ((n // 65536) % 256) / 255, G = ((n // 256) % 256) / 255, B = (n % 256) / 255 }, Col) end,
}

local UD = {}
UD.__typename = "UDim"
UD.__tag = function(u) return "UDim(" .. fnum(u.Scale) .. "," .. fnum(u.Offset) .. ")" end
UDim = { new = function(s, o) return setmetatable({ Scale = s or 0, Offset = o or 0 }, UD) end }
local UD2 = {}
UD2.__typename = "UDim2"
UD2.__tag = function(u) return "UDim2(" .. fnum(u.X.Scale) .. "," .. fnum(u.X.Offset) .. "," .. fnum(u.Y.Scale) .. "," .. fnum(u.Y.Offset) .. ")" end
UDim2 = {
	new = function(xs, xo, ys, yo) return setmetatable({ X = UDim.new(xs, xo), Y = UDim.new(ys, yo) }, UD2) end,
	fromScale = function(x, y) return setmetatable({ X = UDim.new(x, 0), Y = UDim.new(y, 0) }, UD2) end,
	fromOffset = function(x, y) return setmetatable({ X = UDim.new(0, x), Y = UDim.new(0, y) }, UD2) end,
}
local NR = { __typename = "NumberRange", __tag = function(n) return "NR(" .. fnum(n.Min) .. "," .. fnum(n.Max) .. ")" end }
NumberRange = { new = function(a, b) return setmetatable({ Min = a, Max = b or a }, NR) end }
local NS = { __typename = "NumberSequence" }
NS.__tag = function(n) return "NS(" .. #n.Keypoints .. ")" end
NumberSequence = { new = function(a, b)
	local kp = {}
	if realType(a) == "table" then kp = a else kp = { { Time = 0, Value = a }, { Time = 1, Value = b or a } } end
	return setmetatable({ Keypoints = kp }, NS)
end }
local CS = { __typename = "ColorSequence" }
CS.__tag = function(n) return "CS(" .. #n.Keypoints .. ")" end
ColorSequence = { new = function(a, b)
	local kp = {}
	if realType(a) == "table" and getmetatable(a) == nil then kp = a else kp = { { Time = 0, Value = a }, { Time = 1, Value = b or a } } end
	return setmetatable({ Keypoints = kp }, CS)
end }
NumberSequenceKeypoint = { new = function(t, v) return { Time = t, Value = v } end }
ColorSequenceKeypoint = { new = function(t, v) return { Time = t, Value = v } end }
Rect = { new = function(a, b, c3, d) return { Min = vec2(a, b), Max = vec2(c3, d) } end }
Ray = { new = function(o, d) return { Origin = o, Direction = d } end }
RaycastParams = { new = function() return { FilterDescendantsInstances = {}, FilterType = nil, IgnoreWater = false } end }
OverlapParams = { new = function() return { FilterDescendantsInstances = {} } end }
TweenInfo = { new = function(...) return { ... } end }

-- Random: small deterministic generator
local RNG = {}
RNG.__index = RNG
RNG.__typename = "Random"
function RNG:NextNumber(a, b)
	a = a or 0
	b = b or 1
	self.s = (self.s * 1103515245 + 12345) % 2147483648
	return a + (b - a) * (self.s / 2147483648)
end
function RNG:NextInteger(a, b) return math.floor(self:NextNumber(a, b + 1 - 1e-9)) end
function RNG:NextUnitVector() return vec3(0, 1, 0) end
function RNG:Clone() return setmetatable({ s = self.s }, RNG) end
Random = { new = function(seed) return setmetatable({ s = seed or 7 }, RNG) end }

-- ------------------------------------------------------------------------------------------------ Enum
local EnumItem = { __typename = "EnumItem" }
EnumItem.__tag = function(e) return "Enum." .. e.EnumType.Name .. "." .. e.Name end
local MATERIALS = { "Plastic", "Grass", "Sand", "Rock", "Water", "Neon", "Glass", "Metal", "Wood", "Concrete", "Air", "Mud", "Snow" }
local ENUM_TYPES = {}
local function enumType(name)
	local t = ENUM_TYPES[name]
	if t then return t end
	local items = {}
	local list = {}
	t = setmetatable({ Name = name }, {
		__typename = "Enum",
		__tag = function() return "Enum." .. name end,
		__index = function(self, k)
			if k == "GetEnumItems" then return function() return list end end
			local it = items[k]
			if not it then
				it = setmetatable({ Name = k, Value = #list + 1, EnumType = self }, EnumItem)
				items[k] = it
				list[#list + 1] = it
			end
			return it
		end,
	})
	ENUM_TYPES[name] = t
	if name == "Material" then
		for _, m in ipairs(MATERIALS) do local _ = t[m] end
	end
	return t
end
Enum = setmetatable({}, { __index = function(_, k) return enumType(k) end })

Content = {
	fromObject = function(o) return { SourceType = "Object", Object = o } end,
	fromUri = function(u) return { SourceType = "Uri", Uri = u } end,
	fromAssetId = function(id) return { SourceType = "Uri", Uri = "rbxassetid://" .. tostring(id) } end,
	none = { SourceType = "None" },
}

-- ------------------------------------------------------------------------------------------------ signals
local Signal = {}
Signal.__index = Signal
Signal.__tag = function(s) return "Signal(" .. s.name .. ")" end
local function newSignal(name) return setmetatable({ name = name, handlers = {} }, Signal) end
function Signal:Connect(fn)
	local conn = { fn = fn, Connected = true }
	conn.Disconnect = function(self)
		self.Connected = false
		for i, h in ipairs(self.sig.handlers) do if h == self then table.remove(self.sig.handlers, i) break end end
	end
	conn.sig = self
	self.handlers[#self.handlers + 1] = conn
	emit("connect " .. self.name)
	return conn
end
Signal.ConnectParallel = Signal.Connect -- the mock has one thread
function Signal:Once(fn)
	local conn
	conn = self:Connect(function(...)
		conn:Disconnect()
		fn(...)
	end)
	return conn
end
function Signal:Fire(...)
	local list = table.clone(self.handlers)
	for _, h in ipairs(list) do
		if h.Connected then task.spawn(h.fn, ...) end
	end
	local waiting = self.waiters
	if waiting then
		self.waiters = nil
		for _, co in ipairs(waiting) do
			if coroutine.status(co) == "suspended" then
				local ok, err = coroutine.resume(co, ...)
				if not ok then emit("TASK ERROR " .. tostring(err)) print("TASK ERROR", err) end
			end
		end
	end
end
function Signal:Wait()
	if not coroutine.isyieldable() then return nil end
	self.waiters = self.waiters or {}
	table.insert(self.waiters, coroutine.running())
	return coroutine.yield()
end
M.newSignal = newSignal

-- ------------------------------------------------------------------------------------------------ task scheduler (virtual time)
local QUEUE = {} -- { time, seq, co, args }
local SEQ = 0
local function schedule(t, co, args)
	SEQ += 1
	QUEUE[#QUEUE + 1] = { t = t, seq = SEQ, co = co, args = args }
end
local function resume(co, ...)
	local ok, err = coroutine.resume(co, ...)
	if not ok then
		emit("TASK ERROR " .. tostring(err))
		print("TASK ERROR", err)
	end
end
task = {
	spawn = function(fn, ...)
		local co = realType(fn) == "thread" and fn or coroutine.create(fn)
		resume(co, ...)
		return co
	end,
	defer = function(fn, ...)
		local co = realType(fn) == "thread" and fn or coroutine.create(fn)
		schedule(M.NOW, co, { ... })
		return co
	end,
	delay = function(t, fn, ...)
		local co = coroutine.create(fn)
		schedule(M.NOW + (t or 0), co, { ... })
		return co
	end,
	wait = function(t)
		t = t or 0.03
		if coroutine.isyieldable() then
			schedule(M.NOW + t, coroutine.running(), {})
			coroutine.yield()
		end
		return t
	end,
	cancel = function(co)
		for i, q in ipairs(QUEUE) do if q.co == co then table.remove(QUEUE, i) break end end
	end,
	synchronize = function() end,
	desynchronize = function() end,
}
-- advance the virtual clock and run everything that is due
function M.advance(dt)
	M.NOW += dt
	while true do
		local best, bi = nil, nil
		for i, q in ipairs(QUEUE) do
			if q.t <= M.NOW and (not best or q.t < best.t or (q.t == best.t and q.seq < best.seq)) then best, bi = q, i end
		end
		if not best then break end
		table.remove(QUEUE, bi)
		if coroutine.status(best.co) == "suspended" then resume(best.co, table.unpack(best.args)) end
	end
end
-- the `os` table of the Luau CLI is read-only, so the global `os` is replaced by a proxy with a virtual clock
local realOs = os
M.CLOCK_TICK = 0 -- live scenarios: every os.clock() call advances time a little, so time budgets in the workers run out
os = setmetatable({
	clock = function() M.NOW += M.CLOCK_TICK return M.NOW end,
	time = function() return math.floor(M.NOW) end,
}, { __index = realOs })
tick = function() return M.NOW end
time = function() return M.NOW end
local realCollect = collectgarbage
collectgarbage = function(what, ...)
	if what == "count" then return 12345.5 end
	return realCollect(what, ...)
end

-- ------------------------------------------------------------------------------------------------ Instance
local PARENT_CLASS = {
	Part = "BasePart", MeshPart = "BasePart", WedgePart = "BasePart", TrussPart = "BasePart", SpawnLocation = "BasePart", Terrain = "BasePart",
	BasePart = "PVInstance", Model = "PVInstance", PVInstance = "Instance",
	PointLight = "Light", SpotLight = "Light", SurfaceLight = "Light", Light = "Instance",
	Texture = "Decal", Decal = "FaceInstance", FaceInstance = "Instance",
	LocalScript = "BaseScript", Script = "BaseScript", BaseScript = "LuaSourceContainer", ModuleScript = "LuaSourceContainer", LuaSourceContainer = "Instance",
	ScreenGui = "LayerCollector", LayerCollector = "GuiBase2d", ImageLabel = "GuiObject", TextLabel = "GuiObject", Frame = "GuiObject", TextButton = "GuiObject",
	ViewportFrame = "GuiObject", GuiObject = "GuiBase2d", GuiBase2d = "Instance", Humanoid = "Instance",
}
local STORE = setmetatable({}, { __mode = "k" })
local NEXT_ID = 0
local OBJ = {}
OBJ.__typename = "Instance"
OBJ.__tag = function(o) local s = STORE[o] return s.class .. "#" .. s.id .. (s.props.Name ~= s.class and ("'" .. tostring(s.props.Name)) or "") end
local METHODS = {}
local SIGNAL_NAMES = {
	Changed = true, ChildAdded = true, ChildRemoved = true, DescendantAdded = true, DescendantRemoving = true, AncestryChanged = true,
	Destroying = true, Event = true, Heartbeat = true, RenderStepped = true, Stepped = true, PlayerAdded = true, PlayerRemoving = true,
	CharacterAdded = true, CharacterRemoving = true, Touched = true, InputBegan = true, InputEnded = true,
	Activated = true, FocusLost = true, Focused = true, MouseButton1Click = true, MouseButton1Down = true, MouseButton1Up = true,
	MouseButton2Click = true, MouseEnter = true, MouseLeave = true, MouseMoved = true, InputChanged = true, MouseWheelForward = true, MouseWheelBackward = true,
}
local function isA(class, name)
	local c = class
	while c do
		if c == name then return true end
		c = PARENT_CLASS[c]
	end
	return name == "Instance"
end
local function ancestors(o)
	local list = {}
	local p = STORE[o].parent
	while p do list[#list + 1] = p p = STORE[p].parent end
	return list
end
local function sig(o, name)
	local s = STORE[o]
	local g = s.signals[name]
	if not g then g = newSignal(s.class .. "." .. name) s.signals[name] = g end
	return g
end
local function inGame(o)
	local p = o
	while p do
		if STORE[p].class == "DataModel" then return true end
		p = STORE[p].parent
	end
	return false
end
local function visitDescendants(o, fn)
	for _, c in ipairs(STORE[o].children) do
		fn(c)
		visitDescendants(c, fn)
	end
end
local function checkActors(o)
	if not M.ACTOR_START then return end
	local function check(x)
		local s = STORE[x]
		if s.class == "Actor" and not s.started and inGame(x) then
			s.started = true
			M.ACTOR_START(x)
		end
	end
	check(o)
	visitDescendants(o, check)
end
local function reparent(o, newParent)
	local s = STORE[o]
	if s.destroyed and newParent ~= nil then error("The Parent property of " .. s.props.Name .. " is locked", 0) end
	local old = s.parent
	if old == newParent then return end
	if old then
		local os_ = STORE[old]
		for i, c in ipairs(os_.children) do if c == o then table.remove(os_.children, i) break end end
		-- DescendantRemoving fires before the move, on every old ancestor
		local chain = { old }
		for _, a in ipairs(ancestors(old)) do chain[#chain + 1] = a end
		for _, a in ipairs(chain) do
			local g = STORE[a].signals.DescendantRemoving
			if g then g:Fire(o) end
		end
		local g = STORE[old].signals.ChildRemoved
		if g then g:Fire(o) end
	end
	s.parent = newParent
	if newParent then
		local ns = STORE[newParent]
		ns.children[#ns.children + 1] = o
		local g = ns.signals.ChildAdded
		if g then g:Fire(o) end
		local chain = { newParent }
		for _, a in ipairs(ancestors(newParent)) do chain[#chain + 1] = a end
		for _, a in ipairs(chain) do
			local gg = STORE[a].signals.DescendantAdded
			if gg then gg:Fire(o) end
		end
		checkActors(o)
	end
	local ac = s.signals.AncestryChanged
	if ac then ac:Fire(o, newParent) end
	emit("parent " .. fmt(o) .. " -> " .. (newParent and fmt(newParent) or "nil"))
end

local function newInstance(class)
	NEXT_ID += 1
	local o = setmetatable({}, OBJ)
	STORE[o] = { class = class, id = NEXT_ID, props = { Name = class, ClassName = class }, children = {}, parent = nil, signals = {}, attrs = {}, destroyed = false }
	local defaults = M.DEFAULTS[class]
	if defaults then for k, v in pairs(defaults) do STORE[o].props[k] = v() end end
	return o
end
M.newInstance = newInstance
M.STORE = STORE
local function const(v) return function() return v end end
local DECAL = {
	Transparency = const(0), ZIndex = const(1), Texture = const(""), Face = function() return Enum.NormalId.Front end,
	Color3 = function() return Color3.new(1, 1, 1) end,
}
local TEXTURE = {
	Transparency = const(0), ZIndex = const(1), Texture = const(""), Face = function() return Enum.NormalId.Front end,
	Color3 = function() return Color3.new(1, 1, 1) end, StudsPerTileU = const(2), StudsPerTileV = const(2), OffsetStudsU = const(0), OffsetStudsV = const(0),
}
local LIGHT = { Enabled = const(true), Brightness = const(1), Range = const(8), Color = function() return Color3.new(1, 1, 1) end, Shadows = const(false) }
M.DEFAULTS = {
	Decal = DECAL, Texture = TEXTURE, PointLight = LIGHT,
	SurfaceLight = { Enabled = const(true), Brightness = const(1), Range = const(16), Angle = const(90), Color = function() return Color3.new(1, 1, 1) end, Shadows = const(false), Face = function() return Enum.NormalId.Front end },
	SpotLight = { Enabled = const(true), Brightness = const(1), Range = const(16), Angle = const(90), Color = function() return Color3.new(1, 1, 1) end, Shadows = const(false), Face = function() return Enum.NormalId.Front end },
	Fire = { Enabled = const(true), Size = const(5), Color = function() return Color3.fromRGB(236, 139, 70) end, SecondaryColor = function() return Color3.fromRGB(139, 80, 55) end },
	Smoke = { Enabled = const(true), Size = const(1), RiseVelocity = const(1), Opacity = const(0.5), Color = function() return Color3.fromRGB(100, 100, 100) end },
	Attachment = { CFrame = function() return CFrame.new(0, 1, 0) end },
	ParticleEmitter = { Speed = function() return NumberRange.new(5, 5) end, EmissionDirection = function() return Enum.NormalId.Top end, Enabled = const(true), Rate = const(20), Texture = const(""), Lifetime = function() return NumberRange.new(5, 10) end, Size = function() return NumberSequence.new(1) end,
		Transparency = function() return NumberSequence.new(0) end, Color = function() return ColorSequence.new(Color3.new(1, 1, 1)) end, LightEmission = const(0), LightInfluence = const(1) },
	SurfaceAppearance = { ColorMap = const(""), NormalMap = const(""), RoughnessMap = const(""), MetalnessMap = const(""), AlphaMode = function() return Enum.AlphaMode.Overlay end },
	Sky = {}, Atmosphere = {},
	Actor = {}, Folder = {}, ScreenGui = { Enabled = function() return true end },
	LocalScript = { Enabled = function() return true end },
	ImageLabel = { Visible = function() return true end }, TextLabel = { Visible = function() return true end, Text = function() return "" end },
	TextButton = { Visible = function() return true end, Text = function() return "" end }, TextBox = { Visible = function() return true end, Text = function() return "" end },
	ViewportFrame = { Visible = function() return true end },
	BasePart = {},
}

OBJ.__index = function(o, k)
	local s = STORE[o]
	local v = s.props[k]
	if v ~= nil then return v end
	if k == "Parent" then return s.parent end
	local m = METHODS[k]
	if m then return m end
	if SIGNAL_NAMES[k] then return sig(o, k) end
	if k == "Position" and s.props.CFrame then return s.props.CFrame.Position end
	if k == "WorldCFrame" and s.parent and STORE[s.parent].props.CFrame then return STORE[s.parent].props.CFrame * (s.props.CFrame or CFrame.identity) end
	for _, c in ipairs(s.children) do
		if STORE[c].props.Name == k then return c end
	end
	return nil
end
OBJ.__newindex = function(o, k, v)
	local s = STORE[o]
	if k == "Parent" then return reparent(o, v) end
	local old = s.props[k]
	s.props[k] = v
	emit("set " .. fmt(o) .. "." .. tostring(k) .. " = " .. fmt(v))
	if old ~= v then
		local g = s.signals.Changed
		if g then g:Fire(k) end
		local pc = s.signals["PC:" .. tostring(k)]
		if pc then pc:Fire() end
	end
end

function METHODS.Destroy(o)
	local s = STORE[o]
	if s.destroyed then return end
	emit("destroy " .. fmt(o))
	for _, c in ipairs(table.clone(s.children)) do METHODS.Destroy(c) end
	reparent(o, nil)
	s.destroyed = true
	local g = s.signals.Destroying
	if g then g:Fire() end
end
function METHODS.ClearAllChildren(o) for _, c in ipairs(table.clone(STORE[o].children)) do METHODS.Destroy(c) end end
function METHODS.GetChildren(o) return table.clone(STORE[o].children) end
function METHODS.GetDescendants(o)
	local list = {}
	visitDescendants(o, function(c) list[#list + 1] = c end)
	return list
end
function METHODS.IsA(o, name) return isA(STORE[o].class, name) end
function METHODS.IsDescendantOf(o, anc)
	for _, a in ipairs(ancestors(o)) do if a == anc then return true end end
	return false
end
function METHODS.IsAncestorOf(o, d) return METHODS.IsDescendantOf(d, o) end
function METHODS.FindFirstChild(o, name, recursive)
	for _, c in ipairs(STORE[o].children) do if STORE[c].props.Name == name then return c end end
	if recursive then
		for _, c in ipairs(STORE[o].children) do
			local r = METHODS.FindFirstChild(c, name, true)
			if r then return r end
		end
	end
	return nil
end
function METHODS.WaitForChild(o, name) return METHODS.FindFirstChild(o, name) end
function METHODS.FindFirstChildOfClass(o, class)
	for _, c in ipairs(STORE[o].children) do if STORE[c].class == class then return c end end
	return nil
end
function METHODS.FindFirstChildWhichIsA(o, class)
	for _, c in ipairs(STORE[o].children) do if isA(STORE[c].class, class) then return c end end
	return nil
end
function METHODS.FindFirstAncestorOfClass(o, class)
	for _, a in ipairs(ancestors(o)) do if STORE[a].class == class then return a end end
	return nil
end
function METHODS.GetFullName(o)
	local names = { STORE[o].props.Name }
	for _, a in ipairs(ancestors(o)) do table.insert(names, 1, STORE[a].props.Name) end
	return table.concat(names, ".")
end
function METHODS.SetAttribute(o, k, v) STORE[o].attrs[k] = v end
function METHODS.GetAttribute(o, k) return STORE[o].attrs[k] end
function METHODS.GetAttributes(o) return table.clone(STORE[o].attrs) end
function METHODS.GetPropertyChangedSignal(o, name)
	local s = STORE[o]
	local key = "PC:" .. name
	local g = s.signals[key]
	if not g then g = newSignal(s.class .. ".PC." .. name) s.signals[key] = g end
	return g
end
function METHODS.GetAttributeChangedSignal(o, name) return METHODS.GetPropertyChangedSignal(o, "attr:" .. name) end
function METHODS.Clone(o)
	local s = STORE[o]
	local c = newInstance(s.class)
	for k, v in pairs(s.props) do STORE[c].props[k] = v end
	for k, v in pairs(s.attrs) do STORE[c].attrs[k] = v end
	STORE[c].source = s.source
	for _, ch in ipairs(s.children) do
		local cc = METHODS.Clone(ch)
		reparent(cc, c)
	end
	return c
end
-- class specific
-- messages between Actors are copied: no functions, threads, or tables that carry a metatable of their own
local function checkMessage(v, path, depth)
	local t = realType(v)
	if t == "function" or t == "thread" then emit("VIOLATION SendMessage payload contains a " .. t .. " at " .. path) return end
	if t == "table" and depth < 6 then
		local mt = getmetatable(v)
		if mt and not mt.__typename then emit("VIOLATION SendMessage payload contains a table with a metatable at " .. path) return end
		if not mt then
			for k, x in pairs(v) do checkMessage(x, path .. "." .. tostring(k), depth + 1) end
		end
	end
end
function METHODS.SendMessage(o, topic, ...)
	for i = 1, select("#", ...) do checkMessage((select(i, ...)), "arg" .. i, 0) end
	emit("SendMessage " .. fmt(o) .. " " .. tostring(topic) .. " " .. fmtArgs(...))
	if M.LIVE then
		local fn = STORE[o].binds and STORE[o].binds[topic]
		if fn then task.spawn(fn, ...) else emit("MESSAGE DROPPED (no handler) " .. tostring(topic)) end
		return
	end
	M.OUTBOX[#M.OUTBOX + 1] = { actor = o, topic = topic, args = { ... } }
end
function METHODS.BindToMessage(o, topic, fn)
	local s = STORE[o]
	s.binds = s.binds or {}
	s.binds[topic] = fn
	return { Disconnect = function() s.binds[topic] = nil end }
end
METHODS.BindToMessageParallel = METHODS.BindToMessage
function METHODS.GetActor(o)
	for _, a in ipairs(ancestors(o)) do if STORE[a].class == "Actor" then return a end end
	return nil
end
function METHODS.Fire(o, ...)
	emit("Fire " .. fmt(o) .. " " .. fmtArgs(...))
	sig(o, "Event"):Fire(...)
end
-- Roblox rules for EditableImage pixel access: whole numbers, inside the image, buffer = width * height * 4 bytes
local function checkRect(what, o, pos, size, buf)
	local isz = STORE[o].props.Size
	local function whole(n) return n == math.floor(n) end
	if not (whole(pos.X) and whole(pos.Y) and whole(size.X) and whole(size.Y)) then emit("VIOLATION " .. what .. ": not whole numbers " .. fmt(pos) .. " " .. fmt(size)) end
	if pos.X < 0 or pos.Y < 0 or size.X < 0 or size.Y < 0 or pos.X + size.X > isz.X or pos.Y + size.Y > isz.Y then
		emit("VIOLATION " .. what .. ": rectangle " .. fmt(pos) .. " " .. fmt(size) .. " outside image " .. fmt(isz))
	end
	if buf and buffer.len(buf) ~= math.floor(size.X) * math.floor(size.Y) * 4 then
		emit("VIOLATION " .. what .. ": buffer of " .. buffer.len(buf) .. " bytes for " .. fmt(size))
	end
end
function METHODS.WritePixelsBuffer(o, pos, size, buf)
	checkRect("WritePixelsBuffer", o, pos, size, buf)
	if M.KEEP_PIXELS then
		local s = STORE[o]
		local isz = s.props.Size
		if not s.pixels then s.pixels = buffer.create(math.floor(isz.X * isz.Y * 4)) end
		for row = 0, math.floor(size.Y) - 1 do
			buffer.copy(s.pixels, (math.floor(pos.Y) + row) * math.floor(isz.X) * 4 + math.floor(pos.X) * 4, buf, row * math.floor(size.X) * 4, math.floor(size.X) * 4)
		end
	end
	emit("WritePixelsBuffer " .. fmt(o) .. " " .. fmt(pos) .. " " .. fmt(size) .. " " .. fmt(buf))
	M.PIXEL_WRITES += 1
end
function METHODS.ReadPixelsBuffer(o, pos, size)
	checkRect("ReadPixelsBuffer", o, pos, size, nil)
	emit("ReadPixelsBuffer " .. fmt(o) .. " " .. fmt(pos) .. " " .. fmt(size))
	local out = buffer.create(math.max(0, math.floor(size.X * size.Y * 4)))
	local s = STORE[o]
	if s.pixels then
		local isz = s.props.Size
		for row = 0, math.floor(size.Y) - 1 do
			buffer.copy(out, row * math.floor(size.X) * 4, s.pixels, (math.floor(pos.Y) + row) * math.floor(isz.X) * 4 + math.floor(pos.X) * 4, math.floor(size.X) * 4)
		end
	end
	return out
end
function METHODS.WritePixels(o, pos, size, t) emit("WritePixels " .. fmt(o) .. " " .. fmt(pos) .. " " .. fmt(size)) end
function METHODS.ReadPixels(o, pos, size)
	local t = {}
	for i = 1, math.floor(size.X * size.Y * 4) do t[i] = 0 end
	return t
end
function METHODS.GetMaterialColor(o, mat)
	local h = 0
	for i = 1, #mat.Name do h = (h * 7 + string.byte(mat.Name, i)) % 255 end
	return Color3.fromRGB(h, 255 - h, 128)
end
function METHODS.GetSunDirection(o) return vec3(0.3, 0.8, 0.5).Unit end
function METHODS.GetMoonDirection(o) return -vec3(0.3, 0.8, 0.5).Unit end
function METHODS.GetPlayers(o)
	local list = {}
	for _, c in ipairs(STORE[o].children) do if STORE[c].class == "Player" then list[#list + 1] = c end end
	return list
end
function METHODS.GetService(o, name) return M.service(name) end
function METHODS.HasAppearanceLoaded() return true end
function METHODS.IsFocused() return false end
function METHODS.CaptureFocus() end
function METHODS.ReleaseFocus() end
function METHODS.WorldToViewportPoint(o, point)
	local s = STORE[o].props
	local rel = s.CFrame:PointToObjectSpace(point)
	local depth = -rel.Z
	local vp = s.ViewportSize
	local tanHalf = math.tan(math.rad(s.FieldOfView) / 2)
	local x, y = 0, 0
	if depth ~= 0 then
		x = rel.X / (depth * tanHalf * (vp.X / vp.Y))
		y = rel.Y / (depth * tanHalf)
	end
	local sx, sy = (x * 0.5 + 0.5) * vp.X, (0.5 - y * 0.5) * vp.Y
	return vec3(sx, sy, depth), depth > 0 and sx >= 0 and sx <= vp.X and sy >= 0 and sy <= vp.Y
end
METHODS.WorldToScreenPoint = METHODS.WorldToViewportPoint
function METHODS.ViewportPointToRay(o, x, y)
	local s = STORE[o].props
	local vp = s.ViewportSize
	local tanHalf = math.tan(math.rad(s.FieldOfView) / 2)
	local nx, ny = (x / vp.X - 0.5) * 2 * tanHalf * (vp.X / vp.Y), (0.5 - y / vp.Y) * 2 * tanHalf
	local dir = s.CFrame:VectorToWorldSpace(vec3(nx, ny, -1)).Unit
	return { Origin = s.CFrame.Position, Direction = dir }
end
METHODS.ScreenPointToRay = METHODS.ViewportPointToRay
function METHODS.IsClient() return true end
function METHODS.IsServer() return false end
function METHODS.IsStudio() return true end
function METHODS.IsRunning() return true end
function METHODS.CreateEditableImage(o, opts)
	local img = newInstance("EditableImage")
	STORE[img].props.Size = opts and opts.Size or vec2(1, 1)
	local sz = STORE[img].props.Size
	if sz.X < 1 or sz.Y < 1 or sz.X > 1024 or sz.Y > 1024 or sz.X ~= math.floor(sz.X) or sz.Y ~= math.floor(sz.Y) then
		emit("VIOLATION CreateEditableImage size " .. fmt(sz) .. " (1..1024, whole numbers)")
	end
	emit("CreateEditableImage " .. fmt(STORE[img].props.Size))
	M.IMAGES += 1
	return img
end
function METHODS.CreateEditableImageAsync(o, content)
	local uri = content and (content.Uri or "?") or "?"
	emit("CreateEditableImageAsync " .. tostring(uri))
	if M.BAD_IMAGES and M.BAD_IMAGES[uri] then error("image failed: " .. tostring(uri), 0) end
	local img = newInstance("EditableImage")
	STORE[img].props.Size = vec2(8, 8)
	local h = 0
	for i = 1, #uri do h = (h * 31 + string.byte(uri, i)) % 9973 end
	local px = buffer.create(8 * 8 * 4)
	for y = 0, 7 do for x = 0, 7 do
		local o = (y * 8 + x) * 4
		buffer.writeu8(px, o, (x * 31 + h) % 180 + 60)
		buffer.writeu8(px, o + 1, (y * 29 + h * 3) % 180 + 40)
		buffer.writeu8(px, o + 2, ((x + y) * 23 + h * 7) % 160 + 50)
		buffer.writeu8(px, o + 3, 255)
	end end
	STORE[img].pixels = px
	return img
end
function METHODS.PreloadAsync(o, list) emit("PreloadAsync " .. tostring(#list)) end
local function excluded(part, params)
	local list = params and params.FilterDescendantsInstances or {}
	local include = params and params.FilterType and (params.FilterType.Name == "Include" or params.FilterType.Name == "Whitelist")
	local hit = false
	for _, x in ipairs(list) do
		if x == part or METHODS.IsDescendantOf(part, x) then hit = true break end
	end
	if include then return not hit end
	return hit
end
-- slab test of a ray against a box in the part's own space; returns t, local normal
local function boxHit(part, origin, dir)
	local props = STORE[part].props
	local cfv, size = props.CFrame, props.Size
	local o = cfv:PointToObjectSpace(origin)
	local d = cfv:VectorToObjectSpace(dir)
	local half = { size.X / 2, size.Y / 2, size.Z / 2 }
	local oc, dc = { o.X, o.Y, o.Z }, { d.X, d.Y, d.Z }
	local tmin, tmax, axisMin, signMin = -math.huge, math.huge, 0, 1
	for i = 1, 3 do
		if math.abs(dc[i]) < 1e-12 then
			if oc[i] < -half[i] or oc[i] > half[i] then return nil end
		else
			local t1, t2 = (-half[i] - oc[i]) / dc[i], (half[i] - oc[i]) / dc[i]
			local sgn = -1
			if t1 > t2 then t1, t2 = t2, t1 sgn = 1 end
			if t1 > tmin then tmin, axisMin, signMin = t1, i, sgn end
			if t2 < tmax then tmax = t2 end
			if tmin > tmax then return nil end
		end
	end
	if tmin < 0 then return nil end -- the ray starts inside: Roblox reports no hit on the inside of a part
	local n = { 0, 0, 0 }
	n[axisMin] = signMin
	return tmin, cfv:VectorToWorldSpace(vec3(n[1], n[2], n[3]))
end
local function sphereHit(part, origin, dir)
	local props = STORE[part].props
	local center, r = props.CFrame.Position, props.Size.X / 2
	local oc = origin - center
	local a = dir:Dot(dir)
	local b = 2 * oc:Dot(dir)
	local c = oc:Dot(oc) - r * r
	local disc = b * b - 4 * a * c
	if disc < 0 then return nil end
	local t = (-b - math.sqrt(disc)) / (2 * a)
	if t < 0 then return nil end
	return t, (origin + dir * t - center).Unit
end
function METHODS.Raycast(o, origin, dir, params)
	M.RAYCASTS += 1
	local bestT, bestPart, bestN = 2, nil, nil -- t in 0..1 (the direction vector carries the length)
	local function consider(part)
		local s = STORE[part]
		if s.class ~= "Terrain" and isA(s.class, "BasePart") and s.props.CanQuery ~= false and not excluded(part, params) then
			local t, n
			if s.props.Shape and s.props.Shape.Name == "Ball" then t, n = sphereHit(part, origin, dir) else t, n = boxHit(part, origin, dir) end
			if t and t <= 1 and t < bestT then bestT, bestPart, bestN = t, part, n end
		end
	end
	local function scan(x) for _, c in ipairs(STORE[x].children) do consider(c) scan(c) end end
	scan(o)
	if not bestPart then return nil end
	return { Instance = bestPart, Position = origin + dir * bestT, Normal = bestN, Material = STORE[bestPart].props.Material, Distance = bestT * dir.Magnitude }
end
function METHODS.GetPivot(o) return STORE[o].props.CFrame or CFrame.new() end
function METHODS.GetBoundingBox(o) return CFrame.new(), vec3(4, 6, 2) end
function METHODS.SetPrimaryPartCFrame(o, c) STORE[o].props.CFrame = c end
function METHODS.GetExtentsSize(o) return vec3(4, 6, 2) end

-- the scenario starts counting from here, so a different module layout does not shift instance ids
function M.resetTrace()
	NEXT_ID = 1000
	for i = #TRACE, 1, -1 do TRACE[i] = nil end
end

M.OUTBOX = {}
M.RAYCASTS = 0
M.PIXEL_WRITES = 0
M.IMAGES = 0

Instance = { new = function(class, parent)
	local o = newInstance(class)
	emit("new " .. class .. "#" .. STORE[o].id)
	if parent then reparent(o, parent) end
	return o
end }

-- ------------------------------------------------------------------------------------------------ DataModel and services
local game_ = newInstance("DataModel")
STORE[game_].props.Name = "Game"
local SERVICES = {}
function M.service(name)
	local s = SERVICES[name]
	if s then return s end
	s = newInstance(name)
	STORE[s].props.Name = name
	SERVICES[name] = s
	reparent(s, game_)
	return s
end
game = game_
-- properties that exist on DataModel
STORE[game_].props.GameId = 1
STORE[game_].props.PlaceId = 1
local ws = M.service("Workspace")
workspace = ws
local camera = newInstance("Camera")
STORE[camera].props.CFrame = lookAt(vec3(0, 6, 20), vec3(0, 3, 0))
STORE[camera].props.FieldOfView = 70
STORE[camera].props.ViewportSize = vec2(1280, 720)
STORE[camera].props.CameraType = Enum.CameraType.Custom
reparent(camera, ws)
STORE[ws].props.CurrentCamera = camera
local terrain = newInstance("Terrain")
STORE[terrain].props.CFrame = CFrame.new(0, 0, 0)
STORE[terrain].props.Size = vec3(2044, 252, 2044)
reparent(terrain, ws)
STORE[ws].props.Terrain = terrain
STORE[ws].props.Gravity = 196.2

local lighting = M.service("Lighting")
local LP = STORE[lighting].props
LP.Ambient = Color3.fromRGB(70, 70, 70)
LP.OutdoorAmbient = Color3.fromRGB(70, 70, 70)
LP.Brightness = 2
LP.ClockTime = 14
LP.ExposureCompensation = 0
LP.ColorShift_Top = Color3.new(0, 0, 0)
LP.ColorShift_Bottom = Color3.new(0, 0, 0)
LP.FogEnd = 100000
LP.FogStart = 0
LP.FogColor = Color3.fromRGB(192, 192, 192)
LP.GeographicLatitude = 41.7
LP.TimeOfDay = "14:00:00"

local players = M.service("Players")
local player = newInstance("Player")
STORE[player].props.Name = "Tester"
STORE[player].props.UserId = 42
reparent(player, players)
local pgui = newInstance("PlayerGui")
reparent(pgui, player)
STORE[players].props.LocalPlayer = player
M.player, M.playerGui, M.workspace, M.camera, M.lighting = player, pgui, ws, camera, lighting
M.game = game_

M.service("RunService")
M.service("AssetService")
M.service("MarketplaceService")
M.service("ContentProvider")
M.service("UserInputService")
M.service("GuiService")
M.service("TweenService")
M.service("Debris")

-- sky helper for scenarios
function M.addSky()
	local sky = newInstance("Sky")
	for _, face in ipairs({ "SkyboxBk", "SkyboxDn", "SkyboxFt", "SkyboxLf", "SkyboxRt", "SkyboxUp" }) do
		STORE[sky].props[face] = "rbxassetid://" .. (1000 + #face)
	end
	reparent(sky, lighting)
	return sky
end

function M.part(name, class, props)
	local p = newInstance(class or "Part")
	STORE[p].props.Name = name
	local d = { CFrame = CFrame.new(0, 0, 0), Size = vec3(4, 1, 2), Color = Color3.fromRGB(163, 162, 165), Material = Enum.Material.Plastic,
		Transparency = 0, Reflectance = 0, Anchored = true, CanCollide = true, CanQuery = true, Shape = Enum.PartType and Enum.PartType.Block }
	for k, v in pairs(d) do STORE[p].props[k] = v end
	for k, v in pairs(props or {}) do STORE[p].props[k] = v end
	return p
end

function M.newModuleTree()
	return nil
end

return M
