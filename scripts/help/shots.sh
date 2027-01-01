#!/bin/bash
# Makes the pictures of the help articles (docs/help/images/<article>.webp)
# from the Debug build of the app and from made-up files.
#
#   scripts/help/shots.sh [-a <Kiri.app>] [article …]
#
# Without an article it makes all of them, three at a time (about 3 minutes).
# Build the app first: Debug, because the flags of App/Kiri/HelpShots.swift are
# not in a release. The default is App/build/Build/Products/Debug/Kiri.app.
# Needs cwebp and magick (brew install webp imagemagick), and an unlocked screen.
#
# Each picture is one launch in the background. A launch saves no preference:
# its arguments hide the saved ones (theme, text size, sidebar width, keys).
# The files, the names, the git history and the ssh server are made up. They
# are in a temporary folder, which goes at the end (-k keeps it).
set -euo pipefail
cd "$(dirname "$0")/../.."
repo=$(pwd)
app=$repo/App/build/Build/Products/Debug/Kiri.app
keep=no
while getopts a:k option; do
  case $option in
    a) app=$OPTARG ;;
    k) keep=yes ;;
    *) exit 2 ;;
  esac
done
shift $((OPTIND - 1))
out=$repo/docs/help/images
[ -x "$app/Contents/MacOS/Kiri" ] || { echo "There is no $app. Build it first." >&2; exit 1; }
for tool in cwebp magick; do command -v $tool > /dev/null || { echo "Install $tool first." >&2; exit 1; }; done

work=$(mktemp -d /tmp/kiri-help-XXXX)
work=$(cd "$work" && pwd -P)
png=$work/png
sshd=
finish() {
  if [ -n "$sshd" ]; then "$repo/scripts/test-sshd.sh" stop "$sshd"; fi
  if [ $keep = yes ]; then echo "Kept $work"; else rm -rf "$work"; fi
}
trap finish EXIT
mkdir -p "$out" "$png"

# MARK: The files

files() {
  mkdir -p "$work/files" "$work/garden/Sources" "$work/garden/Tests" "$work/garden/data" "$work/garden/notes"
  cd "$work/garden"
  cat > README.md <<'END'
# Bee garden

A small app that counts the bees in a garden.

- [x] Count the bees
- [x] Show the weather
- [ ] Plan the harvest

## Start

```sh
swift run garden --hives 3
```

> Bees fly when it is warmer than 10 °C.
END
  cat > Package.swift <<'END'
// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "garden",
    targets: [.executableTarget(name: "garden", path: "Sources")]
)
END
  cat > Sources/Bee.swift <<'END'
struct Bee {
    let name: String
    var nectar = 0.0
}
END
  cat > Sources/Flower.swift <<'END'
/// A flower that bees visit.
enum Flower: String, CaseIterable {
    case clover, heather, lavender, sunflower
}
END
  cat > Sources/Hive.swift <<'END'
import Foundation

/// A hive, with its bees and its honey.
struct Hive {
    let name: String
    var bees: [Bee] = []
    var honey = 0.0

    /// Bees fly only when it is warm.
    func canFly(at degrees: Double) -> Bool {
        degrees > 10
    }

    /// One bee brings its nectar home.
    mutating func welcome(_ bee: Bee) {
        honey += bee.nectar * 0.3
        bees.append(bee)
    }

    /// Takes honey, but leaves enough for the winter.
    mutating func harvest(_ kilos: Double) -> Double {
        let spare = max(honey - 15, 0)
        let taken = min(kilos, spare)
        honey -= taken
        return taken
    }
}

/// All hives of the garden.
final class Garden {
    private(set) var hives: [Hive] = []

    func add(_ name: String) {
        hives.append(Hive(name: name))
    }

    var honey: Double {
        hives.reduce(0) { $0 + $1.honey }
    }

    /// The hive with the most honey.
    var best: Hive? {
        hives.max { $0.honey < $1.honey }
    }
}

