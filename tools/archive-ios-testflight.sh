#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

mode="archive-only"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --archive-only)
            mode="archive-only"
            shift
            ;;
        --export-only)
            mode="export-only"
            shift
            ;;
        --upload)
            mode="upload"
            shift
            ;;
        --print-developer-dir)
            mode="print-developer-dir"
            shift
            ;;
        -h|--help)
            cat <<'USAGE'
Usage: bash tools/archive-ios-testflight.sh [--archive-only | --export-only | --upload | --print-developer-dir]

Environment overrides:
  DEVELOPER_DIR                   Explicit Xcode Developer directory (default: auto-select newest installed Xcode)
  NOTIFDEX_XCODE_SEARCH_DIR       Directory scanned for Xcode*.app when DEVELOPER_DIR is unset (default: /Applications)
  NOTIFDEX_REQUIRE_IOS_SDK_27     Set to 1 to fail if resolved iOS SDK is below 27.0
  NOTIFDEX_IOS_VERSION            CFBundleShortVersionString / MARKETING_VERSION (default: repo VERSION)
  NOTIFDEX_IOS_BUILD_NUMBER       CFBundleVersion / CURRENT_PROJECT_VERSION (default: git rev-list --count HEAD)
  NOTIFDEX_IOS_OUTPUT_DIR         Output directory (default: dist/ios)
  APP_STORE_CONNECT_API_KEY_PATH  Optional .p8 path for headless xcodebuild auth
  APP_STORE_CONNECT_API_KEY_ID    Optional 10-char ASC Key ID
  APP_STORE_CONNECT_API_ISSUER_ID Optional ASC Issuer UUID
USAGE
            exit 0
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

resolve_developer_dir() {
    if [[ -n "${DEVELOPER_DIR:-}" ]]; then
        printf '%s\n' "$DEVELOPER_DIR"
        return 0
    fi

    python3 - "${NOTIFDEX_XCODE_SEARCH_DIR:-/Applications}" <<'PY'
import plistlib
import re
import sys
from pathlib import Path

search_dir = Path(sys.argv[1])
fallback = Path("/Applications/Xcode.app/Contents/Developer")

def parse_version(text: str) -> tuple[int, ...]:
    nums = [int(n) for n in re.findall(r"\d+", text)]
    return tuple(nums) if nums else (0,)

candidates = []
if search_dir.is_dir():
    for app in sorted(search_dir.glob("Xcode*.app")):
        dev_dir = app / "Contents" / "Developer"
        if not dev_dir.is_dir():
            continue
        ver_str = ""
        info_plist = app / "Contents" / "Info.plist"
        if info_plist.is_file():
            try:
                info = plistlib.loads(info_plist.read_bytes())
                ver_str = str(info.get("CFBundleShortVersionString") or "")
            except Exception:
                ver_str = ""
        version_tuple = parse_version(ver_str or app.name)
        is_stable = 0 if "beta" in app.name.lower() else 1
        candidates.append((version_tuple, is_stable, app.name, dev_dir))

if candidates:
    candidates.sort()
    print(candidates[-1][3])
else:
    print(fallback)
PY
}

export DEVELOPER_DIR="$(resolve_developer_dir)"

if [[ "$mode" == "print-developer-dir" ]]; then
    printf '%s\n' "$DEVELOPER_DIR"
    exit 0
fi

default_version="$(tr -d '[:space:]' < VERSION 2>/dev/null || echo 0.3.0)"
version="${NOTIFDEX_IOS_VERSION:-$default_version}"
build_number="${NOTIFDEX_IOS_BUILD_NUMBER:-$(git rev-list --count HEAD)}"
output_dir="${NOTIFDEX_IOS_OUTPUT_DIR:-$PWD/dist/ios}"
archive_path="${output_dir}/NotifdexiOS.xcarchive"
export_dir="${output_dir}/export"
base_export_plist="$PWD/ios/ExportOptions-AppStore.plist"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Invalid NOTIFDEX_IOS_VERSION (must be major.minor.patch): $version" >&2
    exit 1
fi
if [[ ! "$build_number" =~ ^[0-9]+$ ]] || [[ "$build_number" == "0" ]]; then
    echo "Invalid NOTIFDEX_IOS_BUILD_NUMBER (must be a positive integer): $build_number" >&2
    exit 1
fi

