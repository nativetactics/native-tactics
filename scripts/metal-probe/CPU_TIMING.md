# CPU timing in the Metal replay path

For a diagnostic run, `DM_NVN_CPUPROF=every:60` measures CPU and wall time on positive guest frame numbers divisible by 60. All submissions for the same frame use the same selection. The interval is measured in frames. Reports contain observed totals only, with no extrapolation to unsampled frames.

Leave the variable unset or use `0` to disable the phase counters. Use `1` for all frames. Empty, malformed, zero and overflowing periods after `every:` disable sampling. `DM_NVN_GPUPROF` selects GPU measurements independently. Pipeline creation, resource registration and stall warnings have their own timers.

From the repository root, use a derived engine tree with generated Metal headers and test assets. The two Metal checks use real GPU work without launching a game.

```sh
python3 -IB scripts/metal-probe/test_cp_period.py "$TREE"
python3 -IB scripts/metal-probe/dispatch_timers.py "$TREE"
python3 -IB scripts/metal-probe/dispatch_timers.py "$TREE" --negative-control
```

The negative control passes only if the probe detects both intentional timer reads. The adjacent-frame test compares frames 192 and 193, each with 24 target switches and 24 completed GPU increments, under both encoding and archive modes.

### What a zero count means

The probe starts its pipeline on both a sampled frame and a skipped frame. On skipped frames, CPU profiling must read no clocks inside compute dispatch or render-target changes. The first dispatch also builds a pipeline, optionally checks an archive and registers resources. The probe counts those clocks separately, requires each interval to survive and rejects any unaccounted read.

On a warm skipped frame, the raw count inside both operations must be zero. The test compares complete submissions too. It uses frames 11 and 13 for empty versus 24 compute dispatches, then 15 and 17 for a steady target versus 24 switches. All four frames are outside the sample. The allowance of two reads applies only to unrelated submission work, following the [S2Arm regression](https://github.com/jhaizhou-ops/S2Arm/commit/54ae96913bfe1e90c32d7a108ba027f57e4a26dc).

### Texture uploads

Run `python3 -IB scripts/metal-probe/test_upload_clocks.py "$TREE"` to check the re-upload logger without a GPU. It compiles the timing guard from the derived host and substitutes the upload and log output. Leaving `DM_NVN_REUPLOADS` unset skips both logger timestamps. As in the original host, any defined value enables logging, including `0`. After 400 messages the logger stops measuring. The separate timing for actual resource commits and pipeline creation remains active for stall warnings and periodic statistics.
