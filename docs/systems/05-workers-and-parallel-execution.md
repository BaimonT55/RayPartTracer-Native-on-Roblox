# 05 — Actor workers and parallel execution

## 1. Why workers exist

Pixel evaluation is the expensive part of software rendering. The controller therefore distributes image regions to multiple Roblox Actor workers instead of doing all tracing on the coordinating thread. Each worker has the render worker script and a copy of the TraceCore module in its execution context.

This is parallel task distribution, not a promise of linear speedup. Roblox scheduling, CPU core count, Actor messaging, memory duplication, and the cost of each pixel all affect the result.

## 2. Worker lifecycle

`Renderer/Workers.lua` owns the lifecycle:

1. Destroy old worker Actors when the current configuration/job requires replacement.
2. Create the requested Actor count and attach the worker scripts/modules.
3. Wait for workers to report readiness, subject to timeouts.
4. Send a render job containing camera, viewport, configuration, mode, reset state, and related inputs.
5. Receive row/band results and worker status messages.
6. Send camera updates during Realtime rendering.
7. Tear down workers when returning to `Default`, exiting a special operation, or handling failure.

The exact message names and payload fields are implementation details; inspect `Workers.lua`, `RenderWorker.client.lua`, and `Results.lua` together when changing the protocol.

## 3. Work partitioning

The renderer partitions the image into bands/rows and assigns work to Actors. A worker is responsible for its assigned region and reports completed pixel data. The controller merges returned data into the shared image buffer. This avoids having workers manipulate the GUI output surface directly.

The partitioning strategy also supports different operating patterns: Classic jobs are organized around a picture pass, while Realtime sends the latest camera state and lets workers continue rendering current work.

## 4. Data ownership

A useful ownership boundary is:

- Controller: live camera, render state, output image, configuration, scene-wide preparation, job orchestration.
- Worker: local TraceCore state, assigned pixel work, sample/path evaluation, worker-local diagnostics.
- Post worker: post-processing work coordinated by the controller and returned for composition.

Some input data (textures, emitters, probe records, sky/lighting state) is prepared centrally and distributed. Because workers have local module state, changing an input often requires an explicit update message or a new job; mutating a controller-side Lua table does not magically mutate each worker's copy.

## 5. Worker count is a benchmark parameter

The default worker count is not a universal optimum. Too few workers may leave CPU capacity unused; too many can increase scheduling and messaging overhead, duplicate memory, and compete for the same cores. The public `Benchmark` and `BenchmarkDetailed` methods exist to compare counts on the target device.

Benchmark with representative settings: resolution, PBR enabled/disabled, path bounce count, sample target, denoising, and scene complexity. A benchmark with a blank scene is not a reliable predictor for a heavily textured path-traced scene.

## 6. Budgeting

`renderBudgetMs` is documented in the renderer source as a per-worker per-frame budget. Still rendering uses a separate still budget. A budget is a scheduling target, not a hard real-time guarantee: one expensive operation, asset load, engine scheduling delay, or message wait can exceed the intended slice.

## 7. Failure handling

Worker creation and readiness can fail. The controller has teardown and fail-to-default paths. If a worker throws, the renderer reports the failure and returns to Roblox's default rendering path rather than leaving a partially functioning overlay indefinitely.

When debugging worker faults, collect:

- Roblox client/device and Studio/runtime context;
- configured worker count;
- render mode and engine;
- whether textures/PBR/probes/denoising are enabled;
- `GetState()`, `GetStats()`, and `GetDiag()` output;
- the first worker error, not only later cascading errors.

## 8. Safe extension rules

When changing worker messages, update both sender and receiver, keep payload fields explicit, handle stale job identifiers where the current protocol does so, and test teardown/restart while work is in flight. Avoid adding controller-only dependencies (GUI, Config module state, EditableImage) to TraceCore; the worker core is deliberately isolated from those responsibilities.
