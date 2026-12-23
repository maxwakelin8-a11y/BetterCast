#!/bin/bash
# Builds Packages/SpeechEngine/CTranscribe.xcframework from a pinned transcribe.cpp commit.
# Needs only the Command Line Tools and cmake, never Xcode.
set -euo pipefail

COMMIT=fcdf11ce393741db1bf7a84c9d3b6d74c6684866
REPOSITORY=https://github.com/handy-computer/transcribe.cpp.git
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$ROOT/Packages/SpeechEngine/CTranscribe.xcframework"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git -C "$WORK" init --quiet source
git -C "$WORK/source" fetch --quiet --depth 1 "${TRANSCRIBE_SOURCE:-$REPOSITORY}" "$COMMIT"
git -C "$WORK/source" checkout --quiet FETCH_HEAD

cmake -S "$WORK/source" -B "$WORK/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DTRANSCRIBE_BUILD_SHARED=OFF \
    -DTRANSCRIBE_BUILD_TESTS=OFF \
    -DTRANSCRIBE_BUILD_EXAMPLES=OFF \
    -DTRANSCRIBE_BUILD_TOOLS=OFF \
    -DTRANSCRIBE_INSTALL=OFF \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_NATIVE=OFF >"$WORK/configure.log"
cmake --build "$WORK/build" --parallel "$(sysctl -n hw.ncpu)" >"$WORK/build.log" 2>&1 || {
    tail -50 "$WORK/build.log"
    exit 1
}

# One merged object keeps same-named archive members and Objective-C categories intact.
SDK="$(xcrun --show-sdk-version)"
find "$WORK/build" -name '*.a' -print0 | xargs -0 xcrun ld -r -arch arm64 \
    -platform_version macos 26.0 "$SDK" -all_load -o "$WORK/CTranscribe.o"
strip -S -x "$WORK/CTranscribe.o"

SLICE="$OUTPUT/macos-arm64"
rm -rf "$OUTPUT"
mkdir -p "$SLICE/Headers"
xcrun libtool -static -o "$SLICE/libCTranscribe.a" "$WORK/CTranscribe.o"
cp "$WORK/source/include/transcribe.h" "$SLICE/Headers/transcribe.h"
cp "$WORK/source/LICENSE" "$ROOT/Packages/SpeechEngine/LICENSE"
cat >"$SLICE/Headers/module.modulemap" <<'MAP'
module CTranscribe {
    header "transcribe.h"
    link "c++"
    link framework "Accelerate"
    link framework "Foundation"
    link framework "Metal"
    link framework "MetalKit"
    export *
}
MAP
cat >"$OUTPUT/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>AvailableLibraries</key>
	<array>
		<dict>
			<key>BinaryPath</key>
			<string>libCTranscribe.a</string>
			<key>HeadersPath</key>
			<string>Headers</string>
			<key>LibraryIdentifier</key>
			<string>macos-arm64</string>
			<key>LibraryPath</key>
			<string>libCTranscribe.a</string>
			<key>SupportedArchitectures</key>
			<array>
				<string>arm64</string>
			</array>
			<key>SupportedPlatform</key>
			<string>macos</string>
		</dict>
	</array>
	<key>CFBundlePackageType</key>
	<string>XFWK</string>
	<key>XCFrameworkFormatVersion</key>
	<string>1.0</string>
</dict>
</plist>
PLIST
echo "Built $OUTPUT ($(du -sh "$OUTPUT" | cut -f1))"
