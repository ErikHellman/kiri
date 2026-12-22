#!/bin/bash
# The checks of remote files (`-KiriRemoteTest`): starts the private ssh
# server of scripts/test-sshd.sh, runs the app's self-test against it, and
# stops it again.
#
#   scripts/test-remote.sh <path of Kiri.app> [stage]
#
# Without a stage, all of them run: most in one launch, and the ones that
# need a launch of their own (password, quit) after it.
set -euo pipefail
app=${1:?Usage: scripts/test-remote.sh <path of Kiri.app> [stage]}
stage=${2:-}
here=$(cd "$(dirname "$0")" && pwd)
folder=$(mktemp -d /tmp/kiri-sshd-XXXX)
log=$folder/kiri.log
finish() {
  "$here/test-sshd.sh" stop "$folder"
  rm -rf "$folder"
}
trap finish EXIT
"$here/test-sshd.sh" start "$folder" > /dev/null
echo sample > "$folder/sample.txt"
failed=0

run() {
  "$app/Contents/MacOS/Kiri" "$folder/sample.txt" -KiriRemoteTest YES -KiriRemoteFolder "$folder" \
    -ApplePersistenceIgnoreState YES "$@" > "$log" 2>&1 &
  local pid=$! waited=0
  while kill -0 $pid 2>/dev/null && [ $waited -lt 240 ]; do sleep 1; waited=$((waited + 1)); done
  if kill -0 $pid 2>/dev/null; then echo "SELFTEST FAIL it did not end in $waited s"; kill $pid; failed=1; fi
  wait $pid || { echo "SELFTEST FAIL Kiri ended with status $?"; failed=1; }
  grep -E '^SELFTEST|Fatal error' "$log" || true
  if grep -q 'SELFTEST FAIL' "$log" || ! grep -q 'SELFTEST DONE' "$log"; then failed=1; fi
}

case $stage in
  '')
    run
    run -KiriRemoteStage password -KiriRemoteSSH "$folder/fake-ssh"
    run -KiriRemoteStage quit
    ;;
  password) run -KiriRemoteStage password -KiriRemoteSSH "$folder/fake-ssh" ;;
  *) run -KiriRemoteStage "$stage" ;;
esac
exit $failed
