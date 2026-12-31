#!/bin/bash
# The checks of files on a slow disk (`-KiriSlowDiskTest`): builds the
# library that holds up the disk (scripts/slow-disk.c) and runs the app's
# self-test with it. Needs a Debug build: a signed release loads no library.
#
#   scripts/test-slow-disk.sh <path of Kiri.app> [-KiriSlowDiskFolder <folder>]
#
# KIRI_SLOW_DISK_LOG=1 prints where the main thread asked the disk.
set -euo pipefail
app=${1:?Usage: scripts/test-slow-disk.sh <path of Kiri.app>}
shift
here=$(cd "$(dirname "$0")" && pwd)
folder=$(mktemp -d /tmp/kiri-slow-test-XXXX)
trap 'rm -rf "$folder"' EXIT
log=$folder/kiri.log
clang -dynamiclib -Wall -Werror -arch "$(uname -m)" -o "$folder/slow-disk.dylib" "$here/slow-disk.c"
echo sample > "$folder/sample.txt"

DYLD_INSERT_LIBRARIES="$folder/slow-disk.dylib" "$app/Contents/MacOS/Kiri" "$folder/sample.txt" -KiriSlowDiskTest YES \
  -ApplePersistenceIgnoreState YES "$@" > "$log" 2>&1 &
pid=$!
waited=0
while kill -0 $pid 2>/dev/null && [ $waited -lt 240 ]; do sleep 1; waited=$((waited + 1)); done
if kill -0 $pid 2>/dev/null; then echo "SELFTEST FAIL it did not end in $waited s"; kill $pid; fi
wait $pid || echo "SELFTEST FAIL Kiri ended with status $?"
if [ -n "${KIRI_SLOW_DISK_LOG:-}" ]; then cat "$log"; else grep -E '^SELFTEST|Fatal error' "$log" || true; fi
if grep -q 'SELFTEST FAIL' "$log" || ! grep -q 'SELFTEST DONE' "$log"; then exit 1; fi
