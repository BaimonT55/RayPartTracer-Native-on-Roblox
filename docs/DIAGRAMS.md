# RayPartTracer — Architecture, Sequence, and Data-Flow Diagrams

This chapter documents the connections that are present in the checked-in Luau source. It is intended to be read alongside [Architecture](ARCHITECTURE.md), [Rendering Pipeline](RENDERING_PIPELINE.md), and the numbered system deep dives.

## Evidence and interpretation rules

- Solid arrows represent a direct call, `require`, Actor message, BindableEvent delivery, or data hand-off visible in source.
- Dashed arrows represent optional, conditional, diagnostic, or mode-specific paths.
- The image renderer and gameplay ray-query API are separate execution paths. They share the public module/configuration boundary and types, but `Tracer.Trace()` is not the renderer's per-pixel tracing loop.
- `Renderer/State.lua` is the shared `RT` table extended by the renderer parts loaded from `Renderer/init.lua`. It is not a separate runtime service.
- The render workers and post workers report through the `BindableEvent` named `Result`, parented beside the Actors. The controller connects that event to `RT.safeOnResult` in `Renderer/Workers.lua`.
- The probe Actors are `RenderWorker.client.lua` instances with `Role = "Probe"`; they are not a separate worker implementation.

## 1. System architecture — public boundary and subsystem split

```mermaid
flowchart TB
    Caller[Consumer LocalScript / ModuleScript]
    API[RayPartTracer/init.lua\nPublic API + exported types]
    Config[Config.lua\nDefaults / validation / copies]
    Types[Types.lua\nShared Luau contracts]

    subgraph RENDER[Client image-rendering subsystem]
      RInit[Renderer/init.lua\nPublic renderer facade + Heartbeat hook]
      RTState[Renderer/State.lua\nShared RT state]
      Frame[FrameLoop.lua\nMode dispatch / scheduling]
      Prep[Scene preparation\nHelpers / Textures / SkyParticles / Lights]
      View[View.lua + PictureSize.lua\nScreenGui / ImageLabel / EditableImage]
      Workers[Workers.lua\nActor lifecycle / Job / Cam]
      RW[RenderWorker.client.lua\nParallel pixel work]
      Core[TraceCore.lua\nScene ray evaluation]
      PBR[Pbr.lua\nMaterial response / lighting helpers]
      Results[Results.lua\nResult routing / image writes]
      Post[PostWorker.client.lua\nRealtime denoise / fog / resolve]
      Denoise[Denoise.lua\nMain-thread pixel filter path]
      Still[Still.lua\nStill lifecycle / final post]
      FG[Layers/ForegroundLayer.lua\nOptional character compositing]
      Probe[Probe Actors\nRenderWorker role=Probe]
    end

    subgraph QUERY[Gameplay ray-query subsystem]
      Tracer[Tracer.lua\nIterative raycast loop]
      Filter[FilterState.lua\nPrivate RaycastParams copy]
      Rules[PenetrationRule.lua\nRule factories / combinators]
      Queries[Queries.lua\nCanSeePoint / CanSeePart]
      Visual[Visualizer.lua\nPooled debug Parts]
    end

    Caller --> API
    API --> Config
    API --> Types
    API --> RInit
    API --> Tracer
    API --> Queries
    API --> Rules
    API --> Visual
    Config --> Frame
    Config --> Tracer
    Types -. contracts .-> RInit
    Types -. contracts .-> Tracer

    RInit --> RTState
    RInit --> Frame
    RInit --> View
    RInit --> Still
    Frame --> Prep
    Frame --> FG
    Frame --> Workers
    Prep --> Workers
    Workers --> RW
    Workers --> Probe
    Workers -. optional realtime path .-> Post
    RW --> Core
    Probe --> Core
    Core --> PBR
    RW --> Results
    Probe --> Results
    Post --> Results
    Results --> Denoise
    Results --> View
    Still --> Workers
    Still --> View
    FG --> View

    Queries --> Tracer
    Tracer --> Filter
    Tracer -. invokes configured/per-call rule .-> Rules
    API --> Visual
    Visual -. draws query segments .-> Caller
```

**Source anchors:** `src/RayPartTracer/init.lua`; `Config.lua`; `Types.lua`; `Renderer/init.lua`; `Renderer/State.lua`; `Renderer/FrameLoop.lua`; `Renderer/Workers.lua`; `Renderer/Results.lua`; `RenderWorker.client.lua`; `PostWorker.client.lua`; `TraceCore.lua`; `Pbr.lua`; `Denoise.lua`; `Renderer/Still.lua`; `Layers/ForegroundLayer.lua`; `Tracer.lua`; `FilterState.lua`; `Queries.lua`; `PenetrationRule.lua`; `Visualizer.lua`.

