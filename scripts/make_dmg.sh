#!/usr/bin/env bash
set -euo pipefail

# Vision macOS Drag-to-Applications DMG Builder
# Domenico Ciavattone - 2026

if [[ $# -lt 2 ]]; then
    echo "Uso: $0 <path_to_Vision.app> <output_dmg_path> [volume_name]"
    exit 1
fi

APP_BUNDLE="$1"
OUTPUT_DMG="$2"
VOL_NAME="${3:-Installa Vision}"

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "ERRORE: Bundle .app non trovato: $APP_BUNDLE"
    exit 1
fi

APP_NAME="$(basename "$APP_BUNDLE")"
TMP_DIR="$(mktemp -d -t vision_dmg_XXXXXX)"
STAGING_DIR="$TMP_DIR/staging"
RW_DMG="$TMP_DIR/rw.dmg"
MOUNT_DIR=""

cleanup() {
    if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
        hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> Preparazione staging DMG '$VOL_NAME'..."
mkdir -p "$STAGING_DIR/.background"

# Copia app preservando firma codice, symlink e permessi
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_NAME"
ln -s /Applications "$STAGING_DIR/Applications"

# Genera sfondo dark 540x340 con freccia e testo guida (AppKit nativo, zero dipendenze esterne)
BG_PATH="$STAGING_DIR/.background/bg.png"
/usr/bin/swift - "$BG_PATH" <<'SWIFT'
import AppKit
import CoreGraphics

let outPath = CommandLine.arguments[1]
let width: CGFloat = 540
let height: CGFloat = 340

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(width),
    pixelsHigh: Int(height),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsCtx
let ctx = nsCtx.cgContext

// Dark subtle vertical gradient background
let cs = CGColorSpaceCreateDeviceRGB()
let colors = [
    NSColor(calibratedRed: 0.08, green: 0.09, blue: 0.115, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.12, green: 0.135, blue: 0.17, alpha: 1.0).cgColor
] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: height), options: [])
}

// Subtle top accent line
let accent = NSColor(calibratedRed: 0.22, green: 0.72, blue: 0.96, alpha: 0.55)
ctx.setFillColor(accent.cgColor)
ctx.fill(CGRect(x: 0, y: height - 2, width: width, height: 2))

// Title
let title = "Trascina Vision in Applicazioni" as NSString
let titlePara = NSMutableParagraphStyle()
titlePara.alignment = .center
title.draw(
    in: NSRect(x: 20, y: height - 66, width: width - 40, height: 30),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
        .foregroundColor: NSColor(calibratedWhite: 0.94, alpha: 1.0),
        .paragraphStyle: titlePara
    ]
)

// Subtle footer hint
let hint = "Dopo l'installazione gli aggiornamenti saranno automatici" as NSString
hint.draw(
    in: NSRect(x: 20, y: 24, width: width - 40, height: 20),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor(calibratedWhite: 0.58, alpha: 1.0),
        .paragraphStyle: titlePara
    ]
)

// Clean arrow between Vision.app (x=145, y=175 top-down => y=165 bottom-up) and Applications (x=395)
let arrowY: CGFloat = 165
let arrowStartX: CGFloat = 228
let arrowEndX: CGFloat = 312
let arrowPath = NSBezierPath()
arrowPath.move(to: NSPoint(x: arrowStartX, y: arrowY))
arrowPath.line(to: NSPoint(x: arrowEndX, y: arrowY))
arrowPath.move(to: NSPoint(x: arrowEndX - 13, y: arrowY + 11))
arrowPath.line(to: NSPoint(x: arrowEndX, y: arrowY))
arrowPath.line(to: NSPoint(x: arrowEndX - 13, y: arrowY - 11))
arrowPath.lineWidth = 3.0
arrowPath.lineCapStyle = .round
arrowPath.lineJoinStyle = .round
NSColor(calibratedRed: 0.25, green: 0.78, blue: 1.0, alpha: 0.85).setStroke()
arrowPath.stroke()

NSGraphicsContext.restoreGraphicsState()

if let pngData = rep.representation(using: .png, properties: [:]) {
    try pngData.write(to: URL(fileURLWithPath: outPath))
}
SWIFT

echo "==> Creazione immagine scrivibile temporanea..."
rm -f "$OUTPUT_DMG"
hdiutil create \
    -srcfolder "$STAGING_DIR" \
    -volname "$VOL_NAME" \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    -format UDRW \
    -ov \
    "$RW_DMG" >/dev/null

echo "==> Configurazione layout finestra installer..."
ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG")"
DEVICE="$(echo "$ATTACH_OUT" | awk '/^\/dev\// {print $1; exit}')"
MOUNT_DIR="$(echo "$ATTACH_OUT" | awk 'BEGIN{FS="\t"} /\/Volumes\// {print $NF; exit}')"

if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    # Applica layout Finder se disponibile (non blocca in ambienti headless)
    osascript <<APPLESCRIPT || true
tell application "Finder"
    tell disk "$VOL_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {220, 140, 760, 480}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set background picture of viewOptions to file ".background:bg.png"
        set position of item "$APP_NAME" of container window to {145, 175}
        set position of item "Applications" of container window to {395, 175}
        close
        open
        update without registering applications
        delay 1
    end tell
end tell
APPLESCRIPT

    # Nascondi cartella .background
    chflags hidden "$MOUNT_DIR/.background" >/dev/null 2>&1 || true
    sync
    hdiutil detach "$DEVICE" >/dev/null 2>&1 || hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
    MOUNT_DIR=""
fi

echo "==> Compressione DMG finale ($(basename "$OUTPUT_DMG"))..."
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUTPUT_DMG" >/dev/null
echo "==> DMG creato con successo: $OUTPUT_DMG ($(du -sh "$OUTPUT_DMG" | cut -f1))"