let garden = Garden()
garden.add("Sunny side")
garden.add("Under the oak")
print("Honey: \(garden.honey) kg")
END
  cat > Tests/HiveTests.swift <<'END'
import Testing
@testable import garden

@Test func beesStayHomeWhenItIsCold() {
    #expect(!Hive(name: "Oak").canFly(at: 4))
}
END
  printf 'Plant more clover\nPaint the new hive\nOrder jars\n' > notes/todo.txt
  cat > data/harvest.csv <<'END'
Hive,Flower,Kilos,Jars,Date
Sunny side,Clover,18.5,37,2026-06-14
Under the oak,Heather,12.0,24,2026-08-30
River bank,Lavender,9.5,19,2026-07-12
Sunny side,Sunflower,21.0,42,2026-08-02
Old orchard,Clover,14.5,29,2026-06-21
River bank,Clover,11.0,22,2026-06-28
Under the oak,Clover,16.0,32,2026-06-15
Old orchard,Lavender,8.0,16,2026-07-19
Sunny side,Lavender,10.5,21,2026-07-10
River bank,Sunflower,17.5,35,2026-08-09
Old orchard,Heather,13.0,26,2026-09-04
Under the oak,Sunflower,19.0,38,2026-08-11
END

  cd "$work/files"
  printf 'cat /etc/hosts\n' > run.command
  {
    printf 'clover\nlavender\nheather\nsunflower\n'
  } > flowers.txt
  # Windows Latin 1 with CRLF.
  { printf 'Name;City;Jars\r\n'
    for i in 1 2 3 4 5 6; do printf 'Bj\366rn;K\366ln;%d\r\nZo\353;Z\374rich;%d\r\nJos\351;M\341laga;%d\r\n' $i $((i + 8)) $((i * 3)); done; } > customers.txt
  for i in $(seq 1 1400); do
    case $((i % 9)) in
      0) printf '2026-06-14 09:%02d:%02d WARN  hive-%d is %d degrees too warm\n' $((i / 60 % 60)) $((i % 60)) $((i % 4 + 1)) $((i % 5 + 1)) ;;
      4) printf '2026-06-14 09:%02d:%02d DEBUG reading sensor %d of 12\n' $((i / 60 % 60)) $((i % 60)) $((i % 12 + 1)) ;;
      *) printf '2026-06-14 09:%02d:%02d INFO  bee %d came home with %d mg of pollen\n' $((i / 60 % 60)) $((i % 60)) "$i" $((i % 7 + 8)) ;;
    esac
  done > hives.log
  head -40 hives.log > sensor.log
  cat > diagram.md <<'END'
# From flower to jar

```mermaid
flowchart LR
  Flower --> Bee --> Hive
  Hive --> Honey{Enough honey?}
  Honey -- Yes --> Jar
  Honey -- No --> Bee
```

| Month | Flower | Honey |
|---|---|---|
| June | Clover | Light |
| August | Heather | Dark |
END
  cat > trip.md <<'END'
# A trip to the lavender fields

