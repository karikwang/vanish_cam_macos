#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
outdir="${1:-$PWD/build}"
mkdir -p "$outdir"
stage="$(mktemp -d "$outdir/preview.XXXXXX")"
bundle="$stage/VanishCam Preview.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

swiftc -swift-version 5 -O -D PREVIEW_BUILD -target "$(uname -m)-apple-macosx13.0" \
    -module-cache-path "${TMPDIR:-/tmp}/vanishcam-modules" \
    Shared/*.swift App/*.swift -o "$contents/MacOS/VanishCamPreview"
cp App/Info.plist "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string wang.karik.VanishCam.Preview "$contents/Info.plist"
plutil -replace CFBundleName -string "VanishCam Preview" "$contents/Info.plist"
plutil -replace CFBundleExecutable -string VanishCamPreview "$contents/Info.plist"
plutil -remove NSSystemExtensionUsageDescription "$contents/Info.plist"
cp ../VanishCam.app/Contents/Resources/AppIcon.icns "$contents/Resources/"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
ditto -c -k --keepParent "$bundle" "$outdir/VanishCam-Preview.zip"
echo "$bundle"
