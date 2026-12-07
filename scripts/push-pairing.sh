#!/bin/sh
set -eu

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BUNDLE="com.pczmok.eloader"
DEST="Library/Application Support/Pairing/PairingFile.plist"
RP_DIR="/var/db/lockdown/RemotePairing/user_$(id -u)"
UDID="${1:-}"

die() { echo "✗ $*" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

xcrun devicectl list devices --json-output "$TMP/devices.json" >/dev/null 2>&1 || die "devicectl nie działa"
if [ -z "$UDID" ]; then
    UDID=$(python3 - "$TMP/devices.json" <<'EOF'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw = d.get("hardwareProperties", {})
    if hw.get("reality") == "physical" and hw.get("platform") == "iOS" \
       and d.get("connectionProperties", {}).get("pairingState") == "paired":
        print(hw.get("udid", "")); break
EOF
)
    [ -n "$UDID" ] || die "nie widzę sparowanego iPhone'a — podłącz kablem, odblokuj i kliknij \"Ufaj\""
fi
echo "→ iPhone: $UDID"

xcrun devicectl device info apps --device "$UDID" --bundle-id "$BUNDLE" 2>/dev/null | grep -q "$BUNDLE" \
    || die "$BUNDLE nie jest zainstalowany na iPhonie"

OUT="$TMP/PairingFile.plist"
python3 - "$RP_DIR" "$OUT" <<'EOF' || die "brak parowania Remote Pairing na tym Macu"
import plistlib, sys, os
rp_dir, out = sys.argv[1], sys.argv[2]
me = plistlib.load(open(os.path.join(rp_dir, "selfIdentity.plist"), "rb"))
peers = os.listdir(os.path.join(rp_dir, "peers")) if os.path.isdir(os.path.join(rp_dir, "peers")) else []
if not peers:
    sys.exit("Mac nie ma żadnego sparowanego urządzenia (Remote Pairing)")
for k in ("identifier", "publicKey", "privateKey"):
    if not me.get(k):
        sys.exit(f"selfIdentity.plist bez pola {k}")
plistlib.dump({"identifier": me["identifier"],
               "public_key": me["publicKey"],
               "private_key": me["privateKey"]}, open(out, "wb"))
EOF
echo "✓ parowanie Maca odczytane"

xcrun devicectl device copy to --device "$UDID" \
    --domain-type appDataContainer --domain-identifier "$BUNDLE" \
    --source "$OUT" --destination "$DEST" >/dev/null \
    || die "nie udało się wgrać pliku do $BUNDLE"
echo "✓ wgrano do Loadera. Zamknij i otwórz Loader, żeby go wczytał."