### 1.1 Module loading inside the renderer

`Renderer/init.lua` requires `State` first, then loads `Helpers`, `Textures`, `SkyParticles`, `Lights`, `Workers`, `Results`, `View`, `Vr`, `PictureSize`, `Still`, `Benchmark`, and `FrameLoop`. Each part attaches functions to the shared `RT` table. The require order is significant for `State`; cross-part function calls are resolved through `RT` when invoked. `Constants.lua` holds fixed renderer constants and is required directly by the renderer parts that use them (`Textures`, `SkyParticles`, `Lights`, `Workers`, `Results`, `View`, `PictureSize`, `Still`, `Benchmark`, and `FrameLoop`).

```mermaid
flowchart TD
    RI[Renderer/init.lua]
    S[State.lua\ncreates shared RT]
    H[Helpers.lua]
    T[Textures.lua]
    SP[SkyParticles.lua]
    L[Lights.lua]
    W[Workers.lua]
    R[Results.lua]
    V[View.lua]
    VR[Vr.lua]
    PS[PictureSize.lua]
    ST[Still.lua]
    B[Benchmark.lua]
    FL[FrameLoop.lua]
    RI --> S
    S --> H --> T --> SP --> L --> W --> R --> V --> VR --> PS --> ST --> B --> FL
    H -. extends .-> S
    T -. extends .-> S
    SP -. extends .-> S
    L -. extends .-> S
    W -. extends .-> S
    R -. extends .-> S
    V -. extends .-> S
    ST -. extends .-> S
    FL -. extends .-> S
```

## 2. Renderer sequence — worker startup and a render job

The diagram shows the common controller-to-render-worker lifecycle. The exact scheduling branch is selected by `FrameLoop.lua` (`classicStep` or `realtimeStep`). `Job` is the full job description; the workers send readiness and result records through the shared `Result` BindableEvent.

```mermaid
sequenceDiagram
    autonumber
    participant API as Public API / caller
    participant RI as Renderer/init.lua
    participant FL as FrameLoop.lua
    participant W as Workers.lua
    participant A as Render Actor(s)
    participant RW as RenderWorker.client.lua
    participant TC as TraceCore.lua + Pbr.lua
    participant BE as BindableEvent: Result
    participant RES as Results.lua
    participant IMG as EditableImage / View.lua

    API->>RI: SetRenderMode / SetConfig
    RI->>FL: Heartbeat -> RT.step(dt)
    FL->>FL: Read config, camera, viewport, mode
    FL->>IMG: ensureView(width, height, scale)
    FL->>W: ensureWorkers(renderWorkers, postCount, probeCount)
    W->>A: Clone Actor + RenderWorker + TraceCore + Pbr
    RW->>BE: Fire({ready=true, worker, role})
    BE->>RES: RT.safeOnResult(message)
    RES-->>W: update ready counts
    FL->>W: startJob(camera, config, mode, reset, options)
    W->>A: SendMessage("Job", job payload)
    A->>RW: BindToMessageParallel("Job")
    RW->>TC: evaluate pixel rays / samples
    TC->>TC: scene raycasts, material and lighting evaluation
    RW->>BE: Fire({worker, job, bands, passes, done, ...})
    BE->>RES: RT.safeOnResult(message)
    RES->>RES: reject stale job IDs; route G records or pixel bands
    RES->>IMG: WritePixelsBuffer(...) or denoiseBand(...)
    IMG-->>API: displayed render image
```

**Important:** worker creation and the event wiring are implemented in `Renderer/Workers.lua`; message handlers and parallel Heartbeat work are in `RenderWorker.client.lua`; result validation/routing and `EditableImage` writes are in `Renderer/Results.lua`. The public `Renderer/init.lua` owns the Heartbeat connection and renderer facade.

## 3. Realtime path — camera updates and optional post-worker pipeline

`Realtime` sends a fresh `Cam` message each Heartbeat after the job is established. When the optional pipeline is active, this source condition is used in `FrameLoop.lua`: PathTracing + a Realtime-family engine + `renderDenoise` + a denoise mode other than `Accumulate`. The post Actors receive `Setup` once per job and `Cam` updates; G-format records are forwarded as `Bands`.

