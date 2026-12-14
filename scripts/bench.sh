#!/bin/zsh
# Usage: scripts/bench.sh [--only M1|M2] [--skip-build]
# Adapted from Kinema's local release benchmark runner.
set -euo pipefail
cd "${0:A:h:h}"
scenario=""
build=1
while (( $# )); do
    case "$1" in
        --only)
            (( $# >= 2 )) && [[ "$2" == M1 || "$2" == M2 ]] || { print -u2 'Expected --only M1 or M2'; exit 2; }
            scenario=$2
            shift ;;
        --skip-build) build=0 ;;
        -h|--help) sed -n '2p' "$0"; exit 0 ;;
        *) print -u2 "Unknown option $1"; exit 2 ;;
    esac
    shift
done

# Keep SwiftPM's manifest module cache and media derivatives inside this worktree or the scratch dir.
mkdir -p .build/bench-module-cache Benchmarks/results
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/bench-module-cache"
export CLANG_MODULE_CACHE_PATH="$SWIFTPM_MODULECACHE_OVERRIDE"
flags=(--disable-automatic-resolution -c release -j 2 -Xswiftc -enable-testing)

zmodload zsh/system
zsystem flock -t 0 -f bench_lock "$0" || { print -u2 'A Phasma benchmark already holds this worktree lock.'; exit 2; }
work=$(mktemp -d "${TMPDIR:-/tmp}/phasma-bench.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export PHASMA_CACHE_DIR="$work/media-cache"
export PHASMA_BENCH_SWIFT="$(swift --version | sed -n '1p')"
export PHASMA_BENCH_OS="$(sw_vers -productVersion)"
export PHASMA_BENCH_SHA="$(git rev-parse HEAD 2>/dev/null || echo source)"
export PHASMA_BENCH_BRANCH="$(git branch --show-current 2>/dev/null || true)"
export PHASMA_BENCH_DIRTY="$(git status --porcelain 2>/dev/null || true)"
export PHASMA_BENCH_CHIP="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || true)"
export PHASMA_BENCH_MEMORY="$(sysctl -n hw.memsize 2>/dev/null || true)"
if (( build )); then
    swift build "${flags[@]}" --build-tests
fi
# Use a private app identity and a temporary bundle even when a shipping build is installed.
bundle="$work/Phasma.app"
mkdir -p "$bundle/Contents/MacOS"
app="$bundle/Contents/MacOS/Phasma"
cp "$(swift build "${flags[@]}" --show-bin-path)/Phasma" "$app"
cp Resources/Info.plist "$bundle/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string com.bsuite.phasma.dev "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"

# The build this script just ran is load of its own making: let the machine settle before sampling,
# for up to five minutes. If something else keeps it busy the run is still recorded, as unqualified.
cores=$(sysctl -n hw.logicalcpu)
for _ in {1..60}; do
    load=$(sysctl -n vm.loadavg | awk '{print $2}')
    (( load < cores / 2.0 - 0.5 )) && break
    sleep 5
done

python3 scripts/bench-report.py --load "$work/before.json"
test_status=0
if [[ -n "$scenario" ]]; then export PHASMA_REFERENCE_ONLY="$scenario"; fi
PHASMA_REFERENCE_OUTPUT="$work/metrics.json" \
    timeout 1500 swift test "${flags[@]}" --skip-build --filter ReferenceBenchmark.releaseGate \
    || test_status=$?
shell_status=0
PHASMA_BENCH="$work/shell" timeout 120 "$app" || shell_status=$?
if (( shell_status == 0 )); then
    PHASMA_BENCH="$work/shell-warm" timeout 120 "$app" || shell_status=$?
fi
python3 scripts/bench-report.py --load "$work/after.json"
python3 scripts/bench-report.py "$work" "$test_status" "$shell_status" "$scenario"
