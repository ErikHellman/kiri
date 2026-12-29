#!/bin/bash
# The checks that need a quit and the launch after it (`-KiriRelaunchTest`):
# a quit that keeps the session, and what the next launch brings back.
#
#   scripts/test-session.sh <path of Kiri.app> [case …]
#
# Each case runs in a copy of the app with a bundle identifier and a name of
# its own, so its preferences, its saved windows and its recovery copies are
# never those of your Kiri. The copies and what they stored are deleted at
# the end. Without a case, all of them run, four at a time.
set -uo pipefail
app=${1:?Usage: scripts/test-session.sh <path of Kiri.app> [case …]}
shift
here=$(cd "$(dirname "$0")" && pwd)
all=(keep event direct lost unreadable unreadable-lost unreadable-crash changed deleted open ask slow long format last nothing settings pdf host crash restore tabs split untitled position folder frame empty)
work=$(mktemp -d /tmp/kiri-session-XXXX)
prefix=se.hellsoft.kiri.sessiontest

# One launch: <case> <phase> [argument …]. It must end by itself.
launch() {
  local name=$1 phase=$2 waited=0
  shift 2
  local copy="$work/$name/KiriTest-$name.app" log="$work/$name/$phase.log"
  "$copy/Contents/MacOS/Kiri" "$@" -KiriRelaunchTest "$phase" -KiriSessionFolder "$work/$name/files" > "$log" 2>&1 &
  local pid=$!
  while kill -0 $pid 2>/dev/null && [ $waited -lt 1500 ]; do
    # The test is ready for the quit that macOS sends.
    if [ -e "$work/$name/files/ready" ]; then
      rm "$work/$name/files/ready"
      osascript -e "tell application id \"$prefix.$name\" to quit" >> "$log" 2>&1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 $pid 2>/dev/null; then echo "SELFTEST FAIL $phase did not end in 150 s" >> "$log"; kill -9 $pid; fi
  local status=0
  { wait $pid || status=$?; } 2>/dev/null
  # (The crash tests kill themselves.)
  case $phase in *crash) [ $status = 137 ] || echo "SELFTEST FAIL $phase was not killed" >> "$log" ;;
    *) [ $status = 0 ] || echo "SELFTEST FAIL $phase ended with status $status" >> "$log"
      grep -q 'SELFTEST DONE' "$log" || echo "SELFTEST FAIL $phase was not done" >> "$log" ;;
  esac
  grep -E '^SELFTEST (PASS|FAIL)|Fatal error' "$log" | sed "s/^SELFTEST/$name:/"
}

text() { for i in $(seq 1 "$2"); do echo "line $i"; done > "$1"; }

