#!/usr/bin/env bash
set -euo pipefail

# Captures deterministic App Store screenshots for Notifdex iOS on an iPhone 17 simulator
# (1206x2622 px portrait, Light mode, clean 9:41 status bar, synthetic brand-clean data)
# and renders both raw opaque JPEGs and framed App Store marketing cards under dist/.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SIM_NAME="${NOTIFDEX_SIM_NAME:-iPhone 17}"
APPEARANCE="${NOTIFDEX_SIM_APPEARANCE:-light}"
BUNDLE_ID="com.notifdex.ios"
OUT_ROOT="$ROOT_DIR/dist/app-store-screenshots/iphone-17"
RAW_DIR="$OUT_ROOT/raw"
RAW_OPAQUE_DIR="$OUT_ROOT/raw-opaque"
FRAMED_DIR="$OUT_ROOT/framed"
BACKDROP_SOURCE="${NOTIFDEX_BACKDROP_SOURCE:-$ROOT_DIR/tools/screenshots/backdrop-light.jpg}"
BACKDROP_PREPARED="$OUT_ROOT/backdrop-1206x2622.jpg"
DERIVED_DATA="${NOTIFDEX_DERIVED_DATA:-/tmp/notifdex-ios-screenshots-derived}"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

mkdir -p "$RAW_DIR" "$RAW_OPAQUE_DIR" "$FRAMED_DIR"

BACKDROP_ARGS=()
if [[ "$APPEARANCE" == "light" && -f "$BACKDROP_SOURCE" ]]; then
  echo "==> Preparing 1206x2622 opaque backdrop from $BACKDROP_SOURCE"
  sips -z 2622 1206 -s format jpeg -s formatOptions 95 \
    "$BACKDROP_SOURCE" \
    --out "$BACKDROP_PREPARED" >/dev/null
  bw="$(sips -g pixelWidth "$BACKDROP_PREPARED" | awk '/pixelWidth:/{print $2}')"
  bh="$(sips -g pixelHeight "$BACKDROP_PREPARED" | awk '/pixelHeight:/{print $2}')"
  balpha="$(sips -g hasAlpha "$BACKDROP_PREPARED" | awk '/hasAlpha:/{print $2}')"
  if [[ "$bw" != "1206" || "$bh" != "2622" || "$balpha" != "no" ]]; then
    echo "Error: Backdrop validation failed ($BACKDROP_PREPARED: ${bw}x${bh}, hasAlpha=${balpha})" >&2
    exit 1
  fi
  BACKDROP_ARGS=(--backdrop "$BACKDROP_PREPARED")
  echo "    Verified backdrop 1206x2622 opaque: $BACKDROP_PREPARED"
fi

echo "==> Resolving simulator: $SIM_NAME"
SIM_UDID="$(xcrun simctl list devices available | awk -v name="$SIM_NAME" '
  index($0, name " (") > 0 {
    match($0, /\([0-9A-F-]+\)/)
    if (RSTART > 0) {
      print substr($0, RSTART + 1, RLENGTH - 2)
      exit
    }
  }
')"

if [[ -z "$SIM_UDID" ]]; then
  echo "Error: Could not find an available simulator named '$SIM_NAME'." >&2
  xcrun simctl list devices available >&2
  exit 1
fi
echo "    UDID: $SIM_UDID"

echo "==> Building NotifdexiOS (Debug, iphonesimulator)"
xcodebuild \
  -project "$ROOT_DIR/ios/NotifdexiOS.xcodeproj" \
  -scheme NotifdexiOS \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination "id=$SIM_UDID" \
  -derivedDataPath "$DERIVED_DATA" \
  build >/dev/null

APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/NotifdexiOS.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: Built app not found at $APP_PATH" >&2
  exit 1
fi

echo "==> Booting simulator and configuring clean status bar ($APPEARANCE mode)"
xcrun simctl boot "$SIM_UDID" 2>/dev/null || true
xcrun simctl bootstatus "$SIM_UDID" -b
xcrun simctl ui "$SIM_UDID" appearance "$APPEARANCE"
xcrun simctl status_bar "$SIM_UDID" override \
  --time "9:41" \
  --dataNetwork wifi \
  --wifiMode active \
  --wifiBars 3 \
  --cellularMode active \
  --cellularBars 4 \
  --batteryState charged \
  --batteryLevel 100

