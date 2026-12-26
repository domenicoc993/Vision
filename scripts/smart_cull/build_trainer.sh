#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/scripts/smart_cull/output"
mkdir -p "$OUT_DIR"

echo "Compiling TrainSmartCullFilterCLI (release)..."
swiftc -O -parse-as-library \
  -target arm64-apple-macos14.0 \
  -framework Foundation \
  -framework CreateML \
  -framework TabularData \
  -framework CoreML \
  "$PROJECT_DIR/Sources/Vision/Models/SmartCullFilterFeatures.swift" \
  "$PROJECT_DIR/scripts/smart_cull/TrainSmartCullFilterCLI.swift" \
  -o "$OUT_DIR/TrainSmartCullFilterCLI"

echo "Built: $OUT_DIR/TrainSmartCullFilterCLI"
