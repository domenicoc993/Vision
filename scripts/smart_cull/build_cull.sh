#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT_DIR="$PROJECT_DIR/scripts/smart_cull/output"
mkdir -p "$OUT_DIR"

echo "Compiling SmartCullCLI (release, macOS 15+)..."
swiftc -O -parse-as-library \
  -target arm64-apple-macos15.0 \
  -framework AppKit \
  -framework AVFoundation \
  -framework CoreGraphics \
  -framework CoreImage \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework Metal \
  -framework Accelerate \
  -framework Vision \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  "$PROJECT_DIR/scripts/smart_cull/SmartCullCLI.swift" \
  -o "$OUT_DIR/SmartCullCLI"

echo "Built: $OUT_DIR/SmartCullCLI"
