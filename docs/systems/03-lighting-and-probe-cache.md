# 03 — Lighting, emitters, and probe cache

## 1. Lighting is a collection of paths

The renderer does not have one monolithic lighting function. Lighting is assembled from several inputs and approximations:

- sky and ambient terms;
- directional sun contribution and visibility;
- Neon-part emission sampling;
- Roblox PointLight, SpotLight, and SurfaceLight support paths;
- indirect contributions from path continuation;
- optional probe-assisted irradiance;
- optional fog/volume contribution.

Which paths are active depends on render mode and configuration. Read the configuration and the `TraceCore` call sites together; a setting existing does not imply it is used by every mode.

## 2. Sun and visibility

The sun direction and colour are prepared from Roblox lighting state. A visibility query determines whether scene geometry blocks the direct contribution. When smooth shadows are disabled, the direct visibility path can use a single shadow test. When enabled, multiple directions over a finite sun disc are sampled and averaged, creating a softer penumbra at higher cost.

The approximation is controlled by the smooth-shadow sample count and sun radius. More samples reduce sampling variation but increase ray work. A larger angular radius broadens the apparent penumbra; it is not a change to the scene's geometry.

## 3. Neon emitters and next-event estimation

`Renderer/Lights.lua` scans Workspace for Neon parts and light objects, builds a ranked emitter list, and updates it while rendering is active. The list is sent to TraceCore through `SetEmitters`.

The source represents Neon emitters as simplified boxes containing an instance, transform, size, linear colour, and score. This lets the tracing core sample a light source without treating the entire Roblox part as a fully emissive mesh-light distribution.

At a diffuse hit, TraceCore can choose an emitter and estimate its incident contribution, subject to geometric orientation and visibility. This is valuable for small bright sources: a random bounce ray may rarely hit a tiny emitter, while explicit sampling gives it a dedicated chance to contribute.

This is an approximation. It does not turn every Roblox Part into a physically exact area-light representation, and it depends on the emitter collection being refreshed as the scene changes.

## 4. Roblox light objects

The light subsystem identifies supported Roblox light instances and routes the relevant data to the workers. Point, spot, and surface lights have different spatial/directional behaviour, so do not treat them as interchangeable. Their contribution is constrained by the properties and sampling logic implemented in the current source.

For a bug report, include the light class, range/angle/brightness/colour settings, distance to the receiver, occluder arrangement, and renderer mode. This is more useful than reporting only that a scene looks too dark.

## 5. Probe cache: what it stores

The optional probe system stores six directional RGB lobes per grid cell, described in the source as an ambient-cube representation. Each record includes slot identity, cell coordinates, validity, and the six directional colour values. The grid is camera-relative and slot addressing wraps by cell index, allowing storage to be reused as the camera moves.

The renderer configures probe spacing and grid dimensions, schedules probe updates, and routes completed records back from a probe Actor. TraceCore applies the records and estimates irradiance at a shading point by consulting nearby probe values.

## 6. Probe update and lookup lifecycle

The relevant operations are split across modules:

- `Renderer/Lights.lua`: decides whether probes are wanted, calculates probe parameters, and routes probe-band messages.
- `TraceCore.ProbeConfigure`: configures the grid dimensions and spacing.
- `TraceCore.ProbeUpdate`: traces the rays used to update a probe record.
- `TraceCore.ProbeRecord`: serializes a probe record.
- `TraceCore.ProbeApply`: merges returned probe data.
- `TraceCore` probe lookup: estimates irradiance at a point from nearby cached directional values.

The grid uses a time/ray budget rather than requiring every probe to be rebuilt at once. Hysteresis blends updates to reduce abrupt changes. This is a cache of approximate indirect lighting, not a complete global-illumination solution.

## 7. Why probes are optional

Probe updates cost raycasts and worker time. Their benefit depends on scene scale, camera movement, probe spacing, and how much indirect illumination the scene needs. A sparse grid may miss local detail; a dense grid costs more to refresh and store. Probe interpolation smooths spatial changes but can blur small lighting features.

## 8. Tuning workflow

1. Establish a baseline with probes disabled.
2. Enable probes in a static, simple scene.
3. Compare indirect-lit regions, not only directly lit surfaces.
4. Change spacing before raising the update budget; spacing controls spatial resolution.
5. Raise ray count/budget only if the cache is visibly unstable or under-sampled.
6. Move the camera and watch for cache update lag or lighting transitions.
7. Measure frame time and diagnostic ray counts on the target device.

