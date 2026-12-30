#!/usr/bin/env bash
# build.sh — render hero.html to hero.png (README) and social-preview.png (GitHub's link preview).
# Needs Google Chrome, and a connection for the Google Fonts it uses (Inter and Roboto Mono).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chrome="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"

shot() { # <output> <scale>
  "$chrome" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor="$2" \
    --window-size=1280,640 --virtual-time-budget=8000 --screenshot="$here/$1" "file://$here/hero.html" 2>/dev/null
}

shot hero.png 2
shot social-preview.png 1
