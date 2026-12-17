#!/bin/bash
# Captures every screen with sample data into a folder, without touching the README images.
# Usage: scripts/demo-shots.sh /path/to/folder
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?Usage: scripts/demo-shots.sh /path/to/folder}"
mkdir -p "$OUT"
swift build --product DiskLens
DISKLENS_DATA_DIR="$(mktemp -d)" DISKLENS_DEMO=1 DISKLENS_SNAPSHOT_DIR="$OUT" "$(swift build --show-bin-path)/DiskLens"
