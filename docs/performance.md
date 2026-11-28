# Measuring GPU cost and power

How to measure the renderer's GPU cost and power, compare shader changes, and find where the cost is.

## Ground rules

- Keep the look, the render resolutions and 30 fps.  Optimise the work within the existing passes instead.
- Judge a change by power from `make profile`.  Unpaced snapshot timings are only a quick screen (see "Why snapshot timings mislead").
- Check that the image is unchanged, or that any change is intended, by comparing decoded pixels.

## Tools

### Snapshots

```sh
make snapshot TIME=60 SIZE=2880x1800 SCALE=2 SEED=1
```

Renders the 60 frames before `TIME` offscreen, so temporal history converges, writes the last one to `build/snapshot.png` and prints the average GPU time per frame.  Snapshots are unpaced: the GPU runs as fast as it can, near its full clock.

### Power: `make profile`

```sh
make profile                 # working tree against HEAD
make profile BASE=v3         # working tree against another revision
make profile BASE=none       # a single profile of the working tree
```

Run it from Terminal, with the Mac left idle: `powermetrics` needs `sudo`, which is authenticated interactively once, before any measuring, and kept alive for the whole session.  It cannot run from a non-interactive shell.  The Mac is kept awake while it runs.

It is an A/B comparison.  The base revision is exported with `git archive` into `build/profile-base/<commit>/` and built there (cached per commit), so the working tree is never touched; the working tree is built as usual.  It then alternates profiles of the two builds, base, change, change, base and so on, so steady drift in background load and temperature cancels out.  It refuses to run when the working tree's `Sources`, `Resources` and `Makefile` match the base.  The base is built with its own Makefile and harness, so it must be recent enough to have the profiling support.

Each profile samples a 20-second idle baseline, warms the renderer for 30 seconds, then measures 60 seconds of offscreen rendering paced at 30 fps: 2880x1800 pixels, 2x scale, seed 1, flight time 60-120 seconds.  The render target uses private storage and one frame in flight, so window presentation and compositor costs are excluded.  The CPU, GPU and combined readings cover the system's processors, not total machine or display power.  With the default two pairs a session takes about 7.5 minutes.

Overrides: `BASE` (default `HEAD`), `PAIRS` (default 2), `SIZE`, `SCALE`, `SEED`, `TIME` (flight time at the start of measurement, at least `WARMUP`), `WARMUP` (seconds), `SAMPLES` and `BASELINE_SAMPLES` (defaults 30 and 10), and `INTERVAL` (milliseconds, default 2000).  Rendering lasts `SAMPLES * INTERVAL / 1000` seconds per profile.

The report at the end, also saved as `report.txt`, lists every profile's increase over its idle baseline with its frame rate and GPU frequency residency, then each build's mean and the spread between its runs, then the GPU delta and whether it is larger than that spread.  A delta within the spread is noise: run more pairs before concluding anything.

Each session creates a directory under `build/profiles/` with `session.txt` and one subdirectory per profile holding the raw `baseline.txt` and `power.txt` samples, settings, source and executable hashes, frame-rate statistics and `summary.txt`.  A profile fails if samples are incomplete or the frame rate falls below 98% of the target.

The figure to compare is the GPU increase over baseline.  Treat CPU and combined increases with care: background activity during a baseline (a CPU baseline above the rendering reading, say) makes them meaningless for that profile.

### Per-pass timings: `make timings`

```sh
make timings
make timings WARMUP=1 DURATION=2   # quick smoke test
```

Uses the same default resolution, scale, seed, warmup and flight segment as `make profile`, and renders paced for `DURATION` seconds (default 60).  It needs GPU access but no `sudo`.  Timestamp counters are attached to the vertex and fragment stages of each pass, and the bloom levels are grouped into downsample and upsample totals.  Results under `build/timings/` are `passes.txt` (the summary), `pass-timestamps.csv`, `timing-clock.txt`, the settings and whole-frame timings.

Read them with care:

- Stage intervals overlap and include dependency waits, so they do not add up to the frame time.
- Use the fragment intervals.  A pass's vertex stage can start long before its fragments, so vertex-start-to-fragment-end makes cheap passes such as bloom look expensive.
- Percentages are of summed fragment intervals, not whole-frame time.
- Timestamp collection adds overhead of its own.  It is disabled in the saver, snapshots and `make profile`.

