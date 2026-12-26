#!/usr/bin/env bash
set -euo pipefail

# Vision Release Publisher -> Cloudflare Worker / R2 (DMG-only)
# Domenico Ciavattone - 2026

if [[ $# -lt 3 ]]; then
    echo "Uso: $0 <dmg_or_zip_path> <version> <build> [notes]"
    exit 1
fi

ARTIFACT_PATH="$1"
VERSION="$2"
BUILD="$3"
NOTES="${4:-}"

if [[ ! -f "$ARTIFACT_PATH" ]]; then
    echo "ERRORE: File release non trovato: $ARTIFACT_PATH"
    exit 1
fi

EXT="${ARTIFACT_PATH##*.}"
EXT_LOWER="$(echo "$EXT" | tr '[:upper:]' '[:lower:]')"
if [[ "$EXT_LOWER" == "dmg" ]]; then
    CONTENT_TYPE="application/x-apple-diskimage"
    FILENAME="Vision-${BUILD}.dmg"
else
    CONTENT_TYPE="application/zip"
    FILENAME="Vision-${BUILD}.zip"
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

SHA256="$(shasum -a 256 "$ARTIFACT_PATH" | awk '{print $1}')"
SIZE_BYTES="$(stat -f%z "$ARTIFACT_PATH")"
PUBLISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

echo "==> Pubblicazione release Vision $VERSION (build $BUILD)..."
echo "    File:   $FILENAME ($SIZE_BYTES bytes, $CONTENT_TYPE)"
echo "    SHA256: $SHA256"

# 1. Stream single artifact upload to R2 via Worker
echo "==> [1/2] Upload $FILENAME su Cloudflare R2..."
curl -fSL --retry 3 --retry-delay 2 \
    -X PUT \
    -H "Authorization: Bearer $API_TOKEN" \
    -H "User-Agent: VisionMacApp/1.0" \
    -H "Content-Type: $CONTENT_TYPE" \
    --upload-file "$ARTIFACT_PATH" \
    "$CLOUD_URL/updates/upload/$FILENAME"
echo ""

# 2. Publish manifest JSON (prunes older releases keeping latest 5)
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
echo "==> Release $VERSION (build $BUILD) pubblicata! Link download: $CLOUD_URL/download"
