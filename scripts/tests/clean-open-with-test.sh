#!/bin/sh
# Tests scripts/clean-open-with.sh with made-up apps in a temporary folder and
# stand-ins for the macOS commands, so it changes no real app. CI runs it
# (.github/workflows/ci.yml):
#
#   scripts/tests/clean-open-with-test.sh
set -eu

CLEAN="$(cd "$(dirname "$0")/.." && pwd)/clean-open-with.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"
mkdir bin

# The list of macOS is the file "entries". Each stand-in works on it.
stub() {
    { echo '#!/bin/sh'; echo "cd '$WORK'"; cat; } > "bin/$1"
    chmod +x "bin/$1"
}
stub osascript <<'STUB'
cat > /dev/null
cat entries
STUB
stub lsregister <<'STUB'
echo "$*" >> calls
[ "$1" != "-f" ] || echo "$2" >> entries
[ "$1" = "-u" ] || exit 0
grep -vxF -- "$2" entries > left || true
mv left entries
STUB
stub trash <<'STUB'
case "$1" in */disk/*) exit 1 ;; esac
mv "$1" trashed/
STUB
stub ps <<'STUB'
cat running
STUB
stub plutil <<'STUB'
echo 0.1.0
STUB
stub killall <<'STUB'
echo "killall $*" >> calls
STUB
export PATH="$WORK/bin:$PATH" LSREGISTER="$WORK/bin/lsregister"
export KIRI_INSTALLED="$WORK/Applications/Kiri.app"

failures=0
check() {
    what=$1
    shift
    if "$@"; then
        echo "ok   $what"
    else
        echo "FAIL $what: $(cat out.txt)"
        failures=$((failures + 1))
    fi
}
not() { ! "$@"; }
listed() { grep -qxF -- "$1" entries; }
said() { grep -qF -- "$1" out.txt; }

INSTALLED="$WORK/Applications/Kiri.app"
OLD="$WORK/build/old build/Kiri.app"
GONE="$WORK/gone/Kiri.app"
IMAGE="$WORK/disk/Kiri.app"
LINK="$WORK/link/Kiri.app"
INSIDE="$INSTALLED/Contents/Helper.app"
RUNNING="$WORK/debug/Kiri.app"
reset() {
    rm -rf Applications build gone disk link debug trashed calls running
    mkdir -p "$INSTALLED/Contents" "$INSIDE" "$OLD/Contents" "$IMAGE" "$RUNNING" link trashed
    echo keep > "$INSTALLED/Contents/file"
    ln -s "$INSTALLED" "$LINK"
    : > calls
    : > running
    printf '%s\n' "$OLD" "$INSTALLED" "$GONE" "$LINK" "$IMAGE" "$INSIDE" > entries
}
# The installed app has its files and its entry, and no command touched it.
untouched() {
    [ -f "$INSTALLED/Contents/file" ] && [ -d "$INSIDE" ] && listed "$INSTALLED" \
        && ! grep -qF -- "$INSTALLED" calls && ! grep -qF -- "$LINK" calls
}

reset
"$CLEAN" --dry-run > out.txt 2>&1
check "a dry run lists an old copy" said "Removes: $OLD"
check "a dry run changes nothing" [ ! -s calls -a -d "$OLD" ]

reset
echo n | "$CLEAN" > out.txt 2>&1
check "the answer no changes nothing" [ ! -s calls -a -d "$OLD" ]
"$CLEAN" < /dev/null > out.txt 2>&1
check "no answer changes nothing" [ ! -s calls -a -d "$OLD" ]

reset
echo y | "$CLEAN" > out.txt 2>&1 || true
check "an old copy goes to the Trash" [ ! -e "$OLD" -a -d trashed/Kiri.app ]
check "an old copy loses its entry" not listed "$OLD"
check "a copy that is gone loses its entry" not listed "$GONE"
check "a copy on a disk image loses only its entry" [ -d "$IMAGE" ]
check "the entry of the copy on a disk image" not listed "$IMAGE"
check "the installed app stays, also through a link" untouched
check "Finder restarts" grep -qx "killall Finder" calls
check "the end is clean" said "Done."

reset
echo "$RUNNING" >> entries
echo "$RUNNING/Contents/MacOS/Kiri" > running
if "$CLEAN" --yes > out.txt 2>&1; then status=0; else status=$?; fi
check "a copy that is running stays" [ -d "$RUNNING" -a "$status" = 1 ]
check "a copy that is running keeps its entry" listed "$RUNNING"

reset
echo "$INSTALLED" > entries
"$CLEAN" --yes > out.txt 2>&1
check "nothing to do" said "no other copy"
check "nothing to do changes nothing" [ ! -s calls ]

reset
printf '%s\n' "$OLD" > entries
"$CLEAN" --yes > out.txt 2>&1
check "an installed app without an entry gets one" listed "$INSTALLED"

reset
rm -rf "$INSTALLED"
if "$CLEAN" --yes > out.txt 2>&1; then status=0; else status=$?; fi
check "without the installed app it stops" [ "$status" = 1 -a ! -s calls -a -d "$OLD" ]

[ "$failures" = 0 ] || { echo "$failures failed"; exit 1; }
