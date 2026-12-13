#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
stage="$(mktemp -d "${TMPDIR:-/tmp}/VanishTests.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
cp Resources/{substitution_log.png,teleport.bin,teleport.MP3,vanish.MP3} "$stage/"
args=(-swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path "${TMPDIR:-/tmp}/vanishcam-modules")
swiftc "${args[@]}" -O -D TESTING Shared/*.swift App/{Capture,MeetingAudio,CameraDiscovery,Effects,VanishEffect,CameraOutput,OutputCheck}.swift Tests/main.swift -o "$stage/Test"
"$stage/Test"
swiftc "${args[@]}" Shared/*.swift App/*.swift -o "$stage/VanishCam"
swiftc "${args[@]}" Shared/*.swift Camera/main.swift -o "$stage/wang.karik.VanishCam.Camera"
plutil -lint VanishCam.xcodeproj/project.pbxproj App/*.plist Camera/*.plist App/*.entitlements Camera/*.entitlements
