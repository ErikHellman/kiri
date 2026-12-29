#!/bin/sh
# Removes the old copies of Kiri that macOS lists in Finder's Open With menu.
# Each build of Kiri registers itself with macOS, mostly as version 0.1.0.
#
#   scripts/clean-open-with.sh            list the copies, ask, then clean up
#   scripts/clean-open-with.sh --dry-run  only list the copies
#   scripts/clean-open-with.sh --yes      clean up without the question
#
# For each copy, it removes the entry and moves the app to the Trash. A copy
# that is running is skipped. A copy that it cannot move (say, on a mounted
# disk image) loses only its entry. Then it restarts Finder.
#
# It never changes /Applications/Kiri.app, and it stops if that app is not
# there. It finds the copies by Kiri's bundle identifier, so other apps with
# the name Kiri stay as they are.
#
# KIRI_BUNDLE_ID, KIRI_INSTALLED and LSREGISTER are for the test
# (scripts/tests/clean-open-with-test.sh).
set -eu

BUNDLE_ID=${KIRI_BUNDLE_ID:-se.hellsoft.kiri}
INSTALLED=${KIRI_INSTALLED:-/Applications/Kiri.app}
LSREGISTER=${LSREGISTER:-/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister}

DRY_RUN=
YES=
for argument in "$@"; do
    case "$argument" in
    --dry-run | -n) DRY_RUN=1 ;;
    --yes | -y) YES=1 ;;
    --help | -h) sed -n '2,/^set -eu$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
    *) echo "unknown option: $argument (see --help)" >&2; exit 2 ;;
    esac
done

if [ ! -d "$INSTALLED" ]; then
    echo "$INSTALLED is not there. Install Kiri first. Nothing was changed." >&2
    exit 1
fi

# The path of each copy that macOS knows, one on each line.
registered() {
    osascript -l JavaScript - "$BUNDLE_ID" <<'JXA'
ObjC.import("AppKit");
function run(argv) {
    const urls = $.NSWorkspace.sharedWorkspace.URLsForApplicationsWithBundleIdentifier(argv[0]);
    return ObjC.unwrap(urls).map(url => ObjC.unwrap(url.path)).join("\n");
}
JXA
}

# True for the installed app under any name: its path, a link to it, a path
# in it, or a path in another letter case.
is_installed() {
    case "$1/" in
    "$INSTALLED"/* | /Applications/Kiri.app/*) return 0 ;;
    esac
    [ "$1" -ef "$INSTALLED" ] || [ "$1" -ef /Applications/Kiri.app ]
}

is_running() {
    # The whole path of each program. pgrep would read the path as a pattern.
    # shellcheck disable=SC2009
    ps -axo comm= | grep -qF -- "$1/Contents/MacOS/"
}

version() {
    plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist" 2>/dev/null || echo "unknown version"
}

all=$(registered)
copies=$(printf '%s\n' "$all" | while IFS= read -r app; do
    [ -n "$app" ] || continue
    is_installed "$app" || printf '%s\n' "$app"
done)

echo "Keeps:   $INSTALLED ($(version "$INSTALLED"))"
if [ -z "$copies" ]; then
    echo "macOS knows no other copy of Kiri."
    exit 0
fi
printf '%s\n' "$copies" | while IFS= read -r app; do
    echo "Removes: $app ($(version "$app"))"
done
[ -z "$DRY_RUN" ] || exit 0

if [ -z "$YES" ]; then
    printf 'Move these copies to the Trash and restart Finder? [y/N] '
    answer=
    read -r answer || true
    case "$answer" in
    y | Y | yes) ;;
    *) echo "Nothing was changed."; exit 0 ;;
    esac
fi

printf '%s\n' "$copies" | while IFS= read -r app; do
    # The copies can be minutes old by now, so look again.
    if is_installed "$app"; then
        echo "Kept:    $app"
    elif is_running "$app"; then
        echo "Skipped: $app is running. Quit it and run this again."
    else
        "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
        if [ ! -e "$app" ]; then
            echo "Removed: $app (the app was gone already)"
        elif trash "$app" 2>/dev/null; then
            echo "Removed: $app"
        else
            echo "Removed: $app (only the entry: the app cannot go to the Trash)"
        fi
    fi
done

# The installed app keeps its entry. If macOS lost it anyway, add it again.
registered | grep -qxF -- "$INSTALLED" || "$LSREGISTER" -f "$INSTALLED"
# The Services menu (Open in Kiri) has a list of its own.
/System/Library/CoreServices/pbs -update 2>/dev/null || true
killall Finder 2>/dev/null || true

left=$(registered | while IFS= read -r app; do
    [ -n "$app" ] || continue
    is_installed "$app" || printf '%s\n' "$app"
done)
if [ -n "$left" ]; then
    echo "macOS still knows these copies:"
    printf '%s\n' "$left" | sed 's/^/    /'
    exit 1
fi
echo "Done. macOS knows only $INSTALLED."
