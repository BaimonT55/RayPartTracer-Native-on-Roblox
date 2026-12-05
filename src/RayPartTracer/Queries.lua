--!strict
-- QUERIES
-- -------
-- Small ready-to-use questions built on top of the Tracer, such as
-- "can this position see that part?". Penetration is NOT used here: anything
-- the filter allows counts as a blocker.
--
-- IMPORTANT: every internal trace passes maxPenetrations = 0. Without that, a
-- global rule set through SetConfig would make these checks see THROUGH walls.
--
-- Tunable values (Config): epsilon, overshoot, cornerInset.

local Types = require(script.Parent.Types)
local Config = require(script.Parent.Config)
local Tracer = require(script.Parent.Tracer)

local Queries = {}

-- Is there a clear line between `origin` and `point`?
-- Returns: (canSee, blockingHit). blockingHit is nil when the way is clear.
function Queries.CanSeePoint(origin: Vector3, point: Vector3, raycastParams: RaycastParams?): (boolean, RaycastResult?)
	local cfg = Config.Read()
	local offset = point - origin
	-- Already at the point: trivially visible.
	if offset.Magnitude <= cfg.epsilon then
		return true, nil
	end
	-- Shoot exactly up to the point. If the ray hits anything on the way,
	-- finalHit is that blocker; if it hits nothing, the view is clear.
	local result = Tracer.Trace(origin, offset, {
		maxDistance = offset.Magnitude,
		maxPenetrations = 0,
		raycastParams = raycastParams,
	})
	return result.finalHit == nil, result.finalHit
end

-- Can a ray from `origin` reach `targetPart` before hitting anything else?
-- Returns: (canSee, hit). On success `hit` is the surface of targetPart; on
-- failure it is the first thing that blocked the view (may be nil).
--
-- By default only the part's CENTER is tested. A big part, or one partly
-- covered by something, can fail that single test even though it is visible.
-- Set options.sampleCorners = true to test the center plus 8 points near its
-- corners (9 rays total). Visible if ANY of them reaches the part.
--
-- Requires targetPart.CanQuery = true, otherwise rays pass right through it.
function Queries.CanSeePart(
	origin: Vector3,
	targetPart: BasePart,
	options: Types.CanSeeOptions?
): (boolean, RaycastResult?)
	local opts: Types.CanSeeOptions = options or {}
	local cfg = Config.Read()

	-- A part with CanQuery off can never be hit by raycasts. Tell the developer
	-- instead of silently returning a confusing "false".
	if not targetPart.CanQuery then
		warn(("CanSeePart: %s has CanQuery = false, so rays can never hit it"):format(targetPart:GetFullName()))
		return false, nil
	end

	-- Build the list of points to aim at.
	local points: { Vector3 } = { targetPart.Position }
	if opts.sampleCorners then
		-- The points lie at (Size * cornerInset) from the centre along each axis.
		-- 0.5 would be exactly the corner; the default 0.45 keeps the points
		-- slightly INSIDE the part, so a ray aimed at a corner still hits the
		-- part's surface.
		local half = targetPart.Size * cfg.cornerInset
		for _, x in { -1, 1 } do
			for _, y in { -1, 1 } do
				for _, z in { -1, 1 } do
					-- PointToWorldSpace converts from the part's local space
					-- to the world, so rotated parts work correctly.
					table.insert(points, targetPart.CFrame:PointToWorldSpace(Vector3.new(x * half.X, y * half.Y, z * half.Z)))
				end
			end
		end
	end

	local firstBlocker: RaycastResult? = nil
	for _, point in points do
		local offset = point - origin
		-- Origin is inside/at the part: counts as seeing it.
		if offset.Magnitude <= cfg.epsilon then
			return true, nil
		end

		local result = Tracer.Trace(origin, offset, {
			maxDistance = offset.Magnitude + cfg.overshoot,
			maxPenetrations = 0,
			raycastParams = opts.raycastParams,
		})
		local hit = result.finalHit

		-- Success: the first thing this ray hit was our target part.
		if hit and hit.Instance == targetPart then
			return true, hit
		end
		-- Remember the first blocker so we can report it if every ray fails.
		if not firstBlocker then
			firstBlocker = hit
		end
	end

	return false, firstBlocker
end

return Queries
