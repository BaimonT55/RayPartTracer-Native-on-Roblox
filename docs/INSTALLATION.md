# Installation

## Requirements

- Roblox Studio and a Roblox experience.
- Rojo (recommended) or manual ModuleScript installation.
- Client-side EditableImage capability enabled for the experience.

## Rojo installation

From the repository root:

```bash
rojo build -o RayPartTracer.rbxlx
```

The default project maps `src/RayPartTracer` to `ReplicatedStorage.RayPartTracer`. Open the generated place/model in Studio or use `rojo serve` while developing.

## Manual installation

1. Create a `ModuleScript` named `RayPartTracer` under `ReplicatedStorage`.
2. Copy the contents of `src/RayPartTracer/init.lua` into that ModuleScript.
3. Recreate the remaining `src/RayPartTracer` files and folders as children, preserving their names and hierarchy.
4. Keep `RenderWorker.client.lua` and `PostWorker.client.lua` as LocalScripts, with the disabled state described by their adjacent `.meta.json` metadata.
5. Keep `TraceCore.lua` and the renderer modules as ModuleScripts.

Rojo is strongly recommended because the renderer contains multiple nested modules and worker scripts.

## Enable EditableImage

In Studio, open the experience's **Game Settings → Security** and enable **Allow Mesh & Image APIs** if that capability is available for the experience. The render output depends on EditableImage functionality. Roblox platform availability and limits may change; check current Creator documentation before shipping.

## Run the example

1. Install the library.
2. Add `examples/ReflectiveRoom.client.lua` as a LocalScript under `StarterPlayerScripts`.
3. Start a local client test.
4. Position the camera so the reflective sphere, glossy panel, and Neon emitter are visible.
5. Adjust the example's `SetConfig` values in code; there is no in-game settings panel.

## Client-only setup

The software renderer is a client feature. Do not require it from a server Script expecting a rendered image to appear for all players. Each client runs its own renderer and has its own performance budget.