![The map of the trip](https://pictures.example/map.png)

We start at the river and walk up the hill. The hives are behind the old barn.

- Bring water and a hat.
- Do not stand in front of a hive.
END
  cat > "Harvest day.eml" <<'END'
From: Bea Keeper <bea@garden.example>
To: Sol Flower <sol@garden.example>
Subject: Harvest day on Saturday
Date: Tue, 9 Jun 2026 09:30:00 +0000
MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="comb"

--comb
Content-Type: text/html; charset=utf-8

<p>Hi Sol,</p>
<p>The clover honey is ready. We meet on <b>Saturday at 10</b> at the hives on the sunny side.</p>
<ul><li>I bring the jars.</li><li>Can you bring the labels?</li></ul>
<p>See you there,<br>Bea</p>
--comb
Content-Type: text/plain; name="jars.txt"
Content-Disposition: attachment; filename="jars.txt"

48 jars
--comb--
END
  cat > letter.html <<'END'
<html><body style="font-family: Georgia; font-size: 13pt">
<h1 style="font-size: 24pt">Garden report</h1>
<p>This summer was good for the bees. The four hives made more honey than last year.</p>
<h2 style="font-size: 16pt">Harvest</h2>
<ul><li>Sunny side: 50 kg</li><li>Under the oak: 47 kg</li><li>River bank: 38 kg</li></ul>
<p>Next year we plant more clover near the river.</p>
</body></html>
END
  textutil -convert docx letter.html -output "Garden report.docx"
  swift "$repo/scripts/help/samples.swift" "$work/files"
  (cd "$work" && cp files/Meadow.png garden/data/ && zip -qr files/garden.zip garden && rm garden/data/Meadow.png)
  cp "$repo/KiriKit/Sources/KiriKit/Fonts/Nunito-700.ttf" Nunito-Bold.ttf
  cat > hive.c <<'END'
#include <stdio.h>
#include <string.h>
int bee_count = 40000;
double honey_kilos = 18.5;
static int is_warm(int degrees) { return degrees > 10; }
int hive_can_fly(int degrees) { return is_warm(degrees); }
double hive_harvest(double kilos) { double spare = honey_kilos - 15; return kilos < spare ? kilos : spare; }
void hive_welcome(const char *name) { printf("%s is home\n", name); bee_count += (int)strlen(name) > 0; }
int garden_open(void) { return puts("The garden is open"); }
void garden_close(void) { puts("Good night"); }
int main(void) { garden_open(); hive_welcome("Maja"); if (hive_can_fly(18)) printf("%.1f kg\n", hive_harvest(2)); garden_close(); return 0; }
END
  cc -arch arm64 -mmacosx-version-min=26.0 -o garden-app hive.c
  { printf 'HIVE\001\000\000\002'; printf 'Sunny side\000\000Under the oak\000\000\000River bank\000\000'
    for i in $(seq 0 700); do printf "\\$(printf %03o $(((i * 37 + i / 7) % 256)))"; done; } > sensor.dat
  cd "$repo"
}

# The garden as a repository: two people, fixed dates, no settings of the user.
repository() {
  mkdir -p "$work/git"
  cp -R "$work/garden" "$work/git/garden"
  cd "$work/git/garden"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  commit() { # name, date, message
    local mail
    mail=$(echo "${1%% *}" | tr '[:upper:]' '[:lower:]')@garden
    git add -A
    GIT_AUTHOR_NAME=$1 GIT_AUTHOR_EMAIL=$mail GIT_AUTHOR_DATE=$2 \
      GIT_COMMITTER_NAME=$1 GIT_COMMITTER_EMAIL=$mail GIT_COMMITTER_DATE=$2 git commit -qm "$3"
  }
  git init -q -b main
  cp Sources/Hive.swift "$work/Hive.swift"
  sed -e 's/degrees > 10/degrees > 0/' -e '/Bees fly only/d' -e '/One bee brings/d' -e 's/honey - 15/honey/' "$work/Hive.swift" > Sources/Hive.swift
  commit 'Bea Keeper' '2026-03-02T09:00:00Z' 'Add the hives'
  sed -e 's/degrees > 10/degrees > 0/' "$work/Hive.swift" > Sources/Hive.swift
  commit 'Sol Flower' '2026-04-18T15:20:00Z' 'Leave honey for the winter'
  cp "$work/Hive.swift" Sources/Hive.swift
  commit 'Bea Keeper' '2026-05-06T08:10:00Z' 'Bees stay at home when it is cold'
  git switch -qc summer-honey
  # What is not committed: changed, added and deleted lines, a new file and one that git does not know.
  sed -e 's/bee.nectar \* 0.3/bee.nectar * 0.25/' -e '/^import Foundation/d' \
    -e 's/^        bees.append(bee)/        bees.append(bee)\n        print("\\(bee.name) is home")/' "$work/Hive.swift" > Sources/Hive.swift
  printf '/// The weather in the garden.\nstruct Weather {\n    var degrees = 18.0\n}\n' > Sources/Weather.swift
  git add Sources/Weather.swift
  printf 'Try lavender near the river\n' > notes/ideas.txt
  cd "$repo"
}

