# Working on Phasma

Phasma is a personal project by Braylin. [Issues](https://github.com/Braylindorf/Phasma/issues) are welcome.
For bugs, use the [bug report form](https://github.com/Braylindorf/Phasma/issues/new?template=bug.yml).
Please include the app build, macOS version, chip, composition settings and steps from a
new project. Use synthetic samples and follow [Security](SECURITY.md) for private reports.
This repository does not accept pull requests.

## Development checks

Use Apple silicon, macOS 26 or later and Xcode 26 or later with Swift 6.2 or later.
SwiftPM resolves the first-party [PrismColor package](docs/color.md). Keep the manifest
and lockfile together. Local test commands use `timeout`. If it is missing, put the
GNU Coreutils version on your PATH. The build and hosted workflow do not require it.

```sh
swift build --disable-automatic-resolution -j 2
timeout 900 swift test --disable-automatic-resolution -j 2
```

Metal shaders compile at runtime. Run the complete suite on an Apple silicon Mac.
The hosted workflow builds all tests, runs the core, expressions and audio suites
serially, and verifies packaging. For a focused check, append `--filter PrismVideoTests`
to the test command. For the merged picture, set `PHASMA_PICTURE_DIR` to a temporary
directory and use `--filter MergedPicture`. Compare the PNGs as well as the pixel checks.

Tests use generated fixtures in temporary directories. Leave the audio device closed
and avoid camera, microphone and screen capture permissions. Run diagnostic launches
with a separate bundle identifier. The self-test drives a real window and needs an idle
desktop. Covered windows can cause skips. Each diagnostic quits when finished.

```sh
PHASMA_BUNDLE_ID=com.bsuite.phasma.dev scripts/bundle.sh release
app=build/Phasma.app/Contents/MacOS/Phasma
checks=$(mktemp -d)
PHASMA_SNAPSHOT="$checks/screens" timeout 300 "$app"
PHASMA_SELFTEST="$checks/self" timeout 300 "$app"
PHASMA_BENCH="$checks/perf" timeout 120 "$app"
```

Review `snapshot.log`, `selftest.log` and `bench.txt`. See the [release benchmarks](Benchmarks/README.md)
for the reference compositions and how to distinguish a quiet run from one under load.

## Architecture

- PhasmaCore defines value types, exact time, IDs, editing, validation and exchange types.
  Preserve stored IDs. Keep a gesture to one undo step. Time ranges are half-open.
- PhasmaVector and PhasmaExpressions feed PhasmaEval. The evaluator samples properties
  and builds frame and audio plans. Cache by content and compare cached and cold renders.
- PhasmaMedia, PhasmaRender, PhasmaAudio and PhasmaEval communicate through Core.
  PhasmaEngine coordinates preview and export. PhasmaUI and PhasmaApp host the editor.
- Work in premultiplied Rec. 709 on IOSurfaces. Keep decoding, disk I/O and GPU waits
  off the main thread. The audio callback must never allocate, lock or wait.

## Package a release locally

Review the version and build in `Resources/Info.plist`, release notes, lockfile,
license and notices. From a reviewed checkout with `PHASMA_BUNDLE_ID` unset, run

```sh
scripts/release.sh
(cd build && shasum -a 256 -c Phasma-1.0.0-arm64.zip.sha256 Phasma-1.0.0-source.zip.sha256)
```

The release script strips and signs the app ad hoc, verifies it before and after
extraction, checks that an incomplete copy fails verification and writes app and source
archives with SHA-256 sidecars. Keep the matching dSYM locally. Inspect the file list
and repeat the development checks from the source ZIP in a new directory.
`scripts/source-release.py` lists public files and includes Swift sources and tests.
The scripts make no Git changes and upload nothing.
