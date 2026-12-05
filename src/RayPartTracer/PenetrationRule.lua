--!strict
-- PENETRATION RULES
-- -----------------
-- A rule answers one question: "the ray just hit this - may it pass through?"
-- It is a plain function:   (RaycastResult) -> Instance?
--   * return an Instance  = yes, pass through it (and skip this Instance later)
--   * return nil          = no, it is solid, stop here
--
-- This file provides common rules plus Any/All to combine them. You can also
-- write your own function and pass it as `rule`, for example:
--
--   rule = function(result)
--       if result.Instance.Name == "Window" then return result.Instance end
--       return nil
--   end
--
-- A rule can be passed per call (options.rule) or set globally
-- (SetConfig({ rule = ... })).

local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

local Types = require(script.Parent.Types)

local PenetrationRule = {}

-- Helper: starting at `instance`, walk UP through its parents (Part -> Model ->
-- Folder ...) and return the first one for which `predicate` is true.
-- Stops at Workspace so we never test the whole world.
-- Why walk upward: you usually tag or mark a whole Model, but a ray hits an
-- individual Part inside it. This lets the marker on the Model still count.
local function findSelfOrAncestor(instance: Instance, predicate: (Instance) -> boolean): Instance?
	local current: Instance? = instance
	while current and current ~= Workspace do
		if predicate(current) then
			return current
		end
		current = current.Parent
	end
	return nil
end

-- RULE: pass through anything with a CollectionService tag.
-- The tag can be on the part itself or on any ancestor (e.g. its Model).
-- If the tag is on a Model, the ray passes the whole Model as ONE penetration.
function PenetrationRule.ByTag(tag: string): Types.PenetrationRule
	return function(result)
		return findSelfOrAncestor(result.Instance, function(instance)
			return CollectionService:HasTag(instance, tag)
		end)
	end
end

-- RULE: pass through anything with an Attribute set.
--   ByAttribute("Penetrable")        -> any value except nil/false counts
--   ByAttribute("Type", "Glass")     -> value must equal "Glass"
-- Also checks ancestors, like ByTag.
function PenetrationRule.ByAttribute(name: string, expected: any?): Types.PenetrationRule
	return function(result)
		return findSelfOrAncestor(result.Instance, function(instance)
			local value = instance:GetAttribute(name)
			if expected == nil then
				-- No expected value given: just check the attribute is "on".
				return value ~= nil and value ~= false
			end
			return value == expected
		end)
	end
end

-- RULE: pass through parts made of certain materials, e.g. glass.
--   ByMaterial({ Enum.Material.Glass, Enum.Material.ForceField })
function PenetrationRule.ByMaterial(materials: { Enum.Material }): Types.PenetrationRule
	-- Turn the list into a set once, so each lookup is O(1) instead of a loop.
	local set: { [Enum.Material]: boolean } = {}
	for _, material in materials do
		set[material] = true
	end
	return function(result)
		-- RaycastResult.Material is the material of the exact surface that was hit.
		return if set[result.Material] then result.Instance else nil
	end
end

-- RULE: pass through thin parts (thinnest dimension <= `studs`).
-- Good for thin walls, fences, or cardboard-like props.
-- WARNING: character limbs and torsos are also thin (often under 1.5 studs),
-- so this rule makes rays pass through OTHER PLAYERS too. Combine it with
-- Rules.All(...) or a tag if you only want walls, for example:
--   Rules.All(Rules.ByTag("Wall"), Rules.MaxThickness(2))
function PenetrationRule.MaxThickness(studs: number): Types.PenetrationRule
	return function(result)
		local part = result.Instance
		-- Only BasePart has a Size. Terrain and others are skipped.
		if part:IsA("BasePart") then
			local size = part.Size
			if math.min(size.X, size.Y, size.Z) <= studs then
				return part
			end
		end
		return nil
	end
end

-- COMBINATOR: passes if ANY of the rules passes. The first match wins.
--   Rules.Any(Rules.ByTag("Glass"), Rules.MaxThickness(1))
function PenetrationRule.Any(...: Types.PenetrationRule): Types.PenetrationRule
	-- `...` is the list of rules given by the caller; pack them into a table.
	local rules: { Types.PenetrationRule } = { ... }
	return function(result)
		for _, rule in rules do
			local instance = rule(result)
			if instance then
				return instance
			end
		end
		return nil
	end
end

-- COMBINATOR: passes only if ALL rules pass. Returns the first rule's instance.
--   Rules.All(Rules.ByTag("Wall"), Rules.MaxThickness(2))  -> thin AND tagged
function PenetrationRule.All(...: Types.PenetrationRule): Types.PenetrationRule
	local rules: { Types.PenetrationRule } = { ... }
	return function(result)
		local first: Instance? = nil
		for _, rule in rules do
			local instance = rule(result)
			if not instance then
				return nil -- one rule said no, so the whole thing is no
			end
			first = first or instance
		end
		return first
	end
end

return PenetrationRule
