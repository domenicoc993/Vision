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

# Genera sfondo chiaro 560x360 pulito in stile Apple (massima leggibilità delle etichette Finder nere)
BG_PATH="$STAGING_DIR/.background/bg.png"
/usr/bin/swift - "$BG_PATH" <<'SWIFT'
import AppKit
import CoreGraphics

let outPath = CommandLine.arguments[1]
let width: CGFloat = 560
let height: CGFloat = 360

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

// Subtle Apple-style studio light vertical gradient (#F5F7FA -> #E6ECF4)
let cs = CGColorSpaceCreateDeviceRGB()
let colors = [
    NSColor(calibratedRed: 0.902, green: 0.925, blue: 0.957, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.961, green: 0.969, blue: 0.980, alpha: 1.0).cgColor
] as CFArray
if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: height), options: [])
}

// Crisp top accent bar
let accent = NSColor(calibratedRed: 0.008, green: 0.518, blue: 0.780, alpha: 0.85)
ctx.setFillColor(accent.cgColor)
ctx.fill(CGRect(x: 0, y: height - 3, width: width, height: 3))

// Title
let title = "Trascina Vision in Applicazioni" as NSString
let titlePara = NSMutableParagraphStyle()
titlePara.alignment = .center
title.draw(
    in: NSRect(x: 20, y: height - 66, width: width - 40, height: 30),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
        .foregroundColor: NSColor(calibratedRed: 0.075, green: 0.094, blue: 0.125, alpha: 1.0),
        .paragraphStyle: titlePara
    ]
)

// Subtle footer hint
let hint = "Dopo l'installazione gli aggiornamenti saranno automatici" as NSString
hint.draw(
    in: NSRect(x: 20, y: 26, width: width - 40, height: 20),
    withAttributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .regular),
        .foregroundColor: NSColor(calibratedRed: 0.392, green: 0.455, blue: 0.545, alpha: 1.0),
        .paragraphStyle: titlePara
    ]
)

// Soft drop-zone discs behind icons for extra visual polish
let iconCenterY: CGFloat = height - 175
for cx in [150.0, 410.0] as [CGFloat] {
    let discRect = CGRect(x: cx - 64, y: iconCenterY - 64, width: 128, height: 128)
    ctx.setFillColor(NSColor.white.withAlphaComponent(0.55).cgColor)
    ctx.fillEllipse(in: discRect)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.075, green: 0.094, blue: 0.125, alpha: 0.07).cgColor)
    ctx.setLineWidth(1.0)
    ctx.strokeEllipse(in: discRect)
}

// Clean blue arrow between Vision.app (x=150) and Applications (x=410)
let arrowY: CGFloat = iconCenterY
let arrowStartX: CGFloat = 236
let arrowEndX: CGFloat = 324
let arrowPath = NSBezierPath()
arrowPath.move(to: NSPoint(x: arrowStartX, y: arrowY))
arrowPath.line(to: NSPoint(x: arrowEndX, y: arrowY))
arrowPath.move(to: NSPoint(x: arrowEndX - 13, y: arrowY + 11))
arrowPath.line(to: NSPoint(x: arrowEndX, y: arrowY))
arrowPath.line(to: NSPoint(x: arrowEndX - 13, y: arrowY - 11))
arrowPath.lineWidth = 3.2
arrowPath.lineCapStyle = .round
arrowPath.lineJoinStyle = .round
accent.setStroke()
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
        try
            set pathbar visible of container window to false
        end try
        set the bounds of container window to {220, 140, 780, 528}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set background picture of viewOptions to file ".background:bg.png"
        set position of item "$APP_NAME" of container window to {150, 175}
        set position of item "Applications" of container window to {410, 175}
        close
        open
        update without registering applications
        delay 1
    end tell
end tell
APPLESCRIPT

    # Nascondi cartella .background, disabilita indicizzazione e pulisci .fseventsd
    chflags hidden "$MOUNT_DIR/.background" >/dev/null 2>&1 || true
    touch "$MOUNT_DIR/.metadata_never_index" >/dev/null 2>&1 || true
    chflags hidden "$MOUNT_DIR/.metadata_never_index" >/dev/null 2>&1 || true
    rm -rf "$MOUNT_DIR/.fseventsd" >/dev/null 2>&1 || true
    sync
    hdiutil detach "$DEVICE" >/dev/null 2>&1 || hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
    MOUNT_DIR=""
fi

echo "==> Compressione DMG finale ($(basename "$OUTPUT_DMG"))..."
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUTPUT_DMG" >/dev/null
echo "==> DMG creato con successo: $OUTPUT_DMG ($(du -sh "$OUTPUT_DMG" | cut -f1))"
