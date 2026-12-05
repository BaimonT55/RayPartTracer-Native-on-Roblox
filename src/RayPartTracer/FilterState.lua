--!strict
-- FILTER STATE
-- ------------
-- A small wrapper around RaycastParams. Its job is to let the Tracer say
-- "ignore this object from now on" without caring HOW that is done.
--
-- Why it exists:
--   * Include and Exclude filters behave differently when you want to skip
--     an object. All of that complexity lives here, in one place.
--   * It copies the caller's RaycastParams so we never change their settings.
--   * If Roblox changes the RaycastParams API someday, only this file needs
--     updating.

local Workspace = game:GetService("Workspace")

local FilterState = {}
FilterState.__index = FilterState

-- Standard Luau "class" typing pattern: describe the fields, then build the
-- type from a table that uses FilterState as its metatable.
type Fields = { _params: RaycastParams }
export type FilterState = typeof(setmetatable({} :: Fields, FilterState))

-- Create a FilterState from the caller's RaycastParams (or defaults if nil).
-- We build a NEW RaycastParams and copy each setting over, so the original
-- stays untouched and can be reused for other raycasts.
function FilterState.new(source: RaycastParams?): FilterState
	local params = RaycastParams.new()
	if source then
		params.FilterType = source.FilterType
		-- table.clone: reading FilterDescendantsInstances gives a table; we
		-- copy it so adding to ours can never affect the caller's list.
		params.FilterDescendantsInstances = table.clone(source.FilterDescendantsInstances)
		params.IgnoreWater = source.IgnoreWater
		params.CollisionGroup = source.CollisionGroup
		params.RespectCanCollide = source.RespectCanCollide
	end
	return setmetatable({ _params = params }, FilterState)
end

-- Make `instance` (and all its descendants) invisible to future raycasts.
-- Returns true if it worked, false if it was impossible.
--
--   Exclude filter: simply add the instance to the exclude list. Always works.
--   Include filter: the list says what CAN be hit, so to hide something we
--     must REMOVE it from the list. That only works if the instance is listed
--     directly. If it is only a descendant of something listed, we cannot
--     hide it and return false (the Tracer then treats it as solid).
function FilterState.Skip(self: FilterState, instance: Instance): boolean
	-- Reading the property returns a copy, so we edit the copy and assign it
	-- back at the end. Editing in place would do nothing.
	local list = self._params.FilterDescendantsInstances
	if self._params.FilterType == Enum.RaycastFilterType.Exclude then
		table.insert(list, instance)
	else
		local index = table.find(list, instance)
		if not index then
			return false
		end
		table.remove(list, index)
	end
	self._params.FilterDescendantsInstances = list
	return true
end

-- Fire a ray using the current filter.
-- `direction` is a full vector: its length is how far the ray travels.
-- Returns nil if nothing was hit.
function FilterState.Raycast(self: FilterState, origin: Vector3, direction: Vector3): RaycastResult?
	return Workspace:Raycast(origin, direction, self._params)
end

return FilterState
