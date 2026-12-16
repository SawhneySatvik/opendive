#!/bin/bash
# Export only the synthetic SwiftUI desktop. No screen capture, permissions or provider.
set -euo pipefail
cd "$(dirname "$0")/.."
command -v ffmpeg >/dev/null || { echo "ffmpeg with libx264 is required" >&2; exit 1; }
mkdir -p .build site/assets/films
workspace="$(mktemp -d "$PWD/.build/demo.XXXXXX")"
export OPENDIVE_HOME="$workspace/home"
mkdir -p "$OPENDIVE_HOME"
cat > "$OPENDIVE_HOME/settings.json" <<'JSON'
{"onboardingComplete":true,"privacy":{"localOnly":true},"providers":[{"id":"ollama","enabled":false}],"roles":{"semantic":null,"computerUse":null,"planner":null,"localVision":null}}
JSON
swift build --product OpenDiveApp
FILM_W=1440 FILM_H=900 .build/debug/OpenDiveApp --snapshot="$workspace/frames" --film
ffmpeg -loglevel error -f concat -safe 1 -i "$workspace/frames/frames.ffconcat" \
    -vf 'fps=30,scale=1440:900:flags=lanczos,format=yuv420p' -c:v libx264 -crf 19 -movflags +faststart "$workspace/practice.mp4"
ffmpeg -loglevel error -i "$workspace/practice.mp4" -filter_complex \
    'fps=8,scale=800:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=150[p];[b][p]paletteuse=dither=bayer:bayer_scale=3' \
    -loop 0 "$workspace/practice.gif"
ffmpeg -loglevel error -ss 8 -i "$workspace/practice.mp4" -frames:v 1 -q:v 2 "$workspace/poster.jpg"
cp "$workspace/practice.gif" site/assets/films/
cp "$workspace/practice.mp4" site/assets/films/practice-run.mp4
cp "$workspace/poster.jpg" site/assets/films/practice-run.jpg
echo "Updated the native practice GIF, video and poster. Synthetic source frames remain under $workspace."
