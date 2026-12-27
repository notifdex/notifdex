#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

default_version="$(tr -d '[:space:]' < VERSION 2>/dev/null || echo 0.3.0)"
notifdex_version="${NOTIFDEX_VERSION:-$default_version}"
notifdex_build_number="${NOTIFDEX_BUILD_NUMBER:-1}"
notifdex_signing_identity="${NOTIFDEX_SIGNING_IDENTITY:-}"
notifdex_expected_team_id="${NOTIFDEX_EXPECTED_TEAM_ID:-}"
notifdex_provisioning_profile="${NOTIFDEX_PROVISIONING_PROFILE:-}"
notifdex_entitlements="${NOTIFDEX_ENTITLEMENTS:-Resources/NotifdexMac.entitlements}"

if [[ ! "$notifdex_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$ ]]; then
    echo "Invalid NOTIFDEX_VERSION: $notifdex_version" >&2
    exit 1
fi

if [[ ! "$notifdex_build_number" =~ ^[0-9]+$ ]] || [[ "$notifdex_build_number" == "0" ]]; then
    echo "Invalid NOTIFDEX_BUILD_NUMBER (must be a positive integer): $notifdex_build_number" >&2
    exit 1
fi

notifdex_skip_build="${NOTIFDEX_SKIP_BUILD:-0}"
swift_build_flags=()
if [[ -n "${NOTIFDEX_SWIFT_BUILD_FLAGS:-}" ]]; then
    read -r -a swift_build_flags <<< "${NOTIFDEX_SWIFT_BUILD_FLAGS}"
fi

if [[ "${NOTIFDEX_UNIVERSAL:-0}" == "1" ]]; then
    if [[ "$notifdex_skip_build" == "1" ]]; then
        echo "NOTIFDEX_SKIP_BUILD=1 is only supported for native builds (NOTIFDEX_UNIVERSAL=0)." >&2
        exit 1
    fi
    notifdex_slice_dir="$PWD/.build/notifdex-universal-slices"
    rm -rf "$notifdex_slice_dir"
    mkdir -p "$notifdex_slice_dir/arm64" "$notifdex_slice_dir/x86_64"

    swift build -c release --arch arm64 ${swift_build_flags[@]+"${swift_build_flags[@]}"}
    notifdex_arm_dir="$(swift build -c release --arch arm64 ${swift_build_flags[@]+"${swift_build_flags[@]}"} --show-bin-path)"
    cp "$notifdex_arm_dir/Notifdex" "$notifdex_arm_dir/notifdex-cli" "$notifdex_arm_dir/notifdex-mcp" "$notifdex_slice_dir/arm64/"

    swift build -c release --arch x86_64 ${swift_build_flags[@]+"${swift_build_flags[@]}"}
    notifdex_intel_dir="$(swift build -c release --arch x86_64 ${swift_build_flags[@]+"${swift_build_flags[@]}"} --show-bin-path)"
    cp "$notifdex_intel_dir/Notifdex" "$notifdex_intel_dir/notifdex-cli" "$notifdex_intel_dir/notifdex-mcp" "$notifdex_slice_dir/x86_64/"

    notifdex_bin_dir="$PWD/.build/notifdex-universal"
    mkdir -p "$notifdex_bin_dir"
    lipo -create "$notifdex_slice_dir/arm64/Notifdex" "$notifdex_slice_dir/x86_64/Notifdex" -output "$notifdex_bin_dir/Notifdex"
    lipo -create "$notifdex_slice_dir/arm64/notifdex-cli" "$notifdex_slice_dir/x86_64/notifdex-cli" -output "$notifdex_bin_dir/notifdex-cli"
    lipo -create "$notifdex_slice_dir/arm64/notifdex-mcp" "$notifdex_slice_dir/x86_64/notifdex-mcp" -output "$notifdex_bin_dir/notifdex-mcp"
    rm -rf "$notifdex_slice_dir"
else
    if [[ "$notifdex_skip_build" != "1" ]]; then
        swift build -c release ${swift_build_flags[@]+"${swift_build_flags[@]}"}
    fi
    notifdex_bin_dir="$(swift build -c release ${swift_build_flags[@]+"${swift_build_flags[@]}"} --show-bin-path)"
    for required_bin in Notifdex notifdex-cli notifdex-mcp; do
        if [[ ! -x "$notifdex_bin_dir/$required_bin" ]]; then
            echo "Missing pre-built release binary: $notifdex_bin_dir/$required_bin" >&2
            exit 1
        fi
    done
fi

notifdex_app_dir="$PWD/dist/Notifdex.app"
rm -rf "$notifdex_app_dir"
mkdir -p "$notifdex_app_dir/Contents/MacOS" "$notifdex_app_dir/Contents/Helpers" "$notifdex_app_dir/Contents/Resources"
install -m 755 "$notifdex_bin_dir/Notifdex" "$notifdex_app_dir/Contents/MacOS/Notifdex"
install -m 755 "$notifdex_bin_dir/notifdex-cli" "$notifdex_app_dir/Contents/Helpers/notifdex"
install -m 755 "$notifdex_bin_dir/notifdex-mcp" "$notifdex_app_dir/Contents/Helpers/notifdex-mcp"
cp Sources/NotifdexCore/*.sql "$notifdex_app_dir/Contents/Resources/"
cp -R templates "$notifdex_app_dir/Contents/Resources/"

if [[ -f Resources/Icons/AppIcon.png ]]; then
    cp Resources/Icons/AppIcon.png "$notifdex_app_dir/Contents/Resources/AppIcon.png"
    notifdex_iconset="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$notifdex_iconset"
    for sz in 16 32 128 256 512; do
        sips -z "$sz" "$sz" Resources/Icons/AppIcon.png --out "$notifdex_iconset/icon_${sz}x${sz}.png" >/dev/null
        sz2=$((sz * 2))
        sips -z "$sz2" "$sz2" Resources/Icons/AppIcon.png --out "$notifdex_iconset/icon_${sz}x${sz}@2x.png" >/dev/null
    done
    iconutil -c icns "$notifdex_iconset" -o "$notifdex_app_dir/Contents/Resources/AppIcon.icns"
    rm -rf "$(dirname "$notifdex_iconset")"
fi

cat > "$notifdex_app_dir/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>Notifdex</string>
    <key>CFBundleDisplayName</key><string>Notifdex</string>
    <key>CFBundleIdentifier</key><string>com.notifdex.mac</string>
    <key>CFBundleExecutable</key><string>Notifdex</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${notifdex_version}</string>
    <key>CFBundleVersion</key><string>${notifdex_build_number}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>Notifdex reads your calendars on-device so you can view upcoming iCloud, Google, and Outlook events alongside your follow-ups.</string>
    <key>NSCalendarsUsageDescription</key><string>Notifdex reads your calendars on-device so you can view upcoming iCloud, Google, and Outlook events alongside your follow-ups.</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSContactsUsageDescription</key><string>Notifdex optionally reads Apple Contacts locally to sync chosen contacts into People and evaluate contact-based notification hide rules.</string>
</dict></plist>
PLIST

if [[ -n "$notifdex_signing_identity" ]]; then
    codesign_extra_args=()
    effective_entitlements=""
    if [[ -n "$notifdex_provisioning_profile" ]]; then
        if [[ ! -f "$notifdex_provisioning_profile" ]]; then
            echo "Provisioning profile not found: $notifdex_provisioning_profile" >&2
            exit 1
        fi
        if [[ ! -f "$notifdex_entitlements" ]]; then
            echo "Entitlements file not found: $notifdex_entitlements" >&2
            exit 1
        fi

        effective_entitlements="$(mktemp -t notifdex-entitlements).plist"
        profile_xml="$(mktemp -t notifdex-profile).plist"
        trap 'rm -f "${effective_entitlements:-}" "${profile_xml:-}"' EXIT
        security cms -D -i "$notifdex_provisioning_profile" > "$profile_xml"

        python3 - "$profile_xml" "$notifdex_entitlements" "$effective_entitlements" <<'PY'
import plistlib
import sys

profile_path, ent_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
profile = plistlib.loads(open(profile_path, "rb").read())
profile_ent = profile.get("Entitlements", {})
requested = plistlib.loads(open(ent_path, "rb").read())

req_app_id = requested.get("com.apple.application-identifier")
prof_app_id = profile_ent.get("com.apple.application-identifier")
if req_app_id and prof_app_id and prof_app_id != req_app_id and not prof_app_id.endswith(".*"):
    raise SystemExit(
        f"Provisioning profile app ID ({prof_app_id}) does not match entitlements ({req_app_id})"
    )

req_env = requested.get("com.apple.developer.icloud-container-environment")
prof_env = profile_ent.get("com.apple.developer.icloud-container-environment")
if req_env:
    allowed_envs = [prof_env] if isinstance(prof_env, str) else list(prof_env or [])
    if req_env not in allowed_envs:
        raise SystemExit(
            f"Provisioning profile does not authorize CloudKit environment '{req_env}' (profile allows: {allowed_envs})"
        )

req_containers = requested.get("com.apple.developer.icloud-container-identifiers") or []
prof_containers = profile_ent.get("com.apple.developer.icloud-container-identifiers")
if req_containers:
    allowed_containers = [prof_containers] if isinstance(prof_containers, str) else list(prof_containers or [])
    if "*" not in allowed_containers:
        missing = [c for c in req_containers if c not in allowed_containers]
        if missing:
            raise SystemExit(
                f"Provisioning profile missing CloudKit container(s): {missing} (profile allows: {allowed_containers})"
            )

# Automatically include macOS APNs entitlement if the provisioning profile explicitly grants it.
# macOS provisioning profiles use `com.apple.developer.aps-environment` (iOS uses `aps-environment`).
aps_label = "none"
for aps_key in ("com.apple.developer.aps-environment", "aps-environment"):
    prof_aps = profile_ent.get(aps_key)
    if isinstance(prof_aps, str) and prof_aps:
        if aps_key not in requested:
            requested[aps_key] = prof_aps
        aps_label = f"{aps_key}={requested[aps_key]}"
        break

with open(out_path, "wb") as f:
    plistlib.dump(requested, f, fmt=plistlib.FMT_XML)

print(
    f"Verified provisioning profile '{profile.get('Name', 'unknown')}': "
    f"app-id={prof_app_id}, icloud-env={req_env}, containers={req_containers}, "
    f"aps={aps_label}"
)
PY

        cp "$notifdex_provisioning_profile" "$notifdex_app_dir/Contents/embedded.provisionprofile"
        codesign_extra_args+=(--entitlements "$effective_entitlements")
        echo "Signing $notifdex_app_dir with CloudKit provisioning profile + entitlements"
    else
        effective_entitlements="$(mktemp -t notifdex-hardened-entitlements).plist"
        trap 'rm -f "${effective_entitlements:-}"' EXIT
        cat > "$effective_entitlements" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>com.apple.security.personal-information.addressbook</key><true/>
    <key>com.apple.security.personal-information.calendars</key><true/>
</dict></plist>
ENT
        codesign_extra_args+=(--entitlements "$effective_entitlements")
        echo "Signing $notifdex_app_dir with Developer ID identity (hardened runtime + contacts & calendars entitlements + timestamp)"
    fi
    # Sign bundled CLI / MCP helpers inside-out before signing the outer .app bundle.
    for helper in "$notifdex_app_dir/Contents/Helpers/notifdex" "$notifdex_app_dir/Contents/Helpers/notifdex-mcp"; do
        codesign \
            --force \
            --options runtime \
            --timestamp \
            --sign "$notifdex_signing_identity" \
            "$helper"
    done
    codesign \
        --force \
        --options runtime \
        --timestamp \
        --sign "$notifdex_signing_identity" \
        --identifier com.notifdex.mac \
        ${codesign_extra_args[@]+"${codesign_extra_args[@]}"} \
        "$notifdex_app_dir"
    codesign --verify --deep --strict --verbose=2 "$notifdex_app_dir"

    if [[ -n "$notifdex_expected_team_id" ]]; then
        designated_req="$(codesign -d -r - "$notifdex_app_dir" 2>&1)"
        if ! grep -Fq 'identifier "com.notifdex.mac"' <<<"$designated_req"; then
            echo "Designated requirement missing bundle identifier com.notifdex.mac" >&2
            echo "$designated_req" >&2
            exit 1
        fi
        if ! grep -Fq "subject.OU] = ${notifdex_expected_team_id}" <<<"$designated_req"; then
            echo "Designated requirement missing expected Team ID ${notifdex_expected_team_id}" >&2
            echo "$designated_req" >&2
            exit 1
        fi
    fi
else
    for helper in "$notifdex_app_dir/Contents/Helpers/notifdex" "$notifdex_app_dir/Contents/Helpers/notifdex-mcp"; do
        codesign --force --sign - "$helper"
    done
    codesign --force --sign - --identifier com.notifdex.mac "$notifdex_app_dir"
    codesign --verify --deep --strict "$notifdex_app_dir"
fi

echo "Checking packaged SQLite resources and replay behavior"
"$notifdex_app_dir/Contents/MacOS/Notifdex" --self-check
"$notifdex_app_dir/Contents/Helpers/notifdex" metadata --json >/dev/null
echo "Built $notifdex_app_dir (version $notifdex_version, build $notifdex_build_number)"
