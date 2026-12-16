#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly PROJECT_PATH="${PROJECT_PATH:-"$SCRIPT_DIR/../Podcasts.xcodeproj"}"
readonly SCHEME="${SCHEME:-$(basename "$PROJECT_PATH" | sed -E 's/\.(xcodeproj|xcworkspace)$//')}"

fail() {
    echo "Error: $*" >&2
    exit 1
}

case "$PROJECT_PATH" in
    *.xcodeproj) project_arg=-project ;;
    *.xcworkspace) project_arg=-workspace ;;
    *) fail "PROJECT_PATH must point to an .xcodeproj or .xcworkspace." ;;
esac
[[ -d "$PROJECT_PATH" ]] || fail "Project not found: $PROJECT_PATH"
command -v xcodebuild >/dev/null || fail "xcodebuild not found; install and select Xcode."
command -v python3 >/dev/null || fail "python3 not found; install and select Xcode."

if [[ -n "${EXPORT_OPTIONS_PLIST:-}" ]]; then
    fail "EXPORT_OPTIONS_PLIST is not used for direct builds. Unset it to continue."
fi

device_list="$(mktemp -t podcasts-devices.XXXXXXXX)"
build_settings="$(mktemp -t podcasts-settings.XXXXXXXX)"
trap 'rm -f "$device_list" "$build_settings"' EXIT

xcrun devicectl list devices --quiet --json-output "$device_list"
device_id="$(python3 - "$device_list" "${DEVICE:-}" "${DEVICE_ECID:-}" <<'PY'
import json
import sys

with open(sys.argv[1]) as source:
    devices = json.load(source)["result"]["devices"]

available = []
for device in devices:
    properties = device.get("properties", {})
    hardware = properties.get("hardware", {})
    if (hardware.get("platform") == "iOS"
            and hardware.get("reality") == "physical"
            and properties.get("connection", {}).get("state") == "connected"):
        available.append((hardware, properties.get("state", {}).get("name", "iPhone")))

requested, ecid = sys.argv[2:]
if requested and ecid:
    sys.exit("Error: Set DEVICE or DEVICE_ECID, not both.")
if ecid:
    try:
        ecid_value = int(ecid, 0)
    except ValueError:
        sys.exit("Error: DEVICE_ECID must be a decimal or 0x-prefixed ECID.")
    available = [(hardware, name) for hardware, name in available
                 if hardware.get("ecid") == ecid_value]
elif requested:
    available = [(hardware, name) for hardware, name in available
                 if requested in (hardware.get("udid"), name)]

if len(available) != 1:
    if not available:
        sys.exit("Error: No matching connected iPhone. Connect and trust your iPhone.")
    print("Error: Multiple iPhones connected. Set DEVICE to a UDID:", file=sys.stderr)
    for hardware, name in available:
        print(f"  {name}: {hardware['udid']}", file=sys.stderr)
    sys.exit(1)
print(available[0][0]["udid"])
PY
)"

build_args=("$project_arg" "$PROJECT_PATH" -scheme "$SCHEME" -configuration Release
    -destination "platform=iOS,id=$device_id" -allowProvisioningUpdates)

xcodebuild "${build_args[@]}" -showBuildSettings -json > "$build_settings"
app_path="$(python3 - "$build_settings" "$SCHEME" <<'PY'
import json
import os
import sys

with open(sys.argv[1]) as source:
    targets = json.load(source)
apps = [target for target in targets
        if target["buildSettings"].get("PRODUCT_TYPE") == "com.apple.product-type.application"]
matching = [target for target in apps if target.get("target") == sys.argv[2]]
if len(matching) == 1:
    apps = matching
if len(apps) != 1:
    sys.exit("Error: Could not identify a single application target in the scheme.")
settings = apps[0]["buildSettings"]
print(os.path.join(settings["TARGET_BUILD_DIR"], settings["FULL_PRODUCT_NAME"]))
PY
)"

echo "Building $SCHEME (Release) for $device_id"
xcodebuild "${build_args[@]}" build
[[ -d "$app_path" ]] || fail "Built app not found: $app_path"
echo "Installing $app_path on $device_id"
xcrun devicectl device install app --device "$device_id" "$app_path"
echo "Installed. No archive or IPA was created."
