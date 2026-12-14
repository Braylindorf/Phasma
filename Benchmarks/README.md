# Phasma release benchmark

Run `scripts/bench.sh` on the target M1 Pro while other builds are idle. The runner builds with
`-c release -j 2`, generates media in a temporary directory, and runs the integration test against
the evaluator, media library, compositor and preview engine. It also runs the app's existing
offscreen shell benchmark. Nothing plays through an audio device.

`--only M1` or `--only M2` limits the reference projects. `--skip-build` reuses a release test build.
Each run leaves JSON and a Markdown table in `Benchmarks/results/`, keyed by UTC time and Git revision.
The gate exits nonzero for a missed or unverified budget, a dirty checkout, a runner error, or an
unqualified load. Warmup is excluded. Load and competing Swift processes are sampled before and
after the run. A missing sample or a one-minute load at least half the logical core count is
unqualified. These samples do not describe every moment of the run.

The 300 frame samples are p95 after the first frame warms the renderer. Per-frame planning and source
gathering are measured using wall time. Encode is the compositor's CPU wall interval and GPU time
comes from the command buffer. The CPU budget uses p95 of per-frame plan plus encode, excluding media
gathering. The finished-frame cache is bypassed, while layer and decoded-source caches operate
normally. Playback counts distinct delivered frames over the ten-second composition and reports
the engine's drops separately. Footprint is the peak sampled at frame delivery. The cached-clock
check uses six frames and a file-backed click mixed offline. The timeline measurement drives real
canvas draws offscreen without requiring an uncovered display.

## Notes on two rows

- **Main thread per input event** is what the app adds per event for each of three gestures (an Effect
  Controls scrub, a keyframe drag in the timeline, a layer drag in the viewer), with every panel up. The
  interface bench's own event loop costs about 1 ms per event with nothing changing
  (`shell.pacing_baseline_per_event_ms`); that and the model edit itself are subtracted.
- **Load qualification** counts build and test processes that are using the CPU. A helper left asleep by
  some other test run does not disqualify a run; a busy one does. The script waits up to five minutes
  after its own build for the load to settle before the first sample.
