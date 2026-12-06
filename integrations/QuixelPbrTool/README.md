# QuixelPbrTool (for RayPartTracer v14.7)

QuixelPbrTool is an optional asset-preparation utility. It converts Quixel/Megascans files that **you have downloaded and are licensed to use** into Roblox-ready texture maps and mesh references. It is not part of the RayPartTracer runtime.

> **Asset licensing:** The MIT license in the repository covers the RayPartTracer source code and this tool's original code only. It does not relicense, include, or grant redistribution rights to Quixel/Megascans models, textures, scans, or other third-party content. You are responsible for checking the license attached to each asset and your account/plan at the time you acquired it. Do not commit downloaded Quixel assets, upload them for other people, or redistribute prepared source files unless the applicable Quixel/Fab license expressly allows that use. The tool's ability to upload an asset to Roblox is a technical feature, not permission to upload or share it under the asset license.

Check the current [Quixel licensing information](https://quixel.com/license) and [Fab license documentation](https://www.fab.com/eula) for the terms that apply to your acquisition. Older Megascans downloads may remain under the legacy terms that applied when acquired; do not assume that a newer free offer retroactively changes an older asset's license.

## Use (Windows)

1. One time: install Python 3 (python.org). Pillow installs itself on the first run.
2. One time: create a Roblox Open Cloud API key at https://create.roblox.com/dashboard/credentials with **Assets** Read + Write permission. The first run asks for the key and your user ID (or group ID) and saves them in `prep/config.json`.
3. One time: install `plugin/QuixelPbrSetup.lua` (Studio > Plugins > Plugins Folder, restart Studio).
4. **Drag your licensed Quixel asset folder (one asset or the whole Downloaded folder) onto `QuixelDrop.bat`.** The tool selects the maps, resizes them to 1024 px, uploads images and the FBX, and writes `<folder>_ready/<asset>/<asset>.rbxmx`.
5. **Drag that `.rbxmx` into Studio.** The plugin loads the model, applies the SurfaceAppearance maps to MeshParts, sets PbrTileStuds and CollisionFidelity, and places the model in front of the camera. Ctrl+Z undoes it.
6. In RayPartTracer, set `renderPbr = true` (with `renderTextures = true`). The renderer requires the Mesh / Image APIs to be enabled for the experience where Roblox requires them.

Why not put everything in one file? A Roblox model file references uploaded meshes and images by asset ID, so the assets must be uploaded first. The tool prepares that workflow; it does not change the license attached to the source files or uploaded assets.

Mac / Linux: `python3 prep/quixel_drop.py <folder>`.

Options: `--manual` (no upload, write the by-hand folder), `--no-mesh` (textures only), `--lod N` (force a LOD), `--yes`, `--plugin` (no API key, see below), `--max-tris N` (with `--plugin`, default 100000).

## When the upload is not possible

The program writes prepared files and manual-import instructions for assets it could not upload. Use the resulting files only in ways allowed by the license for each source asset. A Roblox upload limit, API key, or successful upload does not determine the asset's legal redistribution rights.

## Things to know

- Mesh selection and triangle-count heuristics are best-effort; inspect the result in Studio.
- Quixel units may not match Roblox studs. Use the plugin's Model scale box.
- Roblox upload quotas and API behaviour can change; check the current Assets API documentation rather than relying on a hard-coded monthly quota.
- Uploads go through Roblox moderation.
- Tile size is read from a Megascans JSON file when available; otherwise the tool uses an 8-stud fallback.

## No API key: pick the files in Studio (experimental)

1. Download an asset under a license that permits your intended use. Set the mesh format to OBJ.
2. Drag the folder onto `QuixelDrop_NoKey.bat` (Mac: `python3 prep/quixel_drop.py --plugin <folder>`).
3. In Studio open the Quixel PBR plugin, choose **PICK FILES AND BUILD**, and select all files in the generated `_plugin` folder.
4. The plugin reads the local OBJ and RGBA maps, creates EditableMesh / EditableImage objects, uploads them with `AssetService:CreateAssetAsync`, and builds the model. This requires Roblox's applicable Mesh / Image API eligibility and permissions, plus the Studio beta/API availability described by Roblox.
5. Test with one asset first. The plugin was not run in Studio when this guide was written.
