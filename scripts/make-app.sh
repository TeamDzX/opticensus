#!/bin/sh
# Build the menu-bar app and wrap it as OptiCensus.app.
#   scripts/make-app.sh            -> build/OptiCensus.app (Intel + Apple silicon, ad-hoc signed)
#   scripts/make-app.sh --debug    -> the same from a debug build for this Mac only (quick)
# Ad-hoc signing runs on this Mac only. To give the app to anyone else:
#   SIGN_ID="Developer ID Application: NAME (TEAM)" scripts/make-app.sh
#       signs it with the hardened runtime and makes build/OptiCensus-VERSION.zip
#   SIGN_ID=... NOTARY_PROFILE=name scripts/make-app.sh
#       also has Apple notarise it, staples the ticket and remakes the zip.
#       The profile is made once, by the account's owner:
#       xcrun notarytool store-credentials name --apple-id ... --team-id ...
set -eu
cd "$(dirname "$0")/.."

version=$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' Sources/OptiCensusCore/Product.swift)
if [ "${1:-}" = "--debug" ]; then
  swift build --product OptiCensusBar
  swift build --product opticensus
  bin=$(swift build --show-bin-path)
else
  swift build -c release --arch arm64 --arch x86_64 --product OptiCensusBar
  swift build -c release --arch arm64 --arch x86_64 --product opticensus
  bin=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)
fi

app=build/OptiCensus.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin/OptiCensusBar" "$app/Contents/MacOS/OptiCensus"
# The command-line tool rides along, so the app is all anyone needs to install.
# In Helpers, not beside the app's own program: on a Mac's usual disk
# "opticensus" and "OptiCensus" are one name, and the copy replaced the app.
cp "$bin/opticensus" "$app/Contents/Helpers/opticensus"

# The icon, from the site's 1024 px artwork.
if [ -f site/assets/icon.png ]; then
  set=build/OptiCensus.iconset; rm -rf "$set"; mkdir -p "$set"
  for s in 16 32 128 256 512; do
    sips -z $s $s site/assets/icon.png --out "$set/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2)); sips -z $d $d site/assets/icon.png --out "$set/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o "$app/Contents/Resources/OptiCensus.icns"
  rm -rf "$set"
fi

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>OptiCensus</string>
  <key>CFBundleDisplayName</key><string>OptiCensus</string>
  <key>CFBundleIdentifier</key><string>com.opticell-limited.opticensus</string>
  <key>CFBundleExecutable</key><string>OptiCensus</string>
  <key>CFBundleIconFile</key><string>OptiCensus</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Opticell Limited</string>
</dict>
</plist>
PLIST

if [ -n "${SIGN_ID:-}" ]; then
  zip="build/OptiCensus-$version.zip"
  # Inside out: the tool first, then the app around it.
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$app/Contents/Helpers/opticensus"
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$app"
  codesign --verify --deep --strict "$app"
  rm -f "$zip"; ditto -c -k --keepParent "$app" "$zip"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    rm -f "$zip"; ditto -c -k --keepParent "$app" "$zip"
    spctl --assess --type execute -v "$app"
    echo "Built, signed and notarised $app ($version) -> $zip"
  else
    echo "Built and signed $app ($version) -> $zip (not notarised: set NOTARY_PROFILE)"
  fi
else
  codesign --force --deep --sign - "$app"
  codesign --verify --deep "$app" && echo "Built $app ($version), ad-hoc signed"
fi
