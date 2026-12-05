--!strict
-- TRACER (the core)
-- -----------------
-- Contains the one loop that fires rays. It deliberately knows NOTHING about
-- drawing, tags, or gameplay. All it does:
--
--     raycast -> ask the rule -> pass through or stop -> repeat
--
-- That makes it easy to test, and you can use it on the server without
-- loading any visual code.
--
-- Settings are read from the global Config at the start of every call, so a
-- later SetConfig affects the next trace without any restart.

local Types = require(script.Parent.Types)
local Config = require(script.Parent.Config)
local FilterState = require(script.Parent.FilterState)

local Tracer = {}

function Tracer.Trace(origin: Vector3, direction: Vector3, options: Types.TraceOptions?): Types.TraceResult
	local opts: Types.TraceOptions = options or {}
	local cfg = Config.Read()
	-- A zero vector has no direction, so .Unit would give NaN. Fail loudly.
	assert(direction.Magnitude > 0, "direction must not be Vector3.zero")

	-- Split `direction` into "which way" (unit) and "how far" (remaining).
	-- Length priority: this call > global default > length of `direction`.
	-- Always capped by cfg.maxRange.
	local unit = direction.Unit
	local remaining = math.clamp(opts.maxDistance or cfg.maxDistance or direction.Magnitude, 0, cfg.maxRange)

	-- Rule priority: this call > global default.
	local rule = opts.rule or cfg.rule

	-- Work out the penetration limit (this call > global default > automatic):
	--   explicit value  -> use it (never below 0)
	--   rule, no limit  -> unlimited (the rule alone decides)
	--   no rule at all  -> 0 (nothing can be penetrated)
	-- To turn penetration OFF for one call while a global rule exists, pass
	-- maxPenetrations = 0 in that call.
	local limit = opts.maxPenetrations or cfg.maxPenetrations
	local maxPenetrations: number
	if limit then
		maxPenetrations = math.max(math.floor(limit), 0)
	elseif rule then
		maxPenetrations = math.huge
	else
		maxPenetrations = 0
	end

	-- Our private copy of the filter. Skipped objects get added here.
	local filter = FilterState.new(opts.raycastParams)

	-- Results we build up while looping.
	local segments: { Types.Segment } = {}
	local penetrated: { Instance } = {}
	local finalHit: RaycastResult? = nil
	local totalDistance = 0
	local currentOrigin = origin -- start of the current segment

	-- cfg.maxIterations is a hard safety limit so a bad rule can never freeze the game.
	for _ = 1, cfg.maxIterations do
		-- No distance left to travel: done.
		if remaining <= 0 then
			break
		end

		-- Shoot from the current start along the same direction.
		local result = filter:Raycast(currentOrigin, unit * remaining)
		-- Where this segment ends: the hit point, or the far end if nothing hit.
		local finish = if result then result.Position else currentOrigin + unit * remaining

		-- Ask the rule whether we may pass through what we hit.
		-- Three conditions must ALL hold:
		--   1. we hit something, there is a rule, and we are under the limit
		--   2. the rule returned an instance that actually contains the hit
		--      (the hit itself or an ancestor). Otherwise skipping it would NOT
		--      remove the hit, and we would hit the same thing again.
		--   3. the filter was able to skip it (see FilterState.Skip)
		local passedThrough: Instance? = nil
		if result and rule and #penetrated < maxPenetrations then
			local candidate = rule(result)
			if
				candidate
				and (result.Instance == candidate or result.Instance:IsDescendantOf(candidate))
				and filter:Skip(candidate)
			then
				passedThrough = candidate
			end
		end

		-- Record this piece of the path.
		table.insert(segments, {
			origin = currentOrigin,
			finish = finish,
			hit = result,
			penetrated = passedThrough,
		})

		local length = (finish - currentOrigin).Magnitude
		totalDistance += length

		-- Hit nothing: the ray flew its whole distance, so we are done.
		if not result then
			break
		end
		-- Hit something solid: this is what stopped the ray.
		if not passedThrough then
			finalHit = result
			break
		end

		-- We passed through. Remember it, subtract the distance already
		-- travelled, and continue from the hit point.
		-- No tiny "nudge" forward is needed: the object is now in the filter,
		-- so the next raycast cannot hit it again, and thin things right behind
		-- it will not be skipped by accident.
		table.insert(penetrated, passedThrough)
		remaining -= length
		currentOrigin = finish
	end

	return {
		segments = segments,
		finalHit = finalHit,
		totalDistance = totalDistance,
		penetrated = penetrated,
	}
end

return Tracer