# The private ssh server of the tests.
server() {
  sshd=$work/ssh
  local port
  port=$("$repo/scripts/test-sshd.sh" start "$sshd")
  # Hosts with names for a picture, all of them this one server.
  cat > "$sshd/ssh_config" <<END
Host garden hive weather-station
  HostName 127.0.0.1
  Port $port
  User $(id -un)
  IdentityFile "$sshd/key"
Host *
  IdentitiesOnly yes
  IdentityAgent none
  UserKnownHostsFile "$sshd/known_hosts"
  GlobalKnownHostsFile /dev/null
END
}

# MARK: One picture

# run <article> <seconds> <part to keep, or -> [file or flag …]
run() {
  local article=$1 seconds=$2 cut=$3 pid waited=0
  shift 3
  local more=() argument
  for argument in "$@"; do
    case $argument in /*) [ -e "$argument" ] || { echo "FAIL $article: no $argument"; return 1; } ;; esac
  done
  if [ "$cut" != - ]; then more=(-KiriHelpShotCut "$cut"); fi
  TZ=UTC "$app/Contents/MacOS/Kiri" "$@" ${more[@]+"${more[@]}"} \
    -KiriHelpShots "$png" -KiriHelpShot "$article" -KiriHelpShotWait "$seconds" \
    -ApplePersistenceIgnoreState YES -SUEnableAutomaticChecks NO -SUAutomaticallyUpdate NO \
    -theme light -colorTheme "${theme:-honey}" -textScale 1 -motion full -wrapLines YES -lineNumbers YES -sidebarWidth 210 \
    -previewExternalContent ask -keyboardShortcuts '{}' -AppleLanguages '(en)' -AppleLocale en_US \
    > "$work/$article.log" 2>&1 &
  pid=$!
  while kill -0 $pid 2> /dev/null && [ $waited -lt 80 ]; do sleep 0.5; waited=$((waited + 1)); done
  if kill -0 $pid 2> /dev/null; then kill $pid; fi
  wait $pid 2> /dev/null || true
  grep '^HELPSHOT info' "$work/$article.log" || true
  grep -q "^HELPSHOT made" "$work/$article.log" || { echo "FAIL $article (see -k, $work/$article.log)"; return 1; }
}

# webp <article> [quality]: sRGB, no metadata, 80 KB at most.
webp() {
  local quality=86 bytes
  while :; do
    cwebp -quiet -preset text -metadata none -sharp_yuv -m 6 -q $quality "$png/$1.png" -o "$out/$1.webp"
    bytes=$(stat -f %z "$out/$1.webp")
    if [ "$bytes" -le 80000 ] || [ $quality -le 40 ]; then break; fi
    quality=$((quality - 6))
  done
  echo "$1: $((bytes / 1000)) KB (quality $quality)"
}

garden=$work/garden files=$work/files code=$work/garden/Sources
git=$work/git/garden

picture() {
  local a=$1
  case $a in
    start) run $a 3 - ;;
    palette) run $a 4 - "$code/Hive.swift" -KiriPalette tc ;;
    default-app) run $a 4 '0 1178 620 236' -KiriShowSettings YES -KiriSettingsScreenHeight 2400 ;;
    save) run $a 4 '0 0 720 200' "$garden/README.md" ;;
    encoding) run $a 3 '0 -200 720 200' "$files/customers.txt" -KiriStatusShow encoding:hover ;;
    large-files) run $a 4 - "$garden/data/harvest.csv" ;;
    logs) run $a 5 - -KiriHelpShotSize 720x360 "$files/flowers.txt" -KiriHelpShotLog "$files/hives.log" ;;
    tabs) run $a 4 '0 0 720 200' "$garden/README.md" "$code/Bee.swift" "$code/Flower.swift" "$code/Hive.swift" ;;
    split) run $a 7 - "$code/Hive.swift" -KiriSplitWith "$garden/Tests/HiveTests.swift" ;;
    status-bar) run $a 3 '0 -200 720 200' "$code/Hive.swift" ;;
    folder) run $a 5 - -KiriOpenFolder "$garden" -KiriOpenFolderFiles "$garden/README.md" ;;
    preview-tab) run $a 6 '0 0 720 240' -KiriOpenFolder "$garden" -KiriOpenFolderFiles "$garden/README.md" -KiriSidebarClick "$garden/Package.swift" ;;
    find-file) run $a 6 - -KiriOpenFolder "$garden" -KiriOpenFolderFiles "$garden/README.md" -KiriSidebarFind hive ;;
    find) run $a 4 '0 0 720 330' "$code/Hive.swift" -KiriFind honey -KiriFindReplace nectar ;;
    regex) run $a 4 '0 0 720 330' "$files/sensor.log" -KiriFind '\d+ mg' -KiriFindRegex YES ;;
    go-to-line) run $a 4 - "$code/Hive.swift" -KiriGoToLine 42 ;;
    multi-caret) run $a 4 '0 0 720 240' "$files/flowers.txt" -KiriForceCaret YES -KiriCaretAt 0 -KiriCaretsBelow 3 ;;
    select-more) run $a 4 '0 0 720 440' "$code/Hive.swift" ;;
    ask-ai) run $a 4 '0 0 720 330' "$garden/README.md" ;;
    indent) run $a 3 '0 -200 720 200' "$code/Hive.swift" -KiriStatusShow indent:hover ;;
    language) run $a 4 - "$code/Hive.swift" ;;
    git-changes) run $a 5 - "$git/Sources/Hive.swift" ;;
    git-revert) run $a 6 - -KiriHelpShotSize 720x540 "$git/Sources/Hive.swift" -KiriChangesPeek 15 ;;
    git-sidebar) run $a 5 - -KiriOpenFolder "$git" -KiriOpenFolderFiles "$git/Sources/Hive.swift" ;;
    git-blame) run $a 6 - "$git/Sources/Hive.swift" -KiriBlameShow YES -KiriBlameCard 4 ;;
    git-branch) run $a 4 '0 0 820 200' -KiriHelpShotSize 820x460 "$git/Sources/Bee.swift" ;;
    remote-open) run $a 6 - "$files/flowers.txt" -KiriRemoteFolder "$sshd" ;;
    remote-login) run $a 6 - "$files/flowers.txt" -KiriRemoteFolder "$sshd" -KiriHelpShotLog "$files/hives.log" -KiriRemoteSSH "$sshd/fake-ssh" ;;
    remote-logs) run $a 8 - -KiriHelpShotSize 720x360 "$files/flowers.txt" -KiriRemoteFolder "$sshd" -KiriHelpShotLog "$files/hives.log" ;;
    markdown) run $a 8 - "$garden/README.md" -KiriSplitPreviewShow YES ;;
    markdown-more) run $a 7 - "$files/diagram.md" -KiriMarkdownPreview YES ;;
    blocked-images) run $a 6 - "$files/trip.md" -KiriMarkdownPreview YES ;;
    csv) run $a 5 - "$garden/data/harvest.csv" -KiriTablePreview YES -KiriWindowSize 720x460 ;;
    csv-filter) run $a 6 - "$garden/data/harvest.csv" -KiriTablePreview YES -KiriWindowSize 720x460 -KiriTablePanel 2 ;;
    mail-calendar) run $a 6 - -KiriHelpShotSize 720x540 "$files/Harvest day.eml" -KiriMarkdownPreview YES ;;
    media) run $a 4 - "$files/Meadow.png" ;;
    archives) run $a 4 - "$files/garden.zip" ;;
    office) run $a 7 - "$files/Garden report.docx" ;;
    pdf-read) run $a 5 - "$files/Honey guide.pdf" ;;
    pdf-mark) run $a 5 - "$files/Honey guide.pdf" -KiriPDFMark 'highlight yellow nectar of flowers;underline blue one twelfth of a teaspoon;highlight green light and mild' -KiriPDFBar YES ;;
    pdf-notes)
      # A ring around the last word of the title.
      local ring
      ring=$(awk 'BEGIN { for (t = 0; t <= 6.6; t += 0.2) printf "%d,%d ", 338 + (50 + t) * cos(t + 2), 760 + (20 + t / 2) * sin(t + 2) }')
      run $a 6 - "$files/Honey guide.pdf" -KiriPDFBar YES -KiriPDFDraw "blue medium $ring" -KiriPDFWrite 'note yellow 548 700 Ask Sol about the heather honey.'
      ;;
    pdf-locked) run $a 5 - "$files/Printed guide.pdf" -KiriPDFBar YES ;;
    hex) run $a 4 - -KiriHelpShotSize 720x360 "$files/sensor.dat" -KiriHexSelect 8:18 ;;
    programs) run $a 5 - "$files/garden-app" ;;
    fonts-certs) run $a 5 - "$files/Nunito-Bold.ttf" ;;
    theme)
      local sheet=()
      for theme in honey matcha sakura tide lavender graphite; do
        run theme-$theme 3 '0 0 720 300' "$code/Hive.swift"
        sheet+=(-label "$(echo "${theme:0:1}" | tr '[:lower:]' '[:upper:]')${theme:1}" "$png/theme-$theme.png")
      done
      theme=honey
      magick montage -font "$files/Nunito-Bold.ttf" -pointsize 30 -fill '#3B2A2F' "${sheet[@]}" -tile 2x3 -geometry 720x+16+16 -background '#F5EEE1' "$png/theme.png"
      ;;
    text-size) run $a 4 '0 370 620 176' -KiriShowSettings YES -KiriSettingsScreenHeight 2400 ;;
    shortcuts) run $a 4 '0 0 620 480' -KiriShowSettings YES -KiriSettingsPane shortcuts ;;
    privacy) run $a 4 '0 1594 620 148' -KiriShowSettings YES -KiriSettingsScreenHeight 2400 ;;
    feedback) run $a 5 - "$files/flowers.txt" -KiriShowFeedback general -KiriFeedbackText 'I would like to sort the lines of a file.' ;;
    *) echo "No picture for $a" >&2; return 1 ;;
  esac
  [ -f "$png/$a.png" ] && webp "$a"
}

all="start palette default-app save encoding large-files logs tabs split status-bar folder preview-tab find-file find regex go-to-line
multi-caret select-more ask-ai indent language git-changes git-revert git-sidebar git-blame git-branch remote-open remote-login remote-logs markdown markdown-more
blocked-images csv csv-filter mail-calendar media archives office pdf-read pdf-mark pdf-notes pdf-locked hex programs fonts-certs theme
text-size shortcuts privacy feedback"
if [ $# -eq 0 ]; then set -- $all; fi
files
case " $* " in *" git-"*) repository ;; esac
case " $* " in *" remote-"*) server ;; esac

# Three at a time: a covered window is drawn too.
worker() { # number, articles
  local me=$1 i=0 article
  shift
  for article in "$@"; do
    if [ $((i % 3)) = "$me" ]; then picture "$article" || echo "$article" >> "$work/failed"; fi
    i=$((i + 1))
  done
}
worker 0 "$@" & worker 1 "$@" & worker 2 "$@" &
wait
failed=""
if [ -f "$work/failed" ]; then failed=$(tr '\n' ' ' < "$work/failed"); fi
du -sh "$out" | cut -f1
if [ -n "$failed" ]; then echo "Not made: $failed" >&2; exit 1; fi
