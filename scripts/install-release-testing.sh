#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Change this default, or set PROJECT_PATH when running the script for another app.
readonly PROJECT_PATH="${PROJECT_PATH:-"$SCRIPT_DIR/../Podcasts.xcodeproj"}"
readonly SCHEME="${SCHEME:-$(basename "$PROJECT_PATH" | sed -E 's/\.(xcodeproj|xcworkspace)$//')}"
readonly CFGUTIL="${CFGUTIL:-/Applications/Apple Configurator.app/Contents/MacOS/cfgutil}"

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
[[ -x "$CFGUTIL" ]] || fail "cfgutil not found at $CFGUTIL. Install Apple Configurator or set CFGUTIL."
command -v xcodebuild >/dev/null || fail "xcodebuild not found; install and select Xcode."

if [[ -n "${EXPORT_OPTIONS_PLIST:-}" ]]; then
    [[ -f "$EXPORT_OPTIONS_PLIST" ]] || fail "Export options not found: $EXPORT_OPTIONS_PLIST"
    method=$(/usr/libexec/PlistBuddy -c 'Print :method' "$EXPORT_OPTIONS_PLIST") || fail "Export options must specify a method."
    [[ "$method" == "release-testing" || "$method" == "ad-hoc" ]] || fail "Export method must be release-testing."
    destination=$(/usr/libexec/PlistBuddy -c 'Print :destination' "$EXPORT_OPTIONS_PLIST" 2>/dev/null || true)
    [[ -z "$destination" || "$destination" == "export" ]] || fail "Export destination must be export."
fi

device_list="$(mktemp -t pheeds-devices.XXXXXXXX)"
trap 'rm -f "$device_list"' EXIT
"$CFGUTIL" --format plist list > "$device_list"
devices=()
index=0
while ecid=$(/usr/libexec/PlistBuddy -c "Print :Devices:$index" "$device_list" 2>/dev/null); do
    devices+=("$ecid")
    index=$((index + 1))
done
(( ${#devices[@]} > 0 )) || fail "No devices found by Apple Configurator. Connect and trust your iPhone."

if [[ -z "${DEVICE_ECID:-}" ]]; then
    if (( ${#devices[@]} == 1 )); then
        DEVICE_ECID="${devices[0]}"
    else
        echo "Connected devices:"
        "$CFGUTIL" list
        [[ -t 0 ]] || fail "Set DEVICE_ECID when multiple devices are connected."
        read -r -p "Device ECID to install on: " DEVICE_ECID
    fi
fi
found=false
for ecid in "${devices[@]}"; do
    if [[ "$ecid" == "$DEVICE_ECID" ]]; then found=true; break; fi
done
[[ "$found" == true ]] || fail "Device ECID not found in Configurator's connected devices: $DEVICE_ECID"

dist_directory="$SCRIPT_DIR/../dist"
mkdir -p "$dist_directory"
dist_directory="$(cd "$dist_directory" && pwd)"
output_dir="$dist_directory/${SCHEME//\//-} $(date '+%Y-%m-%d %H-%M-%S')"
mkdir "$output_dir" || fail "Output directory already exists: $output_dir"
archive_path="$output_dir/App.xcarchive"
export_path="$output_dir"

if [[ -n "${EXPORT_OPTIONS_PLIST:-}" ]]; then
    export_options="$EXPORT_OPTIONS_PLIST"
else
    export_options="$output_dir/ExportOptions.plist"
    cat > "$export_options" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>destination</key><string>export</string>
    <key>method</key><string>release-testing</string>
    <key>signingStyle</key><string>automatic</string>
    <key>stripSwiftSymbols</key><true/>
    <key>thinning</key><string>&lt;none&gt;</string>
</dict>
</plist>
PLIST
fi

echo "Archiving $SCHEME to $archive_path"
xcodebuild "$project_arg" "$PROJECT_PATH" -scheme "$SCHEME" \
    -destination 'generic/platform=iOS' -archivePath "$archive_path" \
    -allowProvisioningUpdates archive

echo "Exporting Release Testing IPA to $export_path"
xcodebuild -exportArchive -archivePath "$archive_path" -exportPath "$export_path" \
    -exportOptionsPlist "$export_options" -allowProvisioningUpdates

shopt -s nullglob
ipas=("$export_path"/*.ipa)
(( ${#ipas[@]} == 1 )) || fail "Expected one IPA in $export_path; found ${#ipas[@]}."
echo "Installing ${ipas[0]} on $DEVICE_ECID"
"$CFGUTIL" --ecid "$DEVICE_ECID" install-app "${ipas[0]}"
echo "Installed. Archive and IPA are in $output_dir"
