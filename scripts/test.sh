#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${1:-$PWD/.build/verification}"
# Fixture paths and live tests are explicitly opt-in, never inherited.
for var in $(compgen -e); do
  case "$var" in STUDIO_*|ACE_SMOKE) unset "$var";; esac
done
swift test -c release --package-path Packages/lyricsplice --scratch-path "$scratch/core"
if [[ -d Packages/kyuob-audio ]]; then
  swift test -c release --package-path Packages/kyuob-audio --scratch-path "$scratch/audio"
fi
swift test -c release --scratch-path "$scratch/app"
