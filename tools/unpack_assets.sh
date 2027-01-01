#!/usr/bin/env bash
# Binary assets (fonts, launcher icons) travel as one base64 bundle so the
# repository can be pushed through text-only routes. CI runs this first.
set -euo pipefail
cd "$(dirname "$0")/.."
base64 -d assets-bundle.tar.gz.b64 | tar xzf -
echo "Assets unpacked."
