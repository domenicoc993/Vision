#!/usr/bin/env bash
set -euo pipefail

# Vision App Packager Script for macOS
# Domenico Ciavattone - 2026

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

CONFIG="release"
DO_RUN=false
DO_INSTALL=false
MAKE_ZIP=auto
MAKE_DMG=auto
DO_PUBLISH=false
RELEASE_NOTES=""

while [[ $# -gt 0 ]]; do
    arg="$1"
    case "$arg" in
        --debug|-d)
            CONFIG="debug"
            ;;
        --release)
            CONFIG="release"
            ;;
        --run|-r)
            DO_RUN=true
            ;;
        --install|-i)
            DO_INSTALL=true
            ;;
        --zip|-z)
            MAKE_ZIP=true
            ;;
        --no-zip)
            MAKE_ZIP=false
            ;;
        --dmg)
            MAKE_DMG=true
            ;;
        --no-dmg)
            MAKE_DMG=false
            ;;
        --publish|-p)
            DO_PUBLISH=true
            MAKE_DMG=true
            ;;
        --notes)
            shift
            RELEASE_NOTES="${1:-}"
            ;;
        --help|-h)
            echo "Uso: ./build_app.sh [OPZIONI]"
            echo ""
            echo "Opzioni:"
            echo "  --release        Compila in modalità Release (default, ottimizzata, genera Vision-macOS.dmg)"
            echo "  --debug, -d      Compila in modalità Debug"
            echo "  --run, -r        Avvia l'app al termine della compilazione"
            echo "  --install, -i    Installa Vision.app nella cartella /Applications"
            echo "  --dmg            Genera l'installer drag-and-drop Vision-macOS.dmg (default in --release)"
            echo "  --no-dmg         Salta la generazione di Vision-macOS.dmg"
            echo "  --zip, -z        Genera anche l'archivio opzionale Vision-macOS.zip"
            echo "  --no-zip         Salta la generazione di Vision-macOS.zip"
            echo "  --publish, -p    Incrementa CFBundleVersion e pubblica Vision-<build>.dmg su Cloudflare R2"
            echo "  --notes TEXT     Note di rilascio incluse nel manifest auto-update"
            echo "  --help, -h       Mostra questo messaggio di aiuto"
            exit 0
            ;;
        *)
            echo "Opzione sconosciuta: $arg"
            echo "Esegui './build_app.sh --help' per la lista delle opzioni."
            exit 1
            ;;
    esac
    shift
done

INFO_PLIST="$PROJECT_DIR/Resources/Info.plist"
if $DO_PUBLISH && [[ -f "$INFO_PLIST" ]]; then
    NEW_BUILD="$(date +%Y%m%d%H%M)"
    OLD_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST" 2>/dev/null || echo 0)"
    if [[ "$OLD_BUILD" =~ ^[0-9]+$ && "$NEW_BUILD" -le "$OLD_BUILD" ]]; then
        NEW_BUILD="$((OLD_BUILD + 1))"
    fi
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NEW_BUILD" "$INFO_PLIST"
    echo "==> Bump CFBundleVersion: $OLD_BUILD -> $NEW_BUILD"
fi

if [[ "$MAKE_ZIP" == "auto" ]]; then
    MAKE_ZIP=false
fi

if [[ "$MAKE_DMG" == "auto" ]]; then
    if [[ "$CONFIG" == "release" ]]; then
        MAKE_DMG=true
    else
        MAKE_DMG=false
    fi
fi

APP_NAME="Vision"
KEEP_LOCAL_BUNDLE=false
if ! $DO_INSTALL && [[ "$MAKE_DMG" != "true" ]] && [[ "$MAKE_ZIP" != "true" ]] && ! $DO_PUBLISH; then
    KEEP_LOCAL_BUNDLE=true
fi

if $KEEP_LOCAL_BUNDLE; then
    OUTPUT_DIR="$PROJECT_DIR/build"
    APP_BUNDLE="$OUTPUT_DIR/$APP_NAME.app"
else
    OUTPUT_DIR="$(mktemp -d -t vision_bundle_XXXXXX)"
    APP_BUNDLE="$OUTPUT_DIR/$APP_NAME.app"
    trap 'rm -rf "$OUTPUT_DIR"' EXIT
fi

echo "========================================="
echo "   Creazione Bundle $APP_NAME.app ($CONFIG)"
echo "========================================="

# 1. Compilazione con SwiftPM
echo "==> [1/5] Compilazione Swift ($CONFIG)..."
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"

if [[ ! -f "$EXECUTABLE" ]]; then
    echo "ERRORE: Eseguibile non trovato in $EXECUTABLE"
    exit 1
fi

# 2. Creazione della struttura del bundle .app
echo "==> [2/5] Struttura cartelle $APP_NAME.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# 3. Copia binario ed asset
echo "==> [3/5] Copia file e risorse..."
cp "$EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Info.plist
if [[ -f "$PROJECT_DIR/Resources/Info.plist" ]]; then
    cp "$PROJECT_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
