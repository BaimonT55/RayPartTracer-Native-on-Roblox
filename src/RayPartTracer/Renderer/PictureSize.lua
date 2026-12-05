--!strict
-- RayPartTracer / Renderer / PictureSize
-- The size of the picture: `requestedSize` (renderSize or stillSize) is capped at the EditableImage limit.

local RT: any = require(script.Parent.State)
local Constants = require(script.Parent.Constants)
local Types = require(script.Parent.Parent.Types)
local MAX_IMAGE_SIZE = Constants.MAX_IMAGE_SIZE

local warnedCap = false

-- v9: `requestedSize` is renderSize for the live picture and stillSize for a still render.
function RT.effectiveSize(_cfg: Types.Config, requestedSize: number): number
	local requested = math.floor(requestedSize)
	if requested > MAX_IMAGE_SIZE then
		if not warnedCap then
			warnedCap = true
			warn(
				("RayPartTracer: a picture size of %s is above the EditableImage limit, so %d pixels are used on the longer side"):format(
					tostring(requested),
					MAX_IMAGE_SIZE
				)
			)
		end
	else
		warnedCap = false
	end
	return math.min(requested, MAX_IMAGE_SIZE)
end

return RT
