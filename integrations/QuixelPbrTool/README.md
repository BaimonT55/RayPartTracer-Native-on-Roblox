# QuixelPbrTool (for RayPartTracer v14.7)

## Use (Windows)
1. One time: install Python 3 (python.org). Pillow installs itself on the first run.
2. One time: API key from https://create.roblox.com/dashboard/credentials -> permission "Assets" Read + Write.
   The first run asks for the key and your user ID (or group ID) and saves them in prep/config.json.
3. One time: install `plugin/QuixelPbrSetup.lua` (Studio > Plugins > Plugins Folder, restart Studio).
4. **Drag the Quixel folder (one asset or the whole Downloaded folder) onto `QuixelDrop.bat`.**
   It picks the maps, shrinks them to 1024 px, uploads the images AND the .fbx, and writes
   `<folder>_ready/<asset>/<asset>.rbxmx`.
5. **Drag that .rbxmx into Studio.** The plugin loads the model, puts the SurfaceAppearance on every MeshPart,
   sets PbrTileStuds and CollisionFidelity, and puts the model in front of the camera. Ctrl+Z undoes it.
6. RayPartTracer: `renderPbr = true` (with `renderTextures`) or preset Ultra; Allow Mesh & Image APIs on.

Why not "everything inside the one file": a Roblox file only points to meshes and images by asset ID, so they have to be
uploaded first. That is what the program does for you.

Mac / Linux: `python3 prep/quixel_drop.py <folder>`.
Options: `--manual` (no upload, write the by-hand folder), `--no-mesh` (textures only), `--lod N` (force a LOD), `--yes`, `--plugin` (no API key, see the last section), `--max-tris N` (with `--plugin`, default 100000).

**Language (any language):** the first run asks which language to use (the default is the language of your computer, if there is a file for it) (included: en, th, es, pt, id, zh, ru, vi, fr, de, ar) and remembers it in
`prep/config.json`. Change it with `--lang CODE`. To add another language run `python prep/quixel_drop.py --new-lang fr`: it
writes `prep/lang/fr.json` (a copy of the English text). Translate the values (keep the `{placeholders}` and file names), then
use `--lang fr`. A missing key falls back to English. In the Studio plugin only the file-import section at the top of the window (the NO-key way) has an English / ไทย button; the rest of the window is English only. Arabic is right-to-left: it reads correctly in MANUAL_STEPS.txt (Notepad etc.), but a plain Windows console may show the printed messages in the wrong order.
The es / pt / id / zh / ru / vi / fr / de / ar files were written without a native-speaker check.

## When the upload is not possible (limit reached, no API key, upload failed)
The program never ends with nothing. For every asset it could not finish it writes, in `<folder>_ready/<asset>/`:
the prepared images, the chosen `.fbx` (in `mesh/`), `<asset>_ids.txt` (IDs already uploaded filled in, the rest empty),
`<asset>_manual.rbxmx` (template) and `MANUAL_STEPS.txt` (in the language you chose). Follow that file: Bulk Import the images in
Studio, copy the IDs, Import 3D the mesh, then use the plugin. `--manual` does this on purpose, without an API key.

## Things to know
* Mesh choice: with an API key the .fbx LOD is picked by file size (the most detailed one under 4 MB), "High" meshes are skipped. With `--plugin` the .obj LOD is picked by TRIANGLE COUNT (the most detailed one with at most `--max-tris`, default 100000 = the plugin's own total limit).
  This is a guess for Roblox's triangle limit; use `--lod N` if the result is too coarse or refused.
* Scale: Quixel units may not match studs. Use the "Model scale" box in the plugin and drag the file in again.
* Roblox limits uploads by the Assets API: 10 / month without ID verification, 100 with it (docs). One asset = 3-4 images + 1 mesh.
  Identical files are remembered (prep/upload_cache.json) and never sent twice; a run that failed halfway can be repeated.
* **If the upload limit is reached:** the program stops at the first limit error (it does not keep trying), prints what to do, and writes no half-finished .rbxmx. The prepared images stay in `*_ready`, finished uploads are remembered, so running it again later continues where it stopped. Other ways: verify your ID on Roblox (100/month), or upload by hand (Studio > Asset Manager > Bulk Import) and type the IDs into the plugin. Not tested against the real API's limit message: any HTTP 429 or an error text with "quota" / "limit" is treated as the limit.
* To save uploads: a metalness map that is all black (not metal) is skipped automatically. `--no-mesh` skips the .fbx.
* Uploads go through moderation. If Studio says it cannot load the model, wait a bit and drag the file in again.
* Tile size is read from a Megascans .json ("scan area") if there is one, else 8 studs. That .json format is a guess.
* Texture-only file (no .fbx / `--no-mesh`): select the `<asset>_PBR` folder together with your MeshParts and press APPLY TEMPLATE.

## Checked / not checked
* quixel_drop.py + quixel_prep.py ran against a local MOCK of the Assets API (multipart, polling, retry on 429, refused
  file, cache, LOD choice) and on made-up Quixel folders. NOT run against the real Roblox API or a real Quixel export.
* The plugin was NOT run in Studio (no Luau here); only the block structure was checked. Try one asset first.
* Normal bumps look inverted -> toggle `renderPbrFlipGreen`.


## No API key: pick the files in Studio (v14.5, experimental)

1. Download the asset in Quixel Bridge. **Set the mesh format to OBJ** (the plugin reads `.obj`, not `.fbx`).
2. Drag the Quixel folder onto **`QuixelDrop_NoKey.bat`** (on Mac: `python3 prep/quixel_drop.py --plugin <folder>`).
   It writes `<asset>_ready/<asset>/<asset>_plugin/` with the `.obj`, the maps as `.rgba` and a `.txt`.
3. In Studio open the plugin "Quixel PBR", press **PICK FILES AND BUILD** and select ALL files in that `_plugin` folder.
   The plugin reads the mesh into an EditableMesh, the maps into EditableImages, uploads them with
   `AssetService:CreateAssetAsync` and builds the model with a SurfaceAppearance in front of the camera.
4. Needs the beta feature "CreateAssetAsync Luau API" (Studio > File > Beta Features) and a mesh with fewer triangles than the
   limit in the plugin (default 100000 in total). A mesh with more than 15000 triangles is cut by the plugin into several MeshParts (one EditableMesh holds at most 20000 triangles), all inside one Model, each with the same SurfaceAppearance, each uploaded as its own mesh (`<asset>_part1`, `_part2` ...). `--plugin` already picks the most detailed .obj that fits and prints its triangle count; if even the smallest is above the limit it says so (raise "Max triangles" in the plugin, or download a lower LOD). If the upload is refused the model is built from
   the local copy and the plugin says so (it is then NOT saved with the place).
5. The plugin has a language button (English / ไทย). To add a language, add a table to `STR` and the code to `LANGS`
   in `plugin/QuixelPbrSetup.lua`.

Not run in Studio when it was written. The API names come from the Roblox documentation and may have changed; the toggles
"Flip faces" and "Flip texture V" exist because the face winding and the V direction of a mesh could not be tested.