```mermaid
sequenceDiagram
    autonumber
    participant FL as FrameLoop.lua
    participant W as Workers.lua
    participant RW as RenderWorker Actor(s)
    participant TC as TraceCore.lua
    participant RES as Results.lua
    participant PW as PostWorker Actor(s)
    participant IMG as EditableImage

    FL->>FL: realtimeStep(); detect camera movement
    alt new job or picture-wide settings changed
        FL->>W: startJob(..., reset=true)
        W->>RW: SendMessage("Job", job)
        opt post pipeline active
            W->>PW: SendMessage("Setup", setup)
        end
    else existing job
        FL->>W: sendCam(camera, moving, block, config)
        W->>RW: SendMessage("Cam", message)
        opt post pipeline active
            W->>PW: SendMessage("Cam", postMessage)
        end
    end
    RW->>TC: render current rows / blocks
    TC-->>RW: colour + geometry auxiliaries
    alt ordinary pixel result
        RW->>RES: Result({bands, fmt omitted, ...})
        RES->>IMG: WritePixelsBuffer / Denoise.lua path
    else G-format result for post pipeline
        RW->>RES: Result({fmt="G", bands, ...})
        RES->>PW: SendMessage("Bands", {bands})
        PW->>PW: temporal reprojection; variance-guided filter; fog; resolve; sharpen
        PW->>RES: Result({post=true, row, rows, data})
        RES->>IMG: WritePixelsBuffer(...)
    end
```

**Data contract notes:** G records carry demodulated light plus auxiliary normal/depth data (32 bytes per pixel as described in `RenderWorker.client.lua` and consumed by `PostWorker.client.lua`). The post worker returns finished RGBA rows. The ordinary non-G route may use `RenderSettings.Denoise` in `Results.lua`/`Denoise.lua`; that is distinct from the Realtime PathTracing post-Actor pipeline.

## 4. Still-render sequence — freeze, render, dump, post, restore

The still lifecycle is explicitly represented by `start -> render -> dump -> post -> done`. It starts from the current camera snapshot, uses a PathTracing Classic job with still-specific settings, asks each render Actor for HDR averages, then runs the finishing work on the controller-side coroutine. `ExitStill()` restores the previous camera type.

```mermaid
sequenceDiagram
    autonumber
    participant Caller
    participant API as Renderer/init.lua
    participant FL as FrameLoop.lua
    participant ST as Still.lua
    participant W as Workers.lua
    participant RW as RenderWorker Actors
    participant RES as Results.lua
    participant IMG as EditableImage / View

    Caller->>API: RenderStill()
    API->>API: capture camera type, CFrame, FOV, viewport
    API->>API: set CameraType = Scriptable; reset progress
    FL->>ST: RT.stillStep(config)
    ST->>ST: ensure view, textures, sky, particles, workers
    ST->>W: startJob(frozen camera, PathTracing, Classic, still settings)
    W->>RW: SendMessage("Job", job)
    RW->>RW: render and accumulate samples
    RW->>RES: Result({done=true, ...})
    RES-->>ST: worker completion state updated
    ST->>RW: SendMessage("Dump", {job})
    RW->>RES: Result({hdr=bands})
    RES-->>ST: copy HDR bands; increment dumpCount
    ST->>RW: SendMessage("Stop")
    ST->>ST: runPost(HDR): denoise, bloom, tone/colour finishing as configured
    ST->>IMG: write final image rows
    ST-->>Caller: phase = done
    Caller->>API: ExitStill()
    API->>API: restore prior camera type; clear still state
```

## 5. Gameplay ray-query sequence — independent of image rendering

`Trace`, `CanSeePoint`, and `CanSeePart` call the gameplay ray-query implementation. This path uses Workspace raycasts via a private `FilterState` copy and does not send Actor messages or write to the renderer's `EditableImage`.

