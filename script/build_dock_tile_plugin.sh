#!/bin/bash
set -euo pipefail

# Build Contents/PlugIns/DockTilePlugin.plugin as a universal MH_BUNDLE before Xcode embeds PlugIns.
plugin_source="$SRCROOT/Tools/DockTilePlugin/DockTilePlugin.swift"
plugin_plist="$SRCROOT/Tools/DockTilePlugin/Info.plist"
plugin_output="$SCRIPT_OUTPUT_FILE_0"
plugin_work="$SCRIPT_OUTPUT_FILE_1"

mkdir -p "$plugin_work" "$plugin_output/Contents/MacOS"
cp "$plugin_plist" "$plugin_output/Contents/Info.plist"

for plugin_arch in arm64 x86_64; do
  xcrun --sdk macosx swiftc \
    -parse-as-library \
    -Xlinker -bundle \
    -target "$plugin_arch-apple-macos${MACOSX_DEPLOYMENT_TARGET:-12.0}" \
    -sdk "$SDKROOT" \
    -module-cache-path "$plugin_work/ModuleCache" \
    -O "$plugin_source" \
    -o "$plugin_work/$plugin_arch"
done

xcrun lipo -create \
  "$plugin_work/arm64" \
  "$plugin_work/x86_64" \
  -output "$plugin_output/Contents/MacOS/DockTilePlugin"
chmod 755 "$plugin_output/Contents/MacOS/DockTilePlugin"
