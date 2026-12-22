#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
MODULE_CACHE="$ROOT/.build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$MODULE_CACHE"
export SWIFTPM_MODULECACHE_OVERRIDE="$MODULE_CACHE"

# The suite takes about 15 seconds once built. One test that never finishes used
# to sit until CI's 30-minute limit and leave no name behind: `swift test` hands
# its output on in large blocks, so the log just stops mid-line with hundreds of
# tests apparently pending. Stop it here instead, and say which tests are left.
LIMIT=${FINDERAI_TEST_TIMEOUT:-300}

mkdir -p "$MODULE_CACHE"
cd "$ROOT"
swift build --build-tests --disable-sandbox

WORK=$(mktemp -d "${TMPDIR:-/tmp}/finderai-tests.XXXXXX")
EVENTS="$WORK/events.jsonl"
WATCHER=""
cleanup() {
    [ -z "$WATCHER" ] || kill "$WATCHER" 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Prints every descendant of a process, so only what this script started is stopped.
descendants() {
    for child in $(pgrep -P "$1" 2>/dev/null); do
        echo "$child"
        descendants "$child"
    done
}

# The suite stays in the foreground so that Ctrl-C reaches it.
MAIN=$$
(
    waited=0
    while [ "$waited" -lt "$LIMIT" ]; do
        sleep 1 >/dev/null 2>&1
        waited=$((waited + 1))
    done
    : >"$WORK/timed-out"
    : >"$WORK/stop"
    for pid in $(descendants "$MAIN"); do
        case "$(ps -o command= -p "$pid" 2>/dev/null)" in
            *"swift test"* | *swift-test* | *swiftpm-testing-helper* | *xctest*)
                echo "$pid" >>"$WORK/stop"
                ;;
        esac
    done
    while read -r pid; do
        case "$(ps -o command= -p "$pid" 2>/dev/null)" in
            *swiftpm-testing-helper*) sample "$pid" 1 -file "$WORK/sample.txt" >/dev/null 2>&1 || true ;;
        esac
    done <"$WORK/stop"
    while read -r pid; do
        kill "$pid" 2>/dev/null || true
    done <"$WORK/stop"
) &
WATCHER=$!

status=0
swift test --skip-build --disable-sandbox --event-stream-output-path "$EVENTS" || status=$?

if [ -e "$WORK/timed-out" ]; then
    # Let the watcher finish collecting before reading what it wrote.
    wait "$WATCHER" 2>/dev/null || true
    WATCHER=""
    echo
    echo "error: the tests did not finish within ${LIMIT}s. Started but never finished:"
    python3 -I "$ROOT/scripts/unfinished-tests.py" "$EVENTS" || true
    if [ -s "$WORK/sample.txt" ]; then
        echo
        echo "Where the threads were (nothing here for a test that is only waiting):"
        sed -n '/^Call graph/,/^Total number/p' "$WORK/sample.txt" | head -n 200
    fi
    exit 1
fi
[ "$status" -eq 0 ] || exit "$status"

"$ROOT/scripts/test-release-scripts.sh"
