#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/scripts/smart_cull/output"
mkdir -p "$OUT_DIR"

echo "Compiling ExtractCullTrainingCLI (release)..."
swiftc -O -parse-as-library \
  -target arm64-apple-macos15.0 \
  -framework Foundation \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework CoreImage \
  -framework CoreGraphics \
  -framework CoreVideo \
  -framework Metal \
  -framework Accelerate \
  -framework Vision \
  "$PROJECT_DIR/Sources/Vision/Models/SmartCullFilterFeatures.swift" \
  "$PROJECT_DIR/scripts/smart_cull/ExtractCullTrainingCLI.swift" \
  -o "$OUT_DIR/ExtractCullTrainingCLI"

echo "Built: $OUT_DIR/ExtractCullTrainingCLI"
