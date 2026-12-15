#!/usr/bin/env bash
set -euo pipefail

# Captures deterministic App Store screenshots for Notifdex iOS on Xcode Simulators
# (Light mode, clean 9:41 status bar, synthetic brand-clean data) and renders both
# raw opaque JPEGs and framed App Store marketing cards under dist/.
#
# Usage:
#   bash tools/capture-ios-screenshots.sh                 # iPhone 17 (1206x2622)
#   bash tools/capture-ios-screenshots.sh --device ipad   # iPad Pro 13-inch (2064x2752)
#   bash tools/capture-ios-screenshots.sh --device watch  # Apple Watch Series 12 46mm (416x496)
#   bash tools/capture-ios-screenshots.sh --device all    # iPhone 17 + iPad 13-inch + Apple Watch 46mm

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APPEARANCE="${NOTIFDEX_SIM_APPEARANCE:-light}"
BUNDLE_ID="com.notifdex.ios"
WATCH_BUNDLE_ID="com.notifdex.ios.watchkitapp"
BACKDROP_SOURCE="${NOTIFDEX_BACKDROP_SOURCE:-$ROOT_DIR/tools/screenshots/backdrop-light.jpg}"
DERIVED_DATA="${NOTIFDEX_DERIVED_DATA:-/tmp/notifdex-ios-screenshots-derived}"
DEVICE_MODE="${NOTIFDEX_DEVICE_MODE:-iphone}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --device)
      DEVICE_MODE="${2:-iphone}"
      shift 2
      ;;
    *)
      echo "Unknown argument: $1 (expected --device iphone|ipad|watch|all)" >&2
      exit 2
      ;;
  esac
done

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

