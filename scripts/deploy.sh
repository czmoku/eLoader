#!/bin/sh
set -eu

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUNDLE="com.pczmok.eloader"
UDID=""
LAUNCH=0

while [ $# -gt 0 ]; do
    case "$1" in
        --launch) LAUNCH=1; shift ;;
        -h|--help) sed -n 2,11p "$0"; exit 0 ;;
        *) UDID="$1"; shift ;;
    esac
done

die() { echo "✗ $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

command -v xcodegen >/dev/null || die "brak xcodegen: brew install xcodegen"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

step "Urządzenia"
if [ -z "$UDID" ]; then
    xcrun devicectl list devices --json-output "$TMP/devices.json" >/dev/null 2>&1 || die "devicectl nie działa"
    python3 - "$TMP/devices.json" > "$TMP/list.txt" <<'EOF'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw, cp = d.get("hardwareProperties", {}), d.get("connectionProperties", {})
    if hw.get("reality") != "physical" or hw.get("platform") not in ("iOS", "iPadOS"):
        continue
    name = d.get("deviceProperties", {}).get("name", "?")
    os_ = d.get("deviceProperties", {}).get("osVersionNumber", "?")
    model = hw.get("marketingName", hw.get("productType", "?"))
    state = cp.get("tunnelState", "?")
    print(f'{hw.get("udid","")}\t{name} — {model}, iOS {os_} ({cp.get("pairingState","?")}, {state})')
EOF
    COUNT=$(wc -l < "$TMP/list.txt" | tr -d ' ')
    [ "$COUNT" -gt 0 ] || die "brak urządzeń — podłącz iPhone'a kablem, odblokuj i kliknij \"Ufaj\""
    i=0
    while IFS="$(printf '\t')" read -r _ desc; do
        i=$((i+1)); echo "  $i) $desc"
    done < "$TMP/list.txt"
    if [ "$COUNT" -eq 1 ]; then
        printf "Wybierz urządzenie [1]: "
    else
        printf "Wybierz urządzenie [1-%s]: " "$COUNT"
    fi
    read -r CHOICE </dev/tty || CHOICE=""
    CHOICE=${CHOICE:-1}
    case "$CHOICE" in *[!0-9]*|"") die "zły wybór: $CHOICE" ;; esac
    [ "$CHOICE" -ge 1 ] && [ "$CHOICE" -le "$COUNT" ] || die "zły wybór: $CHOICE"
    UDID=$(sed -n "${CHOICE}p" "$TMP/list.txt" | cut -f1)
fi
echo "→ $UDID"

step "Build od zera"
cd "$ROOT"
for dep in Dependencies/SideSign Dependencies/minimuxer; do
    [ -f "$ROOT/$dep/Package.swift" ] || die "brak $dep — pobierz zależności (git clone --recursive)"
done
rm -rf build Loader.xcodeproj
xcodegen generate
xcodebuild -project Loader.xcodeproj -scheme Loader -configuration Debug \
    -destination "id=$UDID" -derivedDataPath build -allowProvisioningUpdates \
    clean build 2>&1 | tee "$TMP/build.log" | grep -E "error:|warning: .*Loader/|\*\* BUILD" || true
grep -q "BUILD SUCCEEDED" "$TMP/build.log" || { tail -40 "$TMP/build.log"; die "build nieudany"; }
APP="$ROOT/build/Build/Products/Debug-iphoneos/Loader.app"
[ -d "$APP" ] || die "brak $APP"

step "Instalacja"
xcrun devicectl device install app --device "$UDID" "$APP" 2>&1 | grep -E "installationURL|rror" \
    || die "instalacja nieudana"

step "Plik parowania"
"$ROOT/scripts/push-pairing.sh" "$UDID"

if [ "$LAUNCH" = 1 ]; then
    step "Uruchamianie"
    xcrun devicectl device process launch --device "$UDID" --terminate-existing "$BUNDLE" >/dev/null
    echo "✓ uruchomiono"
fi

printf '\n\033[1;32m✓ Gotowe.\033[0m\n'