echo "Using DEVELOPER_DIR=${DEVELOPER_DIR}"
xcodebuild -version || true
ios_sdk_version="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null || true)"
if [[ -n "$ios_sdk_version" ]]; then
    echo "Resolved iOS SDK version: ${ios_sdk_version}"
    ios_sdk_major="${ios_sdk_version%%.*}"
    if [[ "$ios_sdk_major" =~ ^[0-9]+$ ]] && (( ios_sdk_major < 27 )); then
        echo "Warning: Building with iOS ${ios_sdk_version} SDK (ITMS-90725 requires iOS 27 SDK / Xcode 27+ starting April 2027)." >&2
        if [[ "${NOTIFDEX_REQUIRE_IOS_SDK_27:-0}" == "1" ]]; then
            echo "Error: NOTIFDEX_REQUIRE_IOS_SDK_27=1 and iOS SDK is ${ios_sdk_version}." >&2
            exit 1
        fi
    fi
fi

mkdir -p "$output_dir"
rm -rf "$archive_path" "$export_dir"

auth_args=()
if [[ -n "${APP_STORE_CONNECT_API_KEY_PATH:-}" ]]; then
    if [[ -z "${APP_STORE_CONNECT_API_KEY_ID:-}" || -z "${APP_STORE_CONNECT_API_ISSUER_ID:-}" ]]; then
        echo "APP_STORE_CONNECT_API_KEY_ID and APP_STORE_CONNECT_API_ISSUER_ID are required when APP_STORE_CONNECT_API_KEY_PATH is set." >&2
        exit 1
    fi
    auth_args+=(
        -authenticationKeyPath "$APP_STORE_CONNECT_API_KEY_PATH"
        -authenticationKeyID "$APP_STORE_CONNECT_API_KEY_ID"
        -authenticationKeyIssuerID "$APP_STORE_CONNECT_API_ISSUER_ID"
    )
fi

for manifest in \
    ios/NotifdexiOS/PrivacyInfo.xcprivacy \
    ios/NotifdexWatch/PrivacyInfo.xcprivacy \
    ios/NotifdexWatchWidgets/PrivacyInfo.xcprivacy; do
    if [[ ! -f "$manifest" ]]; then
        echo "Required Privacy Manifest missing: $manifest" >&2
        exit 1
    fi
done

echo "Archiving NotifdexiOS ${version} (${build_number}) -> ${archive_path}"
xcodebuild \
    -project ios/NotifdexiOS.xcodeproj \
    -scheme NotifdexiOS \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -archivePath "$archive_path" \
    MARKETING_VERSION="$version" \
    CURRENT_PROJECT_VERSION="$build_number" \
    -allowProvisioningUpdates \
    ${auth_args+"${auth_args[@]}"} \
    archive

app_bundle="${archive_path}/Products/Applications/NotifdexiOS.app"
if [[ ! -d "$app_bundle" ]]; then
    echo "Expected archived app bundle not found: $app_bundle" >&2
    exit 1
fi

echo "Verifying archived NotifdexiOS.app metadata, privacy manifest, icon, and entitlements"
python3 - "$app_bundle" "$version" "$build_number" <<'PY'
import plistlib
import subprocess
import sys
from pathlib import Path

app = Path(sys.argv[1])
expected_version = sys.argv[2]
expected_build = sys.argv[3]

info = plistlib.loads((app / "Info.plist").read_bytes())
assert info.get("CFBundleIdentifier") == "com.notifdex.ios", f"Unexpected bundle ID: {info.get('CFBundleIdentifier')}"
assert info.get("CFBundleShortVersionString") == expected_version, f"Version mismatch: {info.get('CFBundleShortVersionString')} != {expected_version}"
assert info.get("CFBundleVersion") == expected_build, f"Build mismatch: {info.get('CFBundleVersion')} != {expected_build}"
min_os = str(info.get("MinimumOSVersion") or "")
min_os_tuple = tuple(int(p) for p in min_os.split(".") if p.isdigit())
assert min_os_tuple >= (27, 0), f"MinimumOSVersion must be >= 27.0 (got {min_os!r})"
assert info.get("ITSAppUsesNonExemptEncryption") is False, "ITSAppUsesNonExemptEncryption must be false"
assert "remote-notification" in (info.get("UIBackgroundModes") or []), "Missing remote-notification background mode"
assert len(info.get("UISupportedInterfaceOrientations~ipad") or []) == 4, "Expected all 4 iPad orientations"