run_device_capture() {
  local sim_name="$1"
  local out_slug="$2"
  local expected_w="$3"
  local expected_h="$4"
  local include_cellular="$5"

  local out_root="$ROOT_DIR/dist/app-store-screenshots/$out_slug"
  local raw_dir="$out_root/raw"
  local raw_opaque_dir="$out_root/raw-opaque"
  local framed_dir="$out_root/framed"
  local backdrop_prepared="$out_root/backdrop-${expected_w}x${expected_h}.jpg"

  mkdir -p "$raw_dir" "$raw_opaque_dir" "$framed_dir"

  local backdrop_args=()
  if [[ "$APPEARANCE" == "light" && -f "$BACKDROP_SOURCE" ]]; then
    echo "==> Preparing ${expected_w}x${expected_h} opaque backdrop from $BACKDROP_SOURCE"
    sips -z "$expected_h" "$expected_w" -s format jpeg -s formatOptions 95 \
      "$BACKDROP_SOURCE" \
      --out "$backdrop_prepared" >/dev/null
    local bw bh balpha
    bw="$(sips -g pixelWidth "$backdrop_prepared" | awk '/pixelWidth:/{print $2}')"
    bh="$(sips -g pixelHeight "$backdrop_prepared" | awk '/pixelHeight:/{print $2}')"
    balpha="$(sips -g hasAlpha "$backdrop_prepared" | awk '/hasAlpha:/{print $2}')"
    if [[ "$bw" != "$expected_w" || "$bh" != "$expected_h" || "$balpha" != "no" ]]; then
      echo "Error: Backdrop validation failed ($backdrop_prepared: ${bw}x${bh}, hasAlpha=${balpha})" >&2
      exit 1
    fi
    backdrop_args=(--backdrop "$backdrop_prepared")
    echo "    Verified backdrop ${expected_w}x${expected_h} opaque: $backdrop_prepared"
  fi

  echo "==> Resolving simulator: $sim_name"
  local sim_udid
  sim_udid="$(xcrun simctl list devices available | awk -v name="$sim_name" '
    index($0, name " (") > 0 {
      match($0, /\([0-9A-F-]+\)/)
      if (RSTART > 0) {
        print substr($0, RSTART + 1, RLENGTH - 2)
        exit
      }
    }
  ')"

  if [[ -z "$sim_udid" ]]; then
    echo "Error: Could not find an available simulator named '$sim_name'." >&2
    xcrun simctl list devices available >&2
    exit 1
  fi
  echo "    UDID: $sim_udid"

  echo "==> Building NotifdexiOS (Debug, iOS Simulator)"
  xcodebuild \
    -project "$ROOT_DIR/ios/NotifdexiOS.xcodeproj" \
    -scheme NotifdexiOS \
    -configuration Debug \
    -destination "id=$sim_udid" \
    -derivedDataPath "$DERIVED_DATA" \
    build >/dev/null

  local app_path="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/NotifdexiOS.app"
  if [[ ! -d "$app_path" ]]; then
    echo "Error: Built app not found at $app_path" >&2
    exit 1
  fi

  echo "==> Booting simulator and configuring clean status bar ($APPEARANCE mode)"
  xcrun simctl boot "$sim_udid" 2>/dev/null || true
  xcrun simctl bootstatus "$sim_udid" -b
  xcrun simctl ui "$sim_udid" appearance "$APPEARANCE"
  if [[ "$include_cellular" == "true" ]]; then
    xcrun simctl status_bar "$sim_udid" override \
      --time "9:41" \
      --dataNetwork wifi \
      --wifiMode active \
      --wifiBars 3 \
      --cellularMode active \
      --cellularBars 4 \
      --batteryState charged \
      --batteryLevel 100
  else
    xcrun simctl status_bar "$sim_udid" override \
      --time "9:41" \
      --dataNetwork wifi \
      --wifiMode active \
      --wifiBars 3 \
      --batteryState charged \
      --batteryLevel 100
  fi

  echo "==> Installing NotifdexiOS.app"
  xcrun simctl install "$sim_udid" "$app_path"

  capture_screen() {
    local slug="$1"
    local tab="$2"
    local eyebrow="$3"
    local headline="$4"
    local subtitle="$5"
    local accent="$6"

    local raw_png="$raw_dir/${slug}.png"
    local raw_jpg="$raw_opaque_dir/${slug}.jpg"
    local framed_png="$framed_dir/${slug}.png"
    local framed_jpg="$framed_dir/${slug}.jpg"

    echo "==> Capturing ${out_slug}/${slug} (tab=${tab})"
    xcrun simctl terminate "$sim_udid" "$BUNDLE_ID" 2>/dev/null || true
    if [[ "$APPEARANCE" == "dark" ]]; then
      xcrun simctl launch "$sim_udid" "$BUNDLE_ID" --screenshot-demo --screenshot-tab "$tab" --screenshot-dark >/dev/null
    else
      xcrun simctl launch "$sim_udid" "$BUNDLE_ID" --screenshot-demo --screenshot-tab "$tab" >/dev/null
    fi

    if [[ "$include_cellular" == "true" ]]; then
      sleep 3
    else
      sleep 5
    fi
    xcrun simctl io "$sim_udid" screenshot "$raw_png" >/dev/null

    # Strip alpha channel for raw opaque export
    sips -s format jpeg -s formatOptions 95 "$raw_png" --out "$raw_jpg" >/dev/null

    # Render framed marketing card (exact expected_w x expected_h opaque PNG + JPEG)
    swift "$ROOT_DIR/tools/frame-ios-screenshots.swift" \
      --input "$raw_png" \
      ${backdrop_args[@]+"${backdrop_args[@]}"} \
      --width "$expected_w" \
      --height "$expected_h" \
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
      if [[ "$w" != "$expected_w" || "$h" != "$expected_h" || "$alpha" != "no" ]]; then
        echo "Error: Validation failed for $artifact (got ${w}x${h}, hasAlpha=${alpha}; expected ${expected_w}x${expected_h}, hasAlpha=no)" >&2
        exit 1
      fi
    done
    echo "    Verified ${expected_w}x${expected_h} opaque: $framed_png"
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

  xcrun simctl terminate "$sim_udid" "$BUNDLE_ID" 2>/dev/null || true
  xcrun simctl status_bar "$sim_udid" clear 2>/dev/null || true

  echo ""
  echo "All 5 App Store screenshots captured and verified for $sim_name!"
  echo "  Framed (upload-ready ${expected_w}x${expected_h} opaque PNG/JPG): $framed_dir"
  echo "  Raw opaque (${expected_w}x${expected_h} JPG):                     $raw_opaque_dir"
}

run_watch_capture() {
  local sim_name="$1"
  local out_slug="$2"
  local expected_w="$3"
  local expected_h="$4"

  local out_root="$ROOT_DIR/dist/app-store-screenshots/$out_slug"
  local raw_dir="$out_root/raw"
  local upload_dir="$out_root/upload-ready"

  mkdir -p "$raw_dir" "$upload_dir"

  echo "==> Resolving watchOS simulator: $sim_name"
  local sim_udid
  sim_udid="$(xcrun simctl list devices available | awk -v name="$sim_name" '
    index($0, name " (") > 0 {
      match($0, /\([0-9A-F-]+\)/)
      if (RSTART > 0) {
        print substr($0, RSTART + 1, RLENGTH - 2)
        exit
      }
    }
  ')"

  if [[ -z "$sim_udid" ]]; then
    echo "Error: Could not find an available watchOS simulator named '$sim_name'." >&2
    xcrun simctl list devices available >&2
    exit 1
  fi
  echo "    UDID: $sim_udid"

  echo "==> Building NotifdexWatch (Debug, watchOS Simulator)"
  xcodebuild \
    -project "$ROOT_DIR/ios/NotifdexiOS.xcodeproj" \
    -scheme NotifdexWatch \
    -configuration Debug \
    -destination "id=$sim_udid" \
    -derivedDataPath "$DERIVED_DATA" \
    build >/dev/null

  local app_path="$DERIVED_DATA/Build/Products/Debug-watchsimulator/NotifdexWatch.app"
  if [[ ! -d "$app_path" ]]; then
    echo "Error: Built watch app not found at $app_path" >&2
    exit 1
  fi

  echo "==> Booting watchOS simulator"
  xcrun simctl boot "$sim_udid" 2>/dev/null || true
  xcrun simctl bootstatus "$sim_udid" -b
  xcrun simctl status_bar "$sim_udid" override --time "9:41" 2>/dev/null || true

  echo "==> Installing NotifdexWatch.app"
  xcrun simctl install "$sim_udid" "$app_path"

  capture_watch_screen() {
    local slug="$1"
    local screen="$2"

    local raw_png="$raw_dir/${slug}.png"
    local out_png="$upload_dir/${slug}.png"
    local out_jpg="$upload_dir/${slug}.jpg"

    echo "==> Capturing ${out_slug}/${slug} (screen=${screen})"
    xcrun simctl terminate "$sim_udid" "$WATCH_BUNDLE_ID" 2>/dev/null || true
    xcrun simctl launch "$sim_udid" "$WATCH_BUNDLE_ID" --screenshot-demo --screenshot-screen "$screen" >/dev/null

    sleep 3
    xcrun simctl io "$sim_udid" screenshot "$raw_png" >/dev/null

    # Flatten onto opaque black sRGB canvas (App Store Connect rejects alpha on Watch screenshots)
    swift "$ROOT_DIR/tools/frame-ios-screenshots.swift" \
      --flatten-only \
      --input "$raw_png" \
      --output-png "$out_png" \
      --output-jpg "$out_jpg"

    for artifact in "$out_png" "$out_jpg"; do
      local w h alpha
      w="$(sips -g pixelWidth "$artifact" | awk '/pixelWidth:/{print $2}')"
      h="$(sips -g pixelHeight "$artifact" | awk '/pixelHeight:/{print $2}')"
      alpha="$(sips -g hasAlpha "$artifact" | awk '/hasAlpha:/{print $2}')"
      if [[ "$w" != "$expected_w" || "$h" != "$expected_h" || "$alpha" != "no" ]]; then
        echo "Error: Validation failed for $artifact (got ${w}x${h}, hasAlpha=${alpha}; expected ${expected_w}x${expected_h}, hasAlpha=no)" >&2
        exit 1
      fi
    done
    echo "    Verified ${expected_w}x${expected_h} opaque: $out_png"
  }

  capture_watch_screen "01-pulse" "pulse"
  capture_watch_screen "02-unread" "unread"
  capture_watch_screen "03-detail" "detail"
  capture_watch_screen "04-today" "today"

  xcrun simctl terminate "$sim_udid" "$WATCH_BUNDLE_ID" 2>/dev/null || true
  xcrun simctl status_bar "$sim_udid" clear 2>/dev/null || true

  echo ""
  echo "All 4 Apple Watch App Store screenshots captured and verified for $sim_name!"
  echo "  Upload-ready (${expected_w}x${expected_h} opaque PNG/JPG): $upload_dir"
  echo "  Raw PNG:                                                   $raw_dir"
}

case "$DEVICE_MODE" in
  iphone)
    run_device_capture "${NOTIFDEX_SIM_NAME:-iPhone 17}" "iphone-17" 1206 2622 true
    ;;
  ipad)
    run_device_capture "${NOTIFDEX_IPAD_SIM_NAME:-iPad Pro 13-inch (M5)}" "ipad-13" 2064 2752 false
    ;;
  watch)
    run_watch_capture "${NOTIFDEX_WATCH_SIM_NAME:-Apple Watch Series 12 (46mm)}" "watch-46mm" 416 496
    ;;
  all)
    run_device_capture "${NOTIFDEX_SIM_NAME:-iPhone 17}" "iphone-17" 1206 2622 true
    run_device_capture "${NOTIFDEX_IPAD_SIM_NAME:-iPad Pro 13-inch (M5)}" "ipad-13" 2064 2752 false
    run_watch_capture "${NOTIFDEX_WATCH_SIM_NAME:-Apple Watch Series 12 (46mm)}" "watch-46mm" 416 496
    ;;
  *)
    echo "Unknown --device mode '$DEVICE_MODE' (expected iphone, ipad, watch, or all)" >&2
    exit 2
    ;;
esac