run() {
  local name=$1 files="$work/$1/files" copy="$work/$1/KiriTest-$1.app"
  mkdir -p "$files"
  cp -Rc "$app" "$copy"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $prefix.$name" -c "Set :CFBundleName KiriTest-$name" \
    -c "Set :CFBundleDisplayName KiriTest-$name" -c "Delete :CFBundleURLTypes" -c "Delete :NSServices" "$copy/Contents/Info.plist" 2>/dev/null
  codesign --force --deep -s - "$copy" 2>/dev/null
  cd "$files" || return
  printf 'one\n' > crash.swift; printf 'two\n' > second.txt; printf 'three\n' > third.md
  local three=("$files/crash.swift" "$files/second.txt" "$files/third.md")
  case $name in
    keep | event | ask | slow | long | format | nothing) launch "$name" "session-$name-quit"; launch "$name" "session-$name-check" ;;
    # (A test launch has no last file but the one that it is given.)
    last) launch "$name" session-last-quit; launch "$name" session-last-check -KiriLastOpened "{ file = \"$files/one.txt\"; }" ;;
    direct) launch "$name" session-direct-quit; launch "$name" session-direct-check ;;
    lost)
      # AppKit records no windows: as when macOS has lost them. And the list
      # has a file that another app keeps in the same folder.
      launch "$name" session-lost-quit -NSQuitAlwaysKeepsWindows NO
      local other="$HOME/Library/Autosave Information/KiriTest-another-app-$$.txt"
      echo "another app" > "$other"
      defaults write "$prefix.$name" KiriKeptCopies -array-add "{ copy = \"$other\"; }"
      launch "$name" session-lost-check
      [ "$(cat "$other" 2>/dev/null)" = "another app" ] || echo "$name: FAIL the file of another app is gone"
      rm -f "$other"
      ;;
    unreadable | unreadable-lost | unreadable-crash)
      # With the windows that macOS recorded, without, and after a crash.
      local windows=() first=quit
      [ "$name" != unreadable-lost ] || windows=(-NSQuitAlwaysKeepsWindows NO)
      [ "$name" != unreadable-crash ] || first=crash
      launch "$name" session-unreadable-$first ${windows[@]+"${windows[@]}"}
      launch "$name" session-unreadable-check ${windows[@]+"${windows[@]}"}
      launch "$name" session-unreadable-check ${windows[@]+"${windows[@]}"} -KiriSessionReadable YES
      launch "$name" session-unreadable-end
      ;;
    changed)
      launch "$name" session-files-quit
      sleep 1
      echo "changed outside" > one.txt; echo "changed outside" > two.txt
      launch "$name" session-changed-check
      ;;
    deleted) launch "$name" session-files-quit; rm one.txt two.txt; launch "$name" session-deleted-check ;;
    open) launch "$name" session-files-quit; echo four > four.txt; launch "$name" session-open-check "$files/four.txt" ;;
    settings) launch "$name" session-settings ;;
    pdf) if make_pdf "$files/marks.pdf"; then launch "$name" pdf-quit "$files/marks.pdf"; launch "$name" pdf-recover; fi ;;
    host)
      local host="$work/host/sshd"
      "$here/test-sshd.sh" start "$host" > /dev/null || { echo "$name: FAIL no test host"; return; }
      touch "$host/sudo-free"
      echo plain > "$host/files/plain.txt"; echo other > "$host/files/other.txt"
      chmod 700 "$host/secret"; echo secret > "$host/secret/secret.txt"; chmod 000 "$host/secret"
      launch "$name" session-host-quit -KiriRemoteFolder "$host"
      launch "$name" session-host-check -KiriRemoteFolder "$host"
      "$here/test-sshd.sh" stop "$host"
      ;;
    crash) launch "$name" crash "$files/crash.swift"; launch "$name" recover ;;
    restore) launch "$name" restore-quit "$files/crash.swift"; launch "$name" restore-check ;;
    tabs | split | untitled) launch "$name" "$name-quit" "${three[@]}"; launch "$name" "$name-check" ;;
    position)
      for file in "${three[@]}"; do text "$file" 500; done
      launch "$name" position-quit "${three[@]}"; launch "$name" position-check
      ;;
    folder) launch "$name" folder-quit; launch "$name" folder-check ;;
    frame) launch "$name" frame-set; launch "$name" frame-check ;;
    empty) launch "$name" empty-check ;;
    *) echo "$name: FAIL there is no such case" ;;
  esac
  # macOS keeps the windows of the copy where the script can't delete them:
  # a quit that keeps nothing does.
  "$copy/Contents/MacOS/Kiri" -NSQuitAlwaysKeepsWindows NO -KiriLaunchTiming YES > /dev/null 2>&1 &
  local pid=$! waited=0
  while kill -0 $pid 2>/dev/null && [ $waited -lt 50 ]; do sleep 0.1; waited=$((waited + 1)); done
  { kill -9 $pid && wait $pid; } 2>/dev/null
}

# A page with the word that the PDF test marks.
make_pdf() {
  printf 'An apple a day.\n' > "$1.txt"
  /usr/sbin/cupsfilter -m application/pdf "$1.txt" > "$1" 2>/dev/null && rm "$1.txt" && [ -s "$1" ] || { echo "pdf: FAIL no PDF could be made"; return 1; }
}

clean() {
  local register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  for copy in "$work"/*/KiriTest-*.app; do
    [ -d "$copy" ] || continue
    local name=${copy##*/KiriTest-}
    name=${name%.app}
    "$register" -u "$copy" 2>/dev/null
    defaults delete "$prefix.$name" 2>/dev/null
    rm -rf "$HOME/Library/Caches/$prefix.${name:?}" "$HOME/Library/HTTPStorages/$prefix.${name:?}" \
      "$HOME/Library/Preferences/$prefix.${name:?}.plist"
  done
  [ -n "${KEEP:-}" ] && echo "Logs: $work" || rm -rf "${work:?}"
}
trap clean EXIT

cases=("$@")
[ ${#cases[@]} -gt 0 ] || cases=("${all[@]}")
for name in "${cases[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-4}" ]; do sleep 0.2; done
  run "$name" > "$work/$name.txt" 2>&1 &
done
wait
cat "$work"/*.txt
passed=$(cat "$work"/*.txt | grep -c ': PASS')
failed=$(cat "$work"/*.txt | grep -cE ': FAIL|Fatal error')
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
