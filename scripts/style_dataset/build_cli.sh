#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/scripts/style_dataset/output"
mkdir -p "$OUT_DIR"

echo "Compiling StyleDatasetCLI (release)..."
swiftc -O -parse-as-library \
  -target arm64-apple-macos14.0 \
  -framework AppKit \
  -framework AVFoundation \
  -framework CoreGraphics \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework Accelerate \
  -framework CoreML \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  "$PROJECT_DIR/Sources/Vision/Models/RhythmicCage.swift" \
  "$PROJECT_DIR/Sources/Vision/Engine/AudioBeatDetector.swift" \
  "$PROJECT_DIR/Sources/Vision/Models/StyleCutterFeatures.swift" \
  "$PROJECT_DIR/Sources/Vision/Engine/StyleCutterEngine.swift" \
  "$PROJECT_DIR/scripts/style_dataset/DebugLoggerStub.swift" \
  "$PROJECT_DIR/scripts/style_dataset/StyleDatasetCLI.swift" \
  -o "$OUT_DIR/StyleDatasetCLI"

echo "Built: $OUT_DIR/StyleDatasetCLI"