privacy_file = app / "PrivacyInfo.xcprivacy"
assert privacy_file.is_file(), "PrivacyInfo.xcprivacy missing from archived app bundle"
privacy = plistlib.loads(privacy_file.read_bytes())
assert privacy.get("NSPrivacyTracking") is False, "NSPrivacyTracking must be false"
assert privacy.get("NSPrivacyCollectedDataTypes") == [], "iOS NSPrivacyCollectedDataTypes must be empty"
ios_api_reasons = {
    entry.get("NSPrivacyAccessedAPIType"): set(entry.get("NSPrivacyAccessedAPITypeReasons") or [])
    for entry in (privacy.get("NSPrivacyAccessedAPITypes") or [])
}
assert "C617.1" in ios_api_reasons.get("NSPrivacyAccessedAPICategoryFileTimestamp", set()), (
    "iOS PrivacyInfo.xcprivacy missing FileTimestamp reason C617.1"
)
assert {"CA92.1", "1C8F.1"}.issubset(ios_api_reasons.get("NSPrivacyAccessedAPICategoryUserDefaults", set())), (
    "iOS PrivacyInfo.xcprivacy missing UserDefaults reasons CA92.1 / 1C8F.1"
)

assert (app / "Assets.car").is_file(), "Compiled Assets.car (AppIcon) missing from archived app bundle"

ent_out = subprocess.check_output(
    ["codesign", "-d", "--entitlements", ":-", str(app)],
    stderr=subprocess.DEVNULL,
    text=True,
)
assert "iCloud.com.notifdex.shared" in ent_out, "Archived app missing iCloud.com.notifdex.shared entitlement"
assert "aps-environment" in ent_out, "Archived app missing aps-environment entitlement"

watch_app = app / "Watch" / "NotifdexWatch.app"
assert watch_app.is_dir(), f"Embedded Watch app missing: {watch_app}"
watch_info = plistlib.loads((watch_app / "Info.plist").read_bytes())
assert watch_info.get("CFBundleIdentifier") == "com.notifdex.ios.watchkitapp", (
    f"Unexpected Watch bundle ID: {watch_info.get('CFBundleIdentifier')}"
)
assert watch_info.get("CFBundleShortVersionString") == expected_version, (
    f"Watch version mismatch: {watch_info.get('CFBundleShortVersionString')} != {expected_version}"
)
assert watch_info.get("CFBundleVersion") == expected_build, (
    f"Watch build mismatch: {watch_info.get('CFBundleVersion')} != {expected_build}"
)
assert watch_info.get("WKApplication") is True, "Watch Info.plist missing WKApplication=true"
assert watch_info.get("WKCompanionAppBundleIdentifier") == "com.notifdex.ios", (
    f"Unexpected WKCompanionAppBundleIdentifier: {watch_info.get('WKCompanionAppBundleIdentifier')}"
)
watch_privacy_file = watch_app / "PrivacyInfo.xcprivacy"
assert watch_privacy_file.is_file(), "PrivacyInfo.xcprivacy missing from embedded Watch app"
watch_privacy = plistlib.loads(watch_privacy_file.read_bytes())
assert watch_privacy.get("NSPrivacyTracking") is False, "Watch NSPrivacyTracking must be false"
assert watch_privacy.get("NSPrivacyCollectedDataTypes") == [], "Watch NSPrivacyCollectedDataTypes must be empty"
watch_api_reasons = {
    entry.get("NSPrivacyAccessedAPIType"): set(entry.get("NSPrivacyAccessedAPITypeReasons") or [])
    for entry in (watch_privacy.get("NSPrivacyAccessedAPITypes") or [])
}
assert "C617.1" in watch_api_reasons.get("NSPrivacyAccessedAPICategoryFileTimestamp", set()), (
    "Watch PrivacyInfo.xcprivacy missing FileTimestamp reason C617.1"
)
assert {"CA92.1", "1C8F.1"}.issubset(watch_api_reasons.get("NSPrivacyAccessedAPICategoryUserDefaults", set())), (
    "Watch PrivacyInfo.xcprivacy missing UserDefaults reasons CA92.1 / 1C8F.1"
)
assert (watch_app / "Assets.car").is_file(), "Compiled Assets.car missing from embedded Watch app"
watch_ent = subprocess.check_output(
    ["codesign", "-d", "--entitlements", ":-", str(watch_app)],
    stderr=subprocess.DEVNULL,
    text=True,
)
assert "iCloud.com.notifdex.shared" in watch_ent, "Embedded Watch app missing iCloud.com.notifdex.shared entitlement"
assert "group.com.notifdex.watch" in watch_ent, "Embedded Watch app missing group.com.notifdex.watch entitlement"
assert "aps-environment" in watch_ent, "Embedded Watch app missing aps-environment entitlement"

