# 02 — TraceCore and ray evaluation

## 1. Role of TraceCore

`TraceCore.lua` is the worker-side evaluation core. Its header explicitly separates it from GUI, global Config, and EditableImage responsibilities so it can be required inside an Actor. The renderer prepares inputs; TraceCore evaluates rays and returns colour/sample information.

The module includes scene casting, sky evaluation, random sampling, emitter sampling, probe lookup, fog helpers, texture sampling, material response, and the public worker-facing trace functions. It is the most important file to study when investigating why a pixel has a particular colour.

## 2. A pixel's conceptual journey

A rendered pixel begins with a camera sample. The renderer supplies camera state and image coordinates to the worker. The worker constructs a ray from the camera basis and field of view, then TraceCore evaluates the scene along that direction.

At a high level the evaluation path is:

1. Establish the ray origin and direction.
2. Cast into Workspace using the renderer's current ignore/filter state.
3. If there is no surface hit, evaluate the sky contribution along the ray.
4. If there is a hit, determine the surface's base colour and material inputs.
5. Evaluate direct/emissive contributions and any enabled lighting paths.
6. For PathTracing, update path throughput and sample a continuation direction while the bounce budget permits.
7. Apply participating-media/fog contribution where configured.
8. Return the sample result to the worker's row/band output path.

This is a guide to the responsibilities visible in the code, not a claim that every feature runs for every material or every render mode.

## 3. Scene casting and ray categories

TraceCore centralizes scene casts in its internal casting helpers. The code distinguishes ray purposes such as ordinary scene evaluation and blocked/visibility tests. Keeping those paths in one module makes it possible to apply shared ignore lists and diagnostic accounting consistently.

A Roblox Workspace raycast is a discrete intersection query against the engine's queryable scene. It is not a triangle-level hardware acceleration structure exposed by this project. The renderer therefore inherits Roblox raycast behaviour and limitations, including `CanQuery`, filtering, Terrain handling, and the geometry representation Roblox exposes to raycasts.

## 4. Random sampling

Path tracing needs repeatable random dimensions for each pixel/sample/path decision. TraceCore builds a blue-noise lookup and uses per-path random state helpers. The comments in the source describe indexing the random data by pixel offsets and dimensions so separate random decisions do not all reuse the same value.

When studying sampling, distinguish:

- **sample index:** which accumulation sample is being evaluated;
- **pixel identity:** which output pixel receives the sample;
- **dimension/decision:** which random choice is being made within the path;
- **path state:** the evolving throughput, ray origin/direction, and bounce count.

Changing the random sequence can alter noise patterns and convergence even when the expected lighting model is unchanged.

## 5. Path throughput and bounce budget

A path carries a throughput multiplier representing how much of the path's contribution remains after successive surface interactions. At a diffuse interaction, the implementation uses cosine-weighted hemisphere sampling for a continuation direction. Material response updates the throughput before the next interaction. A finite bounce setting bounds the number of surface continuations.

Russian roulette is used after path continuation has progressed: low-contribution paths may terminate probabilistically, while surviving paths are compensated by their survival probability. This reduces wasted work on paths expected to contribute little. It does not mean every path has a fixed number of executed bounces.

## 6. Emissive and direct contributions

TraceCore exposes emitter setup through `SetEmitters`; the renderer's light subsystem prepares a list of Neon emitters and sends it to workers. The source comments describe selecting an emitter with weighting and evaluating its contribution at a diffuse hit. This is a next-event-estimation-style path that helps small bright Neon sources contribute without relying only on a random continuation ray hitting them.

Direct sun visibility and Roblox light-object contributions are additional lighting paths. See [Lighting and probe cache](03-lighting-and-probe-cache.md) for their separation and constraints.

## 7. Fog and participating media

TraceCore contains optical-depth, phase, and fog-application helpers, plus a march function. These are separate from ordinary opaque surface shading: the renderer estimates a contribution along a ray segment through the medium rather than treating fog only as a surface material.

The quality/cost trade-off is controlled by the fog settings and march budget. A longer ray or more march steps can increase work. Inspect the exact `Fog*` functions and current config defaults before assuming a particular integration scheme or step count.

## 8. Diagnostics

TraceCore has diagnostic enable/take helpers and counters for ray categories, misses, pass-through events, material hits, clamping, non-finite values, workers, and heap observations (aggregated by the renderer). `GetDiag()` exposes a snapshot through the public API. Diagnostics are useful for locating cost centres, but enabling them may add measurement overhead.

## 9. How to debug a wrong pixel

Use a controlled scene with one camera, one surface, one light source, and no optional effects. Then add complexity in this order: material, texture, direct shadow, one bounce, additional bounces, emitters, probes, fog, denoising. Compare the output and diagnostic counters after each change. This isolates whether a discrepancy originates in intersection, surface inputs, light estimation, path sampling, or post-processing.
