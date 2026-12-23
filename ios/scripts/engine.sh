#!/usr/bin/env bash
# Builds the engine for an iPhone or its simulator, and the Swift bindings.
#
#   ios/scripts/engine.sh aarch64-apple-ios
#   ios/scripts/engine.sh aarch64-apple-ios-sim
#
# Leaves ios/Engine/<sdk>/libconcat_mobile.dylib, and ios/Engine/Bindings
# with the Swift file and the C module it reads.
set -euo pipefail

target=${1:?aarch64-apple-ios or aarch64-apple-ios-sim}
root=$(cd "$(dirname "$0")/../.." && pwd)
out=$root/ios/Engine
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export FFMPEG_DIR=$root/src/vendor/ffmpeg/$target
sdk=iphoneos
if [ "$target" = aarch64-apple-ios-sim ]; then
  sdk=iphonesimulator
  # whisper.cpp's CMake takes the device's SDK unless told otherwise.
  export CMAKE_OSX_SYSROOT=iphonesimulator
fi

[ -d "$FFMPEG_DIR/lib" ] || "$root/src/scripts/ffmpeg-mobile.sh" "$target"

cd "$root/src"
RUSTFLAGS="-C link-arg=-Wl,-install_name,@rpath/libconcat_mobile.dylib" \
  cargo build --release -p concat-mobile --target "$target"
lib=$root/src/target/$target/release/libconcat_mobile.dylib

mkdir -p "$out/$sdk" "$out/Bindings"
# The bindings first: they are read from the library's symbols.
(cd "$root/android-native/uniffi-bindgen" \
  && env -u IPHONEOS_DEPLOYMENT_TARGET -u CMAKE_OSX_SYSROOT \
    cargo run --release -- generate --library "$lib" --language swift --out-dir "$out/Bindings")
mv "$out/Bindings/concat_mobileFFI.modulemap" "$out/Bindings/module.modulemap"
cp "$lib" "$out/$sdk/"
strip -x "$out/$sdk/libconcat_mobile.dylib"
ls -la "$out/$sdk" "$out/Bindings"
