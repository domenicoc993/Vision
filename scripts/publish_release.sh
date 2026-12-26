#!/usr/bin/env bash
set -euo pipefail

# Vision Release Publisher -> Cloudflare Worker / R2
# Domenico Ciavattone - 2026

if [[ $# -lt 3 ]]; then
    echo "Uso: $0 <zip_path> <version> <build> [notes] [dmg_path]"
    exit 1
fi

ZIP_PATH="$1"
VERSION="$2"
BUILD="$3"
NOTES="${4:-}"
DMG_PATH="${5:-}"

if [[ ! -f "$ZIP_PATH" ]]; then
    echo "ERRORE: File zip non trovato: $ZIP_PATH"
    exit 1
fi

CLOUD_URL="${VISION_CLOUD_URL:-https://vision-cloud.domenicoc993.workers.dev}"
CLOUD_URL="${CLOUD_URL%/}"

API_TOKEN="${VISION_API_TOKEN:-}"
if [[ -z "$API_TOKEN" ]]; then
    API_TOKEN="$(security find-generic-password -s "com.domenicoc993.Vision.cloud" -a "apiToken" -w 2>/dev/null || true)"
fi

if [[ -z "$API_TOKEN" ]]; then
    echo "ERRORE: Token API non trovato (né in \$VISION_API_TOKEN né nel Keychain macOS)."
    exit 1
fi

FILENAME="Vision-${BUILD}.zip"
SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
SIZE_BYTES="$(stat -f%z "$ZIP_PATH")"
PUBLISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo "==> Pubblicazione release Vision $VERSION (build $BUILD)..."
echo "    File:   $FILENAME ($SIZE_BYTES bytes)"
echo "    SHA256: $SHA256"

# 1. Stream zip upload to R2 via Worker
echo "==> [1/2] Upload zip su Cloudflare R2..."
curl -fSL --retry 3 --retry-delay 2 \
    -X PUT \
    -H "Authorization: Bearer $API_TOKEN" \
    -H "User-Agent: VisionMacApp/1.0" \
    -H "Content-Type: application/zip" \
    --upload-file "$ZIP_PATH" \
    "$CLOUD_URL/updates/upload/$FILENAME"
echo ""

# 2. Publish manifest JSON
echo "==> [2/2] Aggiornamento manifest latest.json..."
MANIFEST_JSON="$(python3 - "$VERSION" "$BUILD" "$FILENAME" "$SHA256" "$SIZE_BYTES" "$PUBLISHED_AT" "$NOTES" <<'PY'
import json, sys
_, version, build, filename, sha256, size_bytes, published_at, notes = sys.argv
print(json.dumps({
    "version": version,
    "build": int(build),
    "filename": filename,
    "sha256": sha256,
    "sizeBytes": int(size_bytes),
    "publishedAt": published_at,
    "notes": notes
}))
PY
)"

curl -fSL --retry 3 --retry-delay 2 \
    -X PUT \
    -H "Authorization: Bearer $API_TOKEN" \
    -H "User-Agent: VisionMacApp/1.0" \
    -H "Content-Type: application/json" \
    -d "$MANIFEST_JSON" \
    "$CLOUD_URL/updates/latest"
echo ""

# 3. Optional DMG installer upload (never pruned by zip retention)
if [[ -n "$DMG_PATH" && -f "$DMG_PATH" ]]; then
    DMG_SIZE="$(stat -f%z "$DMG_PATH")"
    echo "==> [3/3] Upload installer Vision-latest.dmg ($DMG_SIZE bytes)..."
    curl -fSL --retry 3 --retry-delay 2 \
        -X PUT \
        -H "Authorization: Bearer $API_TOKEN" \
        -H "User-Agent: VisionMacApp/1.0" \
        -H "Content-Type: application/x-apple-diskimage" \
        --upload-file "$DMG_PATH" \
        "$CLOUD_URL/updates/upload/Vision-latest.dmg"
    echo ""
fi

echo "==> Release $VERSION (build $BUILD) pubblicata con successo!"
