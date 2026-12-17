#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build/{Compiler,Modules} dist
export TMPDIR="$PWD/.build/Compiler"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/Modules"

target="$(uname -m)-apple-macosx14.0"
sdk="$(xcrun --show-sdk-path)"
compiler=(xcrun swift-frontend -swift-version 6 -target "$target" -sdk "$sdk"
          -module-cache-path "$CLANG_MODULE_CACHE_PATH" -module-name Snaplet)

sources=()
while IFS= read -r file; do
    sources+=("$file")
done < <(find Sources/Snaplet -name '*.swift' | sort)

# Give the whole-module object an explicit project-local path.
compile_executable() {
    local name="$1"
    shift
    local object=".build/Compiler/$name.o"
    "${compiler[@]}" -c "${sources[@]}" "$@" -o "$object"
    local swift_lib
    swift_lib="$(dirname "$(xcrun --find swift-frontend)")/../lib/swift/macosx"
    xcrun clang -target "$target" -isysroot "$sdk" -L"$sdk/usr/lib/swift" -L"$swift_lib" \
        -Wl,-rpath,/usr/lib/swift "$object" -o ".build/$name"
}

case "${1:-build}" in
    check)
        "${compiler[@]}" -typecheck "${sources[@]}"
        exit
        ;;
    benchmark)
        compile_executable SnapletBenchmark -O -D TESTING Tests/*.swift
        .build/SnapletBenchmark --benchmark
        exit
        ;;
    test)
        mkdir -p .build/Checks
        compile_executable SnapletTests -D TESTING Tests/*.swift
        .build/SnapletTests
        exit
        ;;
    screenshots)
        compile_executable SnapletTests -D TESTING Tests/*.swift
        .build/SnapletTests --screenshots
        exit
        ;;
    build) ;;
    *) echo "Usage: ./build.sh [build|check|test|benchmark|screenshots]" >&2; exit 2 ;;
esac

# Keep the signing requirement stable across rebuilds. Never silently switch
# from a development certificate to a hash-only ad hoc signature.
identity="${CODE_SIGN_IDENTITY:-Apple Development}"
compile_executable Snaplet -O
icons=.build/Snaplet.iconset
mkdir -p "$icons"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" design/Snaplet.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" design/Snaplet.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
app=.build/Products/Snaplet.app
mkdir -p "$app/Contents/"{MacOS,Resources}
iconutil -c icns "$icons" -o "$app/Contents/Resources/Snaplet.icns"
cp Resources/Info.plist "$app/Contents/"
cp .build/Snaplet "$app/Contents/MacOS/"
codesign --force --sign "$identity" --timestamp=none "$app"
codesign --verify --strict "$app"
if [[ "$identity" != "-" ]]; then
    requirement=$(codesign --display --requirements - "$app" 2>&1)
    if [[ "$requirement" != *'identifier "local.sndav.Snaplet"'* || "$requirement" == *'designated => cdhash'* ]]; then
        echo "Signing identity does not provide a stable requirement for Snaplet" >&2
        exit 1
    fi
fi

# Preserve the old executable's inode while a previous build may still be running.
destination=dist/Snaplet.app
previous=.build/Products/Snaplet.previous
if [[ -d "$destination" ]]; then
    if [[ -d "$previous" ]]; then
        # This directory contains only the previous generated bundle.
        if [[ "$(plutil -extract CFBundleIdentifier raw "$previous/Contents/Info.plist")" != "local.sndav.Snaplet" ]]; then
            echo "Unexpected content in $previous" >&2
            exit 1
        fi
        rm -rf "$previous"
    fi
    mv "$destination" "$previous"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$previous" ]]; then mv "$previous" "$destination"; fi
    exit 1
fi
codesign --verify --strict "$destination"
echo "$PWD/$destination"
