#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
outdir="${1:-$PWD/build}"
mkdir -p "$outdir"
stage="$(mktemp -d "$outdir/preview.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
bundle="$stage/VanishCam Beta 2.7.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"

swiftc -swift-version 5 -O -D PREVIEW_BUILD -target "$(uname -m)-apple-macosx13.0" \
    -module-cache-path "${TMPDIR:-/tmp}/vanishcam-modules" \
    Shared/*.swift App/*.swift -o "$contents/MacOS/VanishCamBeta"
cp App/Info.plist "$contents/Info.plist"
plutil -replace CFBundleIdentifier -string wang.karik.VanishCam.Beta27 "$contents/Info.plist"
plutil -replace CFBundleName -string "VanishCam Beta 2.7" "$contents/Info.plist"
plutil -replace CFBundleExecutable -string VanishCamBeta "$contents/Info.plist"
plutil -remove NSSystemExtensionUsageDescription "$contents/Info.plist"
cp Resources/{AppIcon.icns,LICENSE,substitution_log.png,teleport.bin,teleport.MP3,vanish.MP3} "$contents/Resources/"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
ditto -c -k --keepParent "$bundle" "$outdir/VanishCam-Beta-2.7.zip"
ditto "$bundle" "$outdir/VanishCam Beta 2.7.app"
codesign --verify --strict "$outdir/VanishCam Beta 2.7.app"
echo "$outdir/VanishCam Beta 2.7.app"
