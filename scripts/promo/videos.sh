#!/bin/sh
# Makes the website's clips (site/assets/video) from the finished promo
# videos. The videos are not in the repository: they are large, and the
# folder that holds them also has their recordings and the tools that cut them.
#
#   scripts/promo/videos.sh [folder]            all clips
#   scripts/promo/videos.sh [folder] remote …   only these clips
#
# The folder (default ~/Movies/Kiri promo) has 16x9/kiri-<name>-16x9.mp4 and
# 9x16/kiri-<name>-9x16.mp4. Needs ffmpeg with libx264, and cwebp
# (brew install ffmpeg webp).
#
# For each clip:
#   <id>.mp4, <id>.webp            for computers and tablets: 1600 x 900 for a clip
#                                  as wide as the page, 1280 x 720 beside a text
#   <id>-tall.mp4, <id>-tall.webp  720 x 960, for phones: the caption and the
#                                  window of the vertical video, without its margins
# H.264, 30 fps, no sound. The end card is cut off, because the clips loop.
# The tour keeps its cards and has only the wide form.
set -eu

cd "$(dirname "$0")/../.."
OUT=$(pwd)/site/assets/video
SRC="$HOME/Movies/Kiri promo"
if [ $# -gt 0 ] && [ -d "$1" ]; then SRC=$1; shift; fi
END_CARD=2.4

# id, name of the video, width, start, end (- is the end card), time of the poster
CLIPS="
remote   remote-files        1600 0    -    8
log      more-than-text      1280 11   -    1.8
pictures more-than-text      1600 0    10.2 3
files    more-file-types     1600 0    -    3
office   office-documents    1600 0    -    3
csv      csv-tables          1600 0    -    8
pdf      pdf                 1600 0    -    8
programs programs-and-hex    1600 0    -    4
palette  command-palette     1280 0    -    3
blame    git-blame           1280 0    -    6
changes  git-changes         1280 0    -    9.5
markdown markdown            1280 0    -    5
multi    multi-line-editing  1280 0    -    6
branch   git-branch          1280 0    -    6.5
indent   indentation         1280 0    -    3
sync     scroll-sync         1280 0    -    6.8
bigedit  large-files         1280 0    -    5.6
help     help                1280 0    -    9
"

# encode <input> <start> <length> <filter> <crf> <output>
encode() {
    ffmpeg -nostdin -v error -y -ss "$2" -i "$1" -t "$3" -an -vf "$4" \
        -c:v libx264 -preset slow -crf "$5" -profile:v high -pix_fmt yuv420p \
        -threads 2 -movflags +faststart "$6"
}

# poster <clip> <time> <width> <output.webp>
poster() {
    ffmpeg -nostdin -v error -y -ss "$2" -i "$1" -frames:v 1 -vf "scale=$3:-2" "$4.png"
    cwebp -quiet -q 78 "$4.png" -o "$4"
    rm "$4.png"
}

clip() {
    id=$1 wide="$SRC/16x9/kiri-$2-16x9.mp4" tall="$SRC/9x16/kiri-$2-9x16.mp4" width=$3 start=$4 end=$5 at=$6
    if [ "$end" = - ]; then
        end=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$wide" | awk -v c=$END_CARD '{ print $1 - c }')
    fi
    length=$(awk -v a="$start" -v b="$end" 'BEGIN { print b - a }')
    encode "$wide" "$start" "$length" "fps=30,scale=$width:-2:flags=lanczos" 28 "$OUT/$id.mp4"
    encode "$tall" "$start" "$length" "fps=30,crop=1080:1440:0:205,scale=720:-2:flags=lanczos" 28 "$OUT/$id-tall.mp4"
    poster "$OUT/$id.mp4" "$at" 1200 "$OUT/$id.webp"
    poster "$OUT/$id-tall.mp4" "$at" 720 "$OUT/$id-tall.webp"
    echo "$id"
}

tour() {
    wide="$SRC/16x9/kiri-overview-16x9.mp4"
    encode "$wide" 0 999 "fps=30,scale=1280:-2:flags=lanczos" 28 "$OUT/tour.mp4"
    poster "$OUT/tour.mp4" 4 1200 "$OUT/tour.webp"
    cp "$SRC/kiri-overview.vtt" "$OUT/tour.vtt"
    echo tour
}

mkdir -p "$OUT"
running=0
while read -r id name width start end at; do
    [ -n "$id" ] || continue
    if [ $# -gt 0 ]; then case " $* " in *" $id "*) ;; *) continue ;; esac; fi
    clip "$id" "$name" "$width" "$start" "$end" "$at" &
    running=$((running + 1))
    if [ $((running % 4)) -eq 0 ]; then wait; fi
done <<EOF
$CLIPS
EOF
if [ $# -eq 0 ]; then tour & else case " $* " in *" tour "*) tour & ;; esac; fi
wait
du -sh "$OUT"
