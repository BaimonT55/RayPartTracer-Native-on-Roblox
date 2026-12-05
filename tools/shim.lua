-- Minimal Roblox shims so pure-maths modules run under the plain Luau CLI.
local V = {}
V.__index = function(t, k)
	if k == "Magnitude" then return math.sqrt(t.X*t.X + t.Y*t.Y + t.Z*t.Z) end
	if k == "Unit" then local m = math.sqrt(t.X*t.X + t.Y*t.Y + t.Z*t.Z); if m == 0 then return t end return setmetatable({X=t.X/m,Y=t.Y/m,Z=t.Z/m}, V) end
	return V[k]
end
local function vec(x, y, z) return setmetatable({X = x, Y = y, Z = z}, V) end
function V.Dot(a, b) return a.X*b.X + a.Y*b.Y + a.Z*b.Z end
function V.Cross(a, b) return vec(a.Y*b.Z - a.Z*b.Y, a.Z*b.X - a.X*b.Z, a.X*b.Y - a.Y*b.X) end
function V.Lerp(a, b, t) return vec(a.X+(b.X-a.X)*t, a.Y+(b.Y-a.Y)*t, a.Z+(b.Z-a.Z)*t) end
V.__add = function(a, b) return vec(a.X+b.X, a.Y+b.Y, a.Z+b.Z) end
V.__sub = function(a, b) return vec(a.X-b.X, a.Y-b.Y, a.Z-b.Z) end
V.__unm = function(a) return vec(-a.X, -a.Y, -a.Z) end
V.__mul = function(a, b)
	if type(a) == "number" then return vec(a*b.X, a*b.Y, a*b.Z) end
	if type(b) == "number" then return vec(a.X*b, a.Y*b, a.Z*b) end
	return vec(a.X*b.X, a.Y*b.Y, a.Z*b.Z)
end
V.__div = function(a, b)
	if type(b) == "number" then return vec(a.X/b, a.Y/b, a.Z/b) end
	return vec(a.X/b.X, a.Y/b.Y, a.Z/b.Z)
end
V.__eq = function(a, b) return a.X == b.X and a.Y == b.Y and a.Z == b.Z end
Vector3 = { new = function(x, y, z) return vec(x or 0, y or 0, z or 0) end,
	zero = vec(0,0,0), one = vec(1,1,1), xAxis = vec(1,0,0), yAxis = vec(0,1,0), zAxis = vec(0,0,1) }

-- CFrame = rotation matrix r (rows) + position p
local C = {}
local function cf(r, p) return setmetatable({r = r, p = p}, C) end
local I = {{1,0,0},{0,1,0},{0,0,1}}
local function mm(a, b) local o = {} for i=1,3 do o[i] = {} for j=1,3 do o[i][j] = a[i][1]*b[1][j]+a[i][2]*b[2][j]+a[i][3]*b[3][j] end end return o end
local function mv(m, v) return vec(m[1][1]*v.X+m[1][2]*v.Y+m[1][3]*v.Z, m[2][1]*v.X+m[2][2]*v.Y+m[2][3]*v.Z, m[3][1]*v.X+m[3][2]*v.Y+m[3][3]*v.Z) end
local function mvT(m, v) return vec(m[1][1]*v.X+m[2][1]*v.Y+m[3][1]*v.Z, m[1][2]*v.X+m[2][2]*v.Y+m[3][2]*v.Z, m[1][3]*v.X+m[2][3]*v.Y+m[3][3]*v.Z) end
C.__index = function(t, k)
	if k == "Position" then return t.p end
	return C[k]
end
function C.VectorToWorldSpace(c, v) return mv(c.r, v) end
function C.VectorToObjectSpace(c, v) return mvT(c.r, v) end
function C.PointToObjectSpace(c, v) return mvT(c.r, v - c.p) end
C.__add = function(a, b) return cf(a.r, a.p + b) end
CFrame = { new = function(x, y, z) if x == nil then return cf(I, Vector3.zero) end if type(x) == "table" then return cf(I, x) end return cf(I, vec(x,y,z)) end,
	Angles = function(rx, ry, rz)
		local cx, sx, cy, sy, cz, sz = math.cos(rx), math.sin(rx), math.cos(ry), math.sin(ry), math.cos(rz), math.sin(rz)
		local Rx = {{1,0,0},{0,cx,-sx},{0,sx,cx}}; local Ry = {{cy,0,sy},{0,1,0},{-sy,0,cy}}; local Rz = {{cz,-sz,0},{sz,cz,0},{0,0,1}}
		return cf(mm(mm(Rx, Ry), Rz), Vector3.zero)
	end }

Color3 = { new = function(r, g, b) return {R = r, G = g, B = b} end, fromRGB = function(r, g, b) return {R = r/255, G = g/255, B = b/255} end }
Enum = setmetatable({}, { __index = function(_, k) return setmetatable({}, { __index = function(_, n) return k .. "." .. n end }) end })
local RNG = {}; RNG.__index = RNG
function RNG:NextNumber(a, b) a = a or 0; b = b or 1; self.s = (self.s * 1103515245 + 12345) % 2147483648; return a + (b - a) * (self.s / 2147483648) end
function RNG:NextInteger(a, b) return math.floor(self:NextNumber(a, b + 1 - 1e-9)) end
Random = { new = function(seed) return setmetatable({ s = seed or 1 }, RNG) end }
RaycastParams = { new = function() return { FilterDescendantsInstances = {}, FilterType = nil, IgnoreWater = false } end } -- TraceCore makes these two at load time
OverlapParams = { new = function() return { FilterDescendantsInstances = {}, FilterType = nil } end }
game = setmetatable({}, { __index = function() return function() return {} end end })
workspace = {}

