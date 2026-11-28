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
make profile
```

Run it from Terminal: `powermetrics` needs `sudo`, which is authenticated interactively before sampling starts.  It cannot run from a non-interactive shell.

By default it samples a 20-second idle baseline, warms the renderer for 30 seconds, then measures 60 seconds of offscreen rendering paced at 30 fps: 2880x1800 pixels, 2x scale, seed 1, flight time 60-120 seconds.  The render target uses private storage and one frame in flight, so window presentation and compositor costs are excluded.  The CPU, GPU and combined readings cover the system's processors, not total machine or display power.

Overrides: `SIZE`, `SCALE`, `SEED`, `TIME` (flight time at the start of measurement, at least `WARMUP`), `WARMUP` (seconds), `SAMPLES` and `BASELINE_SAMPLES` (defaults 30 and 10), and `INTERVAL` (milliseconds, default 2000).  Rendering lasts `SAMPLES * INTERVAL / 1000` seconds.

Each run creates a directory under `build/profiles/` holding the raw `baseline.txt` and `power.txt` samples, settings, source and executable hashes, frame-rate statistics and `summary.txt`.  A run fails if samples are incomplete or the frame rate falls below 98% of the target.

The figure to compare is the GPU increase over baseline.  Treat CPU and combined increases with care: background activity during the baseline (a CPU baseline above the rendering reading, say) makes them meaningless for that run.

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

`power.txt` records GPU frequency residency for each sample.  Read it alongside the summary: a change that moves residency towards 338 MHz, or lowers active residency at the floor, is a real saving.

## Comparing two variants

1. Build the baseline and the candidate into separate copies of the harness bundle, for example `build/exp/A.app` and `build/exp/B.app`.  Shaders compile at runtime from `Contents/Resources/Shaders.metal`, so a shader-only variant just needs that file replaced; Swift changes need a rebuilt binary.
2. Screen with unpaced snapshots, interleaving the two builds and repeating each.  Cover the intro and steady flight across several seeds: seed 1 at 8 s and 60 s, seed 3 at 75 s and seed 5 at 120 s.  Snapshot timings are consistent to about 0.5 ms.
3. Compare the decoded RGB pixels of each pair, not file sizes or impressions.  Report the changed-pixel count and the largest difference, or the mean difference and PSNR for intended changes, and inspect amplified-difference crops.  Watch anything that changes edges live as well: some artefacts, such as block structure along approaching edges, show only in motion.
4. Confirm with alternating power runs started from Terminal, with the Mac left idle:

```sh
caffeinate -i zsh -c 'for a in A B A B; do /bin/zsh Scripts/profile.zsh build/exp/$a.app/Contents/MacOS/NebulaHarness build/profiles/$a 2880x1800 2 1 60 30 30 10 2000; done'
```

Four runs take about 7.5 minutes.  Alternating cancels drift in background load and temperature; only compare runs from the same session.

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
