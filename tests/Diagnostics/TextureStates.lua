--!strict
local TextureStates = {}

function TextureStates.Snapshot(api: any): any
	local state = api.GetState()
	return { state = state.textureState, stats = state.textureStats, failLog = state.failLog, capturedAt = os.clock() }
end

function TextureStates.Instructions(): { any }
	return {
		{ id = "T1", status = "NOT RUN", action = "Use an owner-controlled asymmetric 256x256 F/arrow/gradient image on Box decals, Ball Part, and a textured MeshPart; await ready." },
		{ id = "T2", status = "NOT RUN", action = "Use an inaccessible asset and repeat with Mesh & Image APIs disabled; inspect failed count and failLog." },
		{ id = "T3", status = "NOT RUN", action = "Observe loading pop-in, size 8 then 128, and immediate RenderStill wait; test RefreshTextures transitions." },
	}
end

return TextureStates
