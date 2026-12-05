# 09 — Foreground character layer and compositing

## 1. Why a separate character layer exists

The renderer's traced background is generated from raycasts and software shading. Player characters are handled by an optional foreground layer because the project does not trace every character body as part of the same scene path. The real character model remains the visible source; the layer contributes screen-space composition, shadows, and foreground/occlusion handling.

This system is optional and disabled by default. Its settings are grouped under `RenderSettings.ForegroundLayer` and exposed through `SetForegroundLayer()`.

## 2. Character selection

`ForegroundLayer.lua` selects player characters based on camera distance and configured limits such as maximum distance and maximum character count. It tracks character entries and rebuilds ordering when the active set changes. The renderer can use `ActiveCharacters()` and `Version()` to update its ray ignore-list cache when the set changes.

The code is specifically designed around Player characters. Its source comments identify a limitation: other non-player objects such as NPCs and vehicles are not automatically handled by this character layer.

## 3. Screen-space projection

The layer projects character model bounds into viewport space. It calculates screen rectangles, clamps them to the output image, and updates only the relevant image regions where possible. This is a screen-space operation: it maps 3D model bounds into 2D image coordinates rather than adding the character's full geometry to the background ray tracer.

The code also creates capsule approximations from chains of character parts. These capsules are used for shadow calculations; the visible character remains the real model.

## 4. Shadow approximation

The layer builds simplified shadow representations and evaluates them against the background using ray tests and sun direction. Shadow quality selects how many/which capsule approximations are used. Higher quality can improve the silhouette approximation but increases work.

This is not the same as fully ray tracing every limb and accessory as part of the main path-traced scene. It is a targeted compromise to integrate moving player characters with the rendered background.

## 5. Foreground occlusion

The layer tests whether scene geometry is closer to the camera along a projected direction than the character. This helps determine whether a character should appear in front of or behind the traced background at a given screen location. The background ray path also steps through parts that the traced picture does not show, such as highly transparent geometry, according to the helper's visibility logic.

## 6. Lighting limitations

The source comments note that ViewportFrame lighting is limited to Ambient plus one directional light, so character lighting is simpler than the renderer's full surface lighting. CharacterLighting and ShadowMath provide supporting calculations, but this layer should not be described as having the same full PBR/path-tracing response as the background.

## 7. Settings to study

Inspect the `ForegroundLayerSettings` type and Config defaults for:

- `Enabled` — whether the layer is active;
- `ShadowQuality` — capsule/shadow detail level;
- `MaxDistance` and `MaxCharacters` — selection budget;
- `CastShadow`, `Bounce`, and `ShadowStrength` — shadow contribution controls.

Use the exact types/ranges in `Types.lua` and `Config.lua` for the current revision.

## 8. Debugging

Start with one player character, simple lighting, and the layer enabled. Then test multiple characters, camera movement, partial occlusion, accessories, and characters at the distance limit. If shadows are wrong but the character silhouette is correct, inspect capsule fitting and shadow logic. If the silhouette is wrong, inspect projected bounds, screen rectangle conversion, and occlusion tests.
