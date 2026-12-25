#!/bin/sh
# Makes the press kit of the website: the full-size pictures that
# site/press.html links to, and one zip with all of them.
#
#   scripts/promo/press-kit.sh [folder]      default: site/press
#
# All files come from the repository, so git does not keep a second copy.
# pages.yml runs this before it publishes the site. Needs zip.
set -eu

cd "$(dirname "$0")/../.."
OUT=${1:-site/press}
KIT="$OUT/kiri-press-kit"

rm -rf "$KIT" "$OUT/kiri-press-kit.zip"
mkdir -p "$KIT/screenshots" "$KIT/icon" "$KIT/graphics"

for name in hero-light hero-dark pdf csv remote office blame changes markdown palette; do
    cp "docs/promo/shots/$name.png" "$KIT/screenshots/kiri-$name.png"
done
cp "App/Kiri/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png" "$KIT/icon/kiri-icon-1024.png"
for name in hero light-dark themes social; do
    cp "docs/promo/$name.png" "$KIT/graphics/kiri-$name.png"
done
cp docs/promo/press-facts.txt "$KIT/facts.txt"

(cd "$OUT" && zip -qr kiri-press-kit.zip kiri-press-kit)
echo "wrote $OUT/kiri-press-kit.zip"
