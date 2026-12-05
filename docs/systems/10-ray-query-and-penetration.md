# 10 — Ray-query utilities and penetration rules

## 1. Separate from image rendering

The query API is a gameplay utility layer. It uses Workspace raycasts to answer questions such as “what does this ray hit?” or “can this point see that target?” It does not produce a rendered image and does not require the image renderer to be active.

The public API exposes `Trace`, `TraceAndDraw`, `Draw`, `CanSeePart`, `CanSeePoint`, and `Rules`.

## 2. Trace loop

`Tracer.lua` implements an iterative trace. It casts a ray, records a segment, asks the configured penetration rule whether the hit may be skipped, updates the filter state, and continues until it reaches a stopping condition such as no hit, maximum distance, maximum penetration count, or maximum iteration count.

The result contains:

- `segments`: ordered ray segments with start/end positions and hit/penetration information;
- `finalHit`: the blocking hit, or nil if the ray was not stopped by a hit;
- `totalDistance`: accumulated travel distance in studs;
- `penetrated`: ordered instances that were allowed to be passed through.

A maximum iteration limit is important because user-provided rules must not be able to create an unbounded loop.

## 3. FilterState and caller safety

`FilterState.new` creates a new RaycastParams object and copies the caller's settings. The tracer can then update its own filter without mutating the caller's original params.

For Exclude filters, skipping an instance means adding it to the exclusion list. For Include filters, skipping means removing the directly included instance. If the hit is only a descendant of an included ancestor and is not directly listed, the helper cannot safely remove only that descendant and reports failure. The tracer treats an unskippable hit as solid.

## 4. Penetration rule contract

A rule receives a `RaycastResult` and returns either:

- an Instance (the hit instance or an ancestor that contains it) to skip; or
- nil to stop the trace.

The tracer validates that the returned instance contains the actual hit. Returning an unrelated object is rejected. Returning a Model can make all ray hits inside that Model count as one penetration.

## 5. Built-in rules

`PenetrationRule.lua` provides:

- `ByTag(tag)` — checks the hit instance and ancestors for a CollectionService tag;
- `ByAttribute(name, expected?)` — checks an attribute on the hit instance or an ancestor;
- `ByMaterial(materials)` — checks the material reported by the hit;
- `MaxThickness(studs)` — passes BaseParts whose thinnest size dimension is at or below the threshold;
- `Any(...)` — accepts the first rule that returns an instance;
- `All(...)` — accepts only when every rule returns an instance.

Be careful with `MaxThickness`: thin character limbs can also satisfy the threshold. The source explicitly warns that this rule may pass through other players unless constrained with tags or combined rules.

## 6. Visibility queries

`CanSeePoint` and `CanSeePart` deliberately force `maxPenetrations = 0` so a global penetration rule cannot accidentally make line-of-sight tests see through blockers. `CanSeePart` tests the centre by default and can sample eight inset corner points when `sampleCorners = true`. The target must have `CanQuery = true` to be detected by the raycast system.

## 7. Visualizer

`Visualizer.Draw` displays returned segments as thin Parts. It uses a pool to avoid repeatedly creating/destroying Parts. The default colours distinguish ordinary segments from segments that passed through an object. This is optional debugging output and is separate from the image renderer's output surface.

## 8. Safe usage pattern

```lua
local RPT = require(game.ReplicatedStorage.RayPartTracer)
local rules = RPT.Rules

local result = RPT.Trace(origin, direction, {
    maxDistance = 500,
    maxPenetrations = 2,
    rule = rules.ByTag("RayPassThrough"),
})

print("Distance:", result.totalDistance)
print("Final hit:", result.finalHit and result.finalHit.Instance)
```

Use per-call options when a query needs different rules from the global defaults. Use `CanSeePoint` / `CanSeePart` for visibility rather than reusing a penetration-enabled Trace call.
