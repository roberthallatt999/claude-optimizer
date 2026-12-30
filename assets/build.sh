#!/usr/bin/env bash
# build.sh — render hero.html to hero.png (README) and social-preview.png (GitHub's link preview).
# Needs Google Chrome on a Mac: the lettering uses the DIN fonts that come with macOS.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
chrome="${CHROME:-/Applications/Google Chrome.app/Contents/MacOS/Google Chrome}"

shot() { # <output> <width,height> <scale> <hash>
  "$chrome" --headless --disable-gpu --hide-scrollbars --force-device-scale-factor="$3" \
    --window-size="$2" --screenshot="$here/$1" "file://$here/hero.html$4" 2>/dev/null
}

shot hero.png 1280,560 2 ""
shot social-preview.png 1280,640 1 "#social"