```mermaid
sequenceDiagram
    autonumber
    participant Caller
    participant API as RayPartTracer/init.lua
    participant Q as Queries.lua (optional)
    participant T as Tracer.lua
    participant C as Config.lua
    participant F as FilterState.lua
    participant R as PenetrationRule.lua / supplied rule
    participant WS as Workspace:Raycast
    participant V as Visualizer.lua (optional)

    Caller->>API: Trace(origin, direction, options)
    opt CanSeePoint / CanSeePart
        API->>Q: visibility query
        Q->>T: Trace(..., maxPenetrations=0)
    end
    T->>C: Read() config snapshot
    T->>F: new(caller RaycastParams)
    loop until miss, solid hit, range exhausted, or maxIterations
        T->>WS: Raycast(currentOrigin, unit * remaining)
        WS-->>T: RaycastResult or nil
        opt hit and penetration rule available and below limit
            T->>R: evaluate hit result
            R-->>T: candidate Instance or nil
            T->>F: Skip(candidate) if valid ancestor/hit
        end
        T->>T: append segment; update remaining distance / origin
    end
    T-->>Caller: TraceResult(segments, finalHit, totalDistance, penetrated)
    opt TraceAndDraw or Draw called
        API->>V: Draw(result, visualOptions)
        V-->>Caller: pooled debug Parts
    end
```

**Visibility safety:** `Queries.lua` explicitly sets `maxPenetrations = 0` for its internal traces, so a global penetration rule cannot make a line-of-sight check see through blockers. `CanSeePart` also requires `targetPart.CanQuery = true`; optional corner sampling tests the centre plus eight inset points.

## 6. Data-flow diagrams

### 6.1 Context-level DFD

```mermaid
flowchart LR
    User[Calling game scripts]
    Scene[(Roblox world / camera / Lighting)]
    Config[(Config state)]
    Renderer[RayPartTracer image renderer]
    Query[Ray-query subsystem]
    Output[(EditableImage / render GUI)]
    QueryOut[TraceResult / visibility result]
    Debug[Visualizer Parts]

    User -->|SetConfig / render API| Config
    Scene -->|camera, geometry, sun, sky, textures, emitters| Renderer
    Config -->|validated render settings| Renderer
    Renderer -->|pixels / final image| Output
    User -->|Trace / CanSee calls| Query
    Config -->|query defaults and rule| Query
    Scene -->|Workspace raycast targets| Query
    Query -->|segments, hit, distance, visibility| QueryOut
    User -->|TraceAndDraw / Draw| Debug
    QueryOut -. optional result input .-> Debug
```

### 6.2 Renderer DFD — preparation, parallel tracing, composition

```mermaid
flowchart TD
    Cfg[Config.lua\nvalidated config]
    World[(Workspace / Lighting / CurrentCamera)]
    Prep[Renderer preparation\nHelpers, Textures, SkyParticles, Lights]
    Job[Job payload\ncamera, dimensions, mode, look, sun, ignore, assets]
    Workers[Render Actors]
    Core[TraceCore + Pbr]
    Raw[Worker result bands\nRGBA or G-format auxiliaries]
    Router[Results.lua\njob check + routing]
    Dn[Denoise.lua\noptional direct pixel filter]
    Post[PostWorker Actors\noptional temporal / filter / fog / resolve]
    View[View.lua / EditableImage]
    FG[ForegroundLayer\noptional character image layer]
    Stats[Stats / diagnostics]

    Cfg --> Prep
    World --> Prep
    Prep --> Job
    Job --> Workers
    Workers --> Core
    Core --> Raw
    Raw --> Router
    Router -->|ordinary pixel bands| Dn
    Dn --> View
    Router -->|fmt = G| Post
    Post -->|post rows RGBA| View
    Router --> Stats
    Workers -. probe-role records .-> Router
    Router -. Probes messages to render/probe Actors .-> Workers
    World --> FG
    Cfg --> FG
    FG -. screen-space overlay / shadow composition .-> View
```

### 6.3 Ray-query DFD — penetration-aware trace

```mermaid
flowchart TD
    Input[Trace inputs\norigin, direction, per-call options]
    Cfg[Config.Read()\nmaxRange, maxDistance, rule, limits]
    Filter[FilterState.new()\nprivate RaycastParams copy]
    Cast[Workspace:Raycast]
    Hit{Hit?}
    Rule{Rule accepts hit?}
    Validate{Candidate is hit or ancestor\nand Skip succeeds?}
    Segment[Append segment / distance]
    Continue[Exclude candidate; reduce remaining range; continue]
    Stop[Set finalHit and stop]
    Miss[Record clear segment and stop]
    Result[TraceResult]
    Safety[Hard maxIterations limit]

    Input --> Cfg --> Filter --> Cast --> Hit
    Hit -->|no| Miss --> Result
    Hit -->|yes| Rule
    Rule -->|no rule / nil / limit reached| Stop --> Result
    Rule -->|candidate| Validate
    Validate -->|yes| Segment --> Continue --> Cast
    Validate -->|no| Stop
    Safety -. bounds loop .-> Cast
```