## Why snapshot timings mislead

At 30 fps the GPU governor does not idle the GPU after each frame: it lowers the clock until the work fills the frame interval.  The saver runs between about 338 and 618 MHz, mostly at the 338 MHz floor, whereas unpaced snapshots run at up to 1380 MHz.  So:

- Paced GPU milliseconds are useless for A/B comparisons.  They stay near the frame interval whatever the workload and vary by about 10% between identical runs.
- Power falls by less than snapshot milliseconds suggest, because cutting work moves time to a lower clock rather than to idle.
- Cache misses cost more cycles at full clock than at the saver's clock, so memory-access fixes look better in snapshots than they are in power.  Arithmetic changes track power reasonably, but confirm them with `make profile` all the same.
- Once the GPU spends most of its time at the floor, further savings come only from fewer active cycles there, with diminishing returns per millisecond.

The report shows the average GPU active residency, active frequency and share of time at the lowest frequency for each profile, from the residency `powermetrics` records in `power.txt`.  A change that moves residency towards the floor, or lowers active residency at the floor, is a real saving.

## Comparing two variants

1. For snapshot screening, build the baseline and the candidate into separate copies of the harness bundle, for example `build/exp/A.app` and `build/exp/B.app`.  Shaders compile at runtime from `Contents/Resources/Shaders.metal`, so a shader-only variant just needs that file replaced; Swift changes need a rebuilt binary.
2. Screen with unpaced snapshots, interleaving the two builds and repeating each.  Cover the intro and steady flight across several seeds: seed 1 at 8 s and 60 s, seed 3 at 75 s and seed 5 at 120 s.  Snapshot timings are consistent to about 0.5 ms.
3. Compare the decoded RGB pixels of each pair, not file sizes or impressions.  Report the changed-pixel count and the largest difference, or the mean difference and PSNR for intended changes, and inspect amplified-difference crops.  Watch anything that changes edges live as well: some artefacts, such as block structure along approaching edges, show only in motion.
4. Confirm with `make profile`, run from Terminal with the change in the working tree and the base committed.  Only compare profiles from the same session.

The unsandboxed shell has a different `$TMPDIR` from the sandboxed one, so keep generated files in the project or the scratchpad.

## Finding the bottleneck

Use ablation: make shader variants with one component removed or altered (a texture fetch, a sheet group's integration, the tile size of a field, the step jitter) and compare them with the baseline as above.  A component whose removal saves little unpaced can still matter at the saver's clock, so ablate in power for anything arithmetic-heavy.

`xctrace record --template 'Metal System Trace' --instrument 'Metal GPU Counters'` works unsandboxed, but from the command line it records only the default counter; choosing the performance-limiter counter set needs the Instruments GUI.

What to keep in mind about the raymarch, which dominates the frame:

- Texture-cache misses on the finely tiled fields (detail, then filigree) are the main cost.  Keep neighbouring rays sampling nearby texels: anything that scatters adjacent rays along their length, such as per-pixel step offsets, costs far more than it looks.
- Fetch bandwidth matters more than precision, so prefer the narrowest texture format that holds the data.
- Sheet-integration arithmetic is cheap per sample but adds up; skip it wherever its contribution is provably zero, and keep such skips image-identical.
- An optimisation that measured as noise before a bigger bottleneck was removed may pay off afterwards.  Re-ablate after each significant change rather than relying on old results.

Changes that measured no gain, and need a new reason before trying again:

- Half-precision colour accumulation.
- Early saturation inside the error-function evaluation, and a simplified integral for saturated endpoints of opposite sign.
- Reusing the reciprocal gradient, or reciprocal-square-root normalisation.
- Bypassing the pocket wall and rim calculations for rays that cannot reach them.
- Copying the baked noise into shader-read-only volumes to allow driver texture optimisations, and explicit level-zero sampling.
- Larger step-jitter blocks than 8x8: uniform per-frame jitter is barely faster, and 8x8 already shows slight blocks along approaching edges.

## Metal documentation

- [Sampling GPU data into counter sample buffers](https://developer.apple.com/documentation/metal/sampling-gpu-data-into-counter-sample-buffers)
- [Converting GPU timestamps into CPU time](https://developer.apple.com/documentation/metal/converting-gpu-timestamps-into-cpu-time)
- [Optimising texture data](https://developer.apple.com/documentation/metal/optimizing-texture-data)
