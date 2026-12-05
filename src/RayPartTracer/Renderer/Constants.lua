--!strict
-- RayPartTracer / Renderer / Constants
-- Fixed numbers of the renderer (rows per band, timeouts, texture limits ...). Nothing here changes while it runs.

return {
----------------------------------------------------------------------------
-- CONSTANTS
----------------------------------------------------------------------------

-- Roblox's EditableImage is limited to 1024 x 1024 pixels. The LONGER side of the
-- picture is never larger than this. If Roblox changes the limit, change it here.
MAX_IMAGE_SIZE = 1024,

-- Rows per band. Band b is rendered by worker (b % workerCount). The realtime engine's
-- blocks (1, 2, 4) must divide this number.
BAND_ROWS = 4,

-- Seconds to wait for all workers to say "ready" before giving up.
WORKER_START_TIMEOUT = 10,

WORKER_FOLDER_NAME = "RayPartTracerWorkers",

-- v9. A worker error first rebuilds the workers (up to this many times within the window, in
-- seconds) and only then falls back to "Default". Errors that repeat every time are bugs and
-- still end in "Default"; one-off ones (a part destroyed mid-ray, ...) no longer cost the picture.
WORKER_MAX_RETRIES = 2,
WORKER_RETRY_WINDOW = 30,

-- v9. Benchmark: longer side of the test picture, and how often each thread count is run
-- (the faster run counts; the first one warms things up).
BENCH_SIZE = 256,
BENCH_RUNS = 2,

-- v9. Still render: seconds of post-processing work per frame (denoise, bloom, colour).
POST_SLICE_SECONDS = 0.008,

-- v9. Realtime engine: how often the auto quality may change the block size (seconds).
RT_ADAPT_INTERVAL = 0.4,

-- v9. Still render: longest wait for the textures before the picture starts anyway (seconds).
STILL_TEXTURE_WAIT = 12,

-- v8 textures. At most this many DIFFERENT decal images go into one library
-- (each worker keeps its own copy, so this bounds the memory).
TEXTURE_MAX_IMAGES = 96,
PBR_EXTRA_IMAGES = 96, -- v13.8: room for the Albedo / Normal / Roughness / Metalness maps

-- Seconds of scanning / shrinking per frame before the build thread yields.
TEXTURE_SLICE_SECONDS = 0.01,

-- After the world changed (a Decal was added...) wait this long for it to calm down,
-- and never rebuild more often than the minimum interval.
TEXTURE_QUIET_SECONDS = 1,
TEXTURE_MIN_INTERVAL = 3,
-- v13.2: the engine chooses the pause between two scans itself. A slow scan (a big world) must not run
-- all the time, so the pause is a multiple of the length of the last scan; the multiple depends on how
-- much room the frame rate has: plenty (>= 45 fps) 2x, normal (>= 25 fps) 4x, low 8x. With plenty of
-- room the pause may also be shorter than TEXTURE_MIN_INTERVAL (down to TEXTURE_FAST_INTERVAL).
-- Never longer than TEXTURE_MAX_INTERVAL seconds. A change after a long calm time is always picked
-- up as soon as the world has been quiet for TEXTURE_QUIET_SECONDS.
TEXTURE_MAX_INTERVAL = 30,
TEXTURE_FAST_INTERVAL = 2,
}