widget_appex = watch_app / "PlugIns" / "NotifdexWatchWidgets.appex"
assert widget_appex.is_dir(), f"Embedded Watch widget extension missing: {widget_appex}"
widget_info = plistlib.loads((widget_appex / "Info.plist").read_bytes())
assert widget_info.get("CFBundleIdentifier") == "com.notifdex.ios.watchkitapp.widgets", (
    f"Unexpected Watch widget bundle ID: {widget_info.get('CFBundleIdentifier')}"
)
assert widget_info.get("CFBundleShortVersionString") == expected_version, (
    f"Watch widget version mismatch: {widget_info.get('CFBundleShortVersionString')} != {expected_version}"
)
assert widget_info.get("CFBundleVersion") == expected_build, (
    f"Watch widget build mismatch: {widget_info.get('CFBundleVersion')} != {expected_build}"
)
assert (widget_info.get("NSExtension") or {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension", (
    "Watch widget extension missing com.apple.widgetkit-extension"
)
widget_privacy_file = widget_appex / "PrivacyInfo.xcprivacy"
assert widget_privacy_file.is_file(), "PrivacyInfo.xcprivacy missing from embedded Watch widget extension"
widget_privacy = plistlib.loads(widget_privacy_file.read_bytes())
assert widget_privacy.get("NSPrivacyTracking") is False, "Watch widget NSPrivacyTracking must be false"
assert widget_privacy.get("NSPrivacyCollectedDataTypes") == [], "Watch widget NSPrivacyCollectedDataTypes must be empty"
widget_api_reasons = {
    entry.get("NSPrivacyAccessedAPIType"): set(entry.get("NSPrivacyAccessedAPITypeReasons") or [])
    for entry in (widget_privacy.get("NSPrivacyAccessedAPITypes") or [])
}
assert "1C8F.1" in widget_api_reasons.get("NSPrivacyAccessedAPICategoryUserDefaults", set()), (
    "Watch widget PrivacyInfo.xcprivacy missing UserDefaults reason 1C8F.1"
)
widget_ent = subprocess.check_output(
    ["codesign", "-d", "--entitlements", ":-", str(widget_appex)],
    stderr=subprocess.DEVNULL,
    text=True,
)
assert "group.com.notifdex.watch" in widget_ent, "Embedded Watch widget missing group.com.notifdex.watch entitlement"

print(
    f"Verified archive bundle: {info['CFBundleIdentifier']} "
    f"v{info['CFBundleShortVersionString']} ({info['CFBundleVersion']}) + "
    f"{watch_info['CFBundleIdentifier']} + {widget_info['CFBundleIdentifier']}, "
    f"PrivacyInfo.xcprivacy present, Assets.car present, CloudKit + App Group + APNs entitlements embedded."
)
PY

if [[ "$mode" == "archive-only" ]]; then
    echo "Archive verified at: $archive_path"
    exit 0
fi

export_plist="$(mktemp -t notifdex-export-options).plist"
trap 'rm -f "$export_plist"' EXIT
cp "$base_export_plist" "$export_plist"
if [[ "$mode" == "upload" ]]; then
    plutil -replace destination -string upload "$export_plist"
    echo "Exporting and uploading NotifdexiOS ${version} (${build_number}) to App Store Connect / TestFlight"
else
    plutil -replace destination -string export "$export_plist"
    echo "Exporting App Store Connect IPA to ${export_dir}"
fi

xcodebuild \
    -exportArchive \
    -archivePath "$archive_path" \
    -exportPath "$export_dir" \
    -exportOptionsPlist "$export_plist" \
    -allowProvisioningUpdates \
    ${auth_args+"${auth_args[@]}"}

if [[ "$mode" == "export-only" ]]; then
    ipa_path="${export_dir}/NotifdexiOS.ipa"
    if [[ -f "$ipa_path" ]]; then
        echo "Exported IPA: $ipa_path"
    fi
fi