## 7. Cross-system data contracts

| Boundary | Payload / data | Producer → consumer | Source location |
|---|---|---|---|
| Public config | Partial config table; validated and copied state | Caller → `Config.Set` → renderer/query readers | `init.lua`, `Config.lua`, `Types.lua` |
| Render job | Job id, mode/engine, dimensions, camera, FOV, bounces, distance, budget, sun, ignore list, terrain, texture/sky payloads, look, emitters, probe/volume settings, diagnostic flags | `Workers.startJob` → render/probe Actors | `Renderer/Workers.lua` |
| Realtime camera | Job id, camera/FOV/sun, moving flag, block sizes, blend, samples, budget, ignore and changed emitter/volume data | `Workers.sendCam` → render/probe Actors; post Actors get a reduced camera payload | `Renderer/Workers.lua`, `RenderWorker.client.lua`, `PostWorker.client.lua` |
| Render result | Worker id, job id, row bands, pass count, done flag, timings, optional diagnostics | Render Actor → `Result` BindableEvent → `Results.onResult` | `RenderWorker.client.lua`, `Renderer/Workers.lua`, `Renderer/Results.lua` |
| G-format result | `fmt = "G"`; per-pixel demodulated light plus normal/depth auxiliary data | Render Actor → `Results.routeBands` → post Actors as `Bands` | `RenderWorker.client.lua`, `Renderer/Results.lua`, `Renderer/Lights.lua`, `PostWorker.client.lua` |
| Post result | Post worker id, job id, first row, row count, RGBA bytes | Post Actor → `Result` BindableEvent → `EditableImage:WritePixelsBuffer` | `PostWorker.client.lua`, `Renderer/Results.lua` |
| Probe records | Probe slot records; peer updates are sent as `Probes` messages | Probe Actor → Results router → render/probe Actors | `RenderWorker.client.lua`, `Renderer/Results.lua`, `Renderer/Lights.lua`, `TraceCore.lua` |
| Still dump | HDR float RGB bands for each worker's assigned rows | Render Actor (`Dump`) → result event → `Still.hdr` → `runPost` | `RenderWorker.client.lua`, `Renderer/Still.lua`, `Renderer/Results.lua` |
| Query result | Segments, final hit, total distance, penetrated instances | `Tracer.Trace` → caller / optional `Visualizer.Draw` | `Tracer.lua`, `Visualizer.lua`, `Queries.lua` |

## 8. Failure, stale-result, and teardown paths

- A worker error is sent through the `Result` BindableEvent. `Results.onResult` retries by destroying/rebuilding workers within its retry window; after the retry limit it calls `failToDefault`.
- `failToDefault` tears down worker Actors, texture/sky/particle state, output GUI/image, foreground layer, VR resources, and resets `renderMode` to `Default` (`Renderer/Workers.lua`).
- Results whose `message.job` does not match the current `RT.jobId` are ignored (`Renderer/Results.lua`). This prevents an older camera/job result from overwriting the current frame.
- In the normal renderer loop, selecting `Default` tears down the software-renderer overlay and workers and leaves the picture to Roblox's renderer (`Renderer/FrameLoop.lua`).
- `Tracer.Trace` has a hard `Config.maxIterations` bound. A failed or unsafe penetration skip is treated as a solid hit; the query path does not depend on renderer teardown.

## 9. Source cross-reference

| Diagram area | Primary files to inspect |
|---|---|
| Public API and configuration | `src/RayPartTracer/init.lua`, `Config.lua`, `Types.lua` |
| Renderer assembly and scheduling | `Renderer/init.lua`, `Renderer/State.lua`, `Renderer/FrameLoop.lua` |
| Scene input preparation | `Renderer/Helpers.lua`, `Renderer/Textures.lua`, `Renderer/SkyParticles.lua`, `Renderer/Lights.lua` |
| Actor lifecycle and messages | `Renderer/Workers.lua`, `RenderWorker.client.lua`, `PostWorker.client.lua` |
| Pixel evaluation | `TraceCore.lua`, `Pbr.lua` |
| Result routing and image output | `Renderer/Results.lua`, `Renderer/View.lua`, `Denoise.lua` |
| Still and character paths | `Renderer/Still.lua`, `Layers/ForegroundLayer.lua`, `Layers/CharacterLighting.lua`, `Layers/ShadowMath.lua` |
| Query path | `Tracer.lua`, `FilterState.lua`, `Queries.lua`, `PenetrationRule.lua`, `Visualizer.lua` |