echo "==> Installing NotifdexiOS.app"
xcrun simctl install "$SIM_UDID" "$APP_PATH"

capture_screen() {
  local slug="$1"
  local tab="$2"
  local eyebrow="$3"
  local headline="$4"
  local subtitle="$5"
  local accent="$6"

  local raw_png="$RAW_DIR/${slug}.png"
  local raw_jpg="$RAW_OPAQUE_DIR/${slug}.jpg"
  local framed_png="$FRAMED_DIR/${slug}.png"
  local framed_jpg="$FRAMED_DIR/${slug}.jpg"

  echo "==> Capturing ${slug} (tab=${tab})"
  xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
  if [[ "$APPEARANCE" == "dark" ]]; then
    xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID" --screenshot-demo --screenshot-tab "$tab" --screenshot-dark >/dev/null
  else
    xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID" --screenshot-demo --screenshot-tab "$tab" >/dev/null
  fi

  sleep 2.5
  xcrun simctl io "$SIM_UDID" screenshot "$raw_png" >/dev/null

  # Strip alpha channel for raw opaque export
  sips -s format jpeg -s formatOptions 95 "$raw_png" --out "$raw_jpg" >/dev/null

  # Render framed marketing card (exact 1206x2622 opaque PNG + JPEG)
  swift "$ROOT_DIR/tools/frame-ios-screenshots.swift" \
    --input "$raw_png" \
    ${BACKDROP_ARGS[@]+"${BACKDROP_ARGS[@]}"} \
    --output-png "$framed_png" \
    --output-jpg "$framed_jpg" \
    --eyebrow "$eyebrow" \
    --headline "$headline" \
    --subtitle "$subtitle" \
    --accent "$accent"

  # Verify dimensions and opacity on both raw opaque and framed outputs
  for artifact in "$raw_jpg" "$framed_png" "$framed_jpg"; do
    local w h alpha
    w="$(sips -g pixelWidth "$artifact" | awk '/pixelWidth:/{print $2}')"
    h="$(sips -g pixelHeight "$artifact" | awk '/pixelHeight:/{print $2}')"
    alpha="$(sips -g hasAlpha "$artifact" | awk '/hasAlpha:/{print $2}')"
    if [[ "$w" != "1206" || "$h" != "2622" || "$alpha" != "no" ]]; then
      echo "Error: Validation failed for $artifact (got ${w}x${h}, hasAlpha=${alpha}; expected 1206x2622, hasAlpha=no)" >&2
      exit 1
    fi
  done
  echo "    Verified 1206x2622 opaque: $framed_png"
}

capture_screen \
  "01-inbox" \
  "inbox" \
  "Unified Inbox" \
  "Every Alert, Calmly Triageable" \
  "Search, filter, flag, and save notifications across your apps." \
  "477DDB"

capture_screen \
  "02-today" \
  "today" \
  "Today & Follow-Ups" \
  "Never Miss a Reply" \
  "Schedule reminders from any alert and clear them as you go." \
  "D17547"

capture_screen \
  "03-people" \
  "people" \
  "People & Timelines" \
  "Keep Every Conversation Together" \
  "Link alerts to people so context and notes stay in one place." \
  "409E8A"

capture_screen \
  "04-notes" \
  "notes" \
  "Private Notes" \
  "Capture Context Right Beside Alerts" \
  "Keep quick personal and contact notes stored locally on device." \
  "477DDB"

capture_screen \
  "05-sync" \
  "sync" \
  "Local-First Privacy" \
  "Private by Default, Sync When You Want" \
  "On-device SQLite storage with optional private iCloud sync to Mac." \
  "409E8A"

xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl status_bar "$SIM_UDID" clear 2>/dev/null || true

echo ""
echo "All 5 App Store screenshots captured and verified!"
echo "  Framed (upload-ready 1206x2622 opaque PNG/JPG): $FRAMED_DIR"
echo "  Raw opaque (1206x2622 JPG):                     $RAW_OPAQUE_DIR"
