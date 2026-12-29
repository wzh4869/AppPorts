#!/bin/bash
set -euo pipefail

# Build Contents/PlugIns/AppPortsFinderSync.appex as a universal app extension
# before Xcode embeds PlugIns (without CodeSignOnCopy so sandbox entitlements stay intact).
ext_source="$SRCROOT/Tools/FinderSync/FinderSyncExtension.swift"
ext_filter="$SRCROOT/AppPorts/Services/FinderSyncCandidateFilter.swift"
ext_plist="$SRCROOT/Tools/FinderSync/Info.plist"
ext_entitlements="$SRCROOT/Tools/FinderSync/FinderSync.entitlements"
ext_strings_catalog="$SRCROOT/AppPorts/ServicesMenu.xcstrings"
ext_output="$SCRIPT_OUTPUT_FILE_0"
ext_work="$SCRIPT_OUTPUT_FILE_1"

rm -rf "$ext_output"
mkdir -p "$ext_work" "$ext_output/Contents/MacOS" "$ext_output/Contents/Resources"

cp "$ext_plist" "$ext_output/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${MARKETING_VERSION:-2.7.2}" "$ext_output/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${CURRENT_PROJECT_VERSION:-183}" "$ext_output/Contents/Info.plist"

for ext_arch in arm64 x86_64; do
  xcrun --sdk macosx swiftc \
    -parse-as-library \
    -application-extension \
    -framework Cocoa \
    -framework FinderSync \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -target "$ext_arch-apple-macos${MACOSX_DEPLOYMENT_TARGET:-12.0}" \
    -sdk "$SDKROOT" \
    -module-cache-path "$ext_work/ModuleCache" \
    -O "$ext_filter" "$ext_source" \
    -o "$ext_work/$ext_arch"
done

xcrun lipo -create \
  "$ext_work/arm64" \
  "$ext_work/x86_64" \
  -output "$ext_output/Contents/MacOS/AppPortsFinderSync"
chmod 755 "$ext_output/Contents/MacOS/AppPortsFinderSync"

python3 - "$ext_strings_catalog" "$ext_output/Contents/Resources" <<'EOF'
import json, pathlib, sys

catalog_path = pathlib.Path(sys.argv[1])
resources_dir = pathlib.Path(sys.argv[2])
data = json.loads(catalog_path.read_text(encoding="utf-8"))
strings = data.get("strings", {})

by_locale = {}
for key, entry in strings.items():
    for locale, node in entry.get("localizations", {}).items():
        value = node.get("stringUnit", {}).get("value")
        if value:
            by_locale.setdefault(locale, {})[key] = value

def escape_strings(s):
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")

for locale, mapping in sorted(by_locale.items()):
    lproj = resources_dir / f"{locale}.lproj"
    lproj.mkdir(parents=True, exist_ok=True)
    lines = [f'"{escape_strings(k)}" = "{escape_strings(v)}";' for k, v in sorted(mapping.items())]
    (lproj / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")

if "en" in by_locale:
    base_dir = resources_dir / "Base.lproj"
    base_dir.mkdir(parents=True, exist_ok=True)
    lines = [f'"{escape_strings(k)}" = "{escape_strings(v)}";' for k, v in sorted(by_locale["en"].items())]
    (base_dir / "Localizable.strings").write_text("\n".join(lines) + "\n", encoding="utf-8")
EOF

if [[ "${CODE_SIGNING_ALLOWED:-NO}" == "YES" && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
  codesign_args=(--force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --entitlements "$ext_entitlements" --options runtime)
  if [[ "${EXPANDED_CODE_SIGN_IDENTITY_NAME:-}" == *"Developer ID"* ]]; then
    codesign_args+=(--timestamp)
  else
    codesign_args+=(--timestamp=none)
  fi
  /usr/bin/codesign "${codesign_args[@]}" "$ext_output"
fi
