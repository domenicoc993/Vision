#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/scripts/style_dataset/output"
mkdir -p "$OUT_DIR"

echo "Compiling TrainStyleModelsCLI (release)..."
swiftc -O -parse-as-library \
  -target arm64-apple-macos14.0 \
  -framework Foundation \
  -framework CreateML \
  -framework TabularData \
  -framework CoreML \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework Accelerate \
  "$PROJECT_DIR/Sources/Vision/Models/RhythmicCage.swift" \
  "$PROJECT_DIR/Sources/Vision/Engine/AudioBeatDetector.swift" \
  "$PROJECT_DIR/Sources/Vision/Models/StyleCutterFeatures.swift" \
  "$PROJECT_DIR/Sources/Vision/Engine/StyleCutterEngine.swift" \
  "$PROJECT_DIR/scripts/style_dataset/DebugLoggerStub.swift" \
  "$PROJECT_DIR/scripts/style_dataset/TrainStyleModelsCLI.swift" \
  -o "$OUT_DIR/TrainStyleModelsCLI"

echo "Built: $OUT_DIR/TrainStyleModelsCLI"