else
    echo "ATTENZIONE: Resources/Info.plist non trovato."
fi

# PkgInfo
echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

# Icona applicazione (.icns)
if [[ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

# Diagrammi vettoriali Tastiera & Speed Editor (SVG interattivi)
if [[ -f "$PROJECT_DIR/Resources/keyboard.svg" ]]; then
    cp "$PROJECT_DIR/Resources/keyboard.svg" "$APP_BUNDLE/Contents/Resources/keyboard.svg"
fi
if [[ -f "$PROJECT_DIR/Resources/speed_editor.svg" ]]; then
    cp "$PROJECT_DIR/Resources/speed_editor.svg" "$APP_BUNDLE/Contents/Resources/speed_editor.svg"
fi

# Modelli CoreML / risorse ML per Beat Detection
if [[ -d "$PROJECT_DIR/Resources/Models" ]]; then
    echo "    Copia modelli ML in Contents/Resources/Models..."
    cp -R "$PROJECT_DIR/Resources/Models" "$APP_BUNDLE/Contents/Resources/Models"
fi

# Copia eventuali risorse di bundle prodotte da SwiftPM se presenti
for bundle in "$BIN_DIR"/*.bundle; do
    if [[ -d "$bundle" ]]; then
        echo "    Copia bundle di risorse: $(basename "$bundle")"
        cp -R "$bundle" "$APP_BUNDLE/Contents/Resources/"
    fi
done

# 4. Code Signing (Ad-hoc con Entitlements)
echo "==> [4/5] Firma codice ad-hoc (Gatekeeper friendly)..."
ENTITLEMENTS_FLAG=()
if [[ -f "$PROJECT_DIR/Resources/Vision.entitlements" ]]; then
    ENTITLEMENTS_FLAG=(--entitlements "$PROJECT_DIR/Resources/Vision.entitlements")
fi

codesign --force --deep --sign - "${ENTITLEMENTS_FLAG[@]}" "$APP_BUNDLE"

# Verifica firma
codesign --verify --deep --strict "$APP_BUNDLE"

# Notifica a LaunchServices
touch "$APP_BUNDLE"

# Rimuovi eventuali copie duplicate nel workspace per evitare icone multiple nel Launchpad
if ! $KEEP_LOCAL_BUNDLE; then
    rm -rf "$PROJECT_DIR/$APP_NAME.app" "$PROJECT_DIR/build/$APP_NAME.app"
fi

ZIP_PATH="$PROJECT_DIR/${APP_NAME}-macOS.zip"
if [[ "$MAKE_ZIP" == "true" ]]; then
    echo "==> Creazione archivio portabile $(basename "$ZIP_PATH")..."
    rm -f "$ZIP_PATH"
    ditto -c -k --norsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

DMG_PATH="$PROJECT_DIR/${APP_NAME}-macOS.dmg"
if [[ "$MAKE_DMG" == "true" ]]; then
    "$PROJECT_DIR/scripts/make_dmg.sh" "$APP_BUNDLE" "$DMG_PATH" "Installa Vision"
fi

# 5. Completamento
echo "==> [5/5] Bundle creato con successo!"
echo "-----------------------------------------"
echo "Percorso applicazione:"
if $DO_INSTALL; then
    echo "  -> /Applications/$APP_NAME.app"
elif $KEEP_LOCAL_BUNDLE; then
    echo "  -> $APP_BUNDLE"
fi
if [[ "$MAKE_ZIP" == "true" && -f "$ZIP_PATH" ]]; then
    echo "  -> $ZIP_PATH ($(du -sh "$ZIP_PATH" | cut -f1))"
fi
if [[ "$MAKE_DMG" == "true" && -f "$DMG_PATH" ]]; then
    echo "  -> $DMG_PATH ($(du -sh "$DMG_PATH" | cut -f1))"
fi
echo "Dimensione: $(du -sh "$APP_BUNDLE" | cut -f1)"
echo "-----------------------------------------"

if $DO_INSTALL; then
    echo "==> Installazione in /Applications/$APP_NAME.app..."
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP_BUNDLE" "/Applications/$APP_NAME.app"
    echo "Vision installato in /Applications!"
fi

if $DO_PUBLISH; then
    APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST" 2>/dev/null || echo 1.0.0)"
    APP_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INFO_PLIST" 2>/dev/null || date +%Y%m%d%H%M)"
    "$PROJECT_DIR/scripts/publish_release.sh" "$DMG_PATH" "$APP_VERSION" "$APP_BUILD" "$RELEASE_NOTES"
fi

if $DO_RUN; then
    echo "==> Avvio di $APP_NAME.app..."
    if $DO_INSTALL; then
        open "/Applications/$APP_NAME.app"
    elif $KEEP_LOCAL_BUNDLE; then
        open "$APP_BUNDLE"
    fi
fi
