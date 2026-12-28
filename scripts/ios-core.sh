#!/bin/sh
# Builds the Rust engine for the platform Xcode is building. Run by Xcode.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"

case "$PLATFORM_NAME" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  *) echo "error: unsupported platform $PLATFORM_NAME" && exit 1 ;;
esac

if [ ! -f "$root/build/en.dictio" ]; then
  echo "error: build/en.dictio is missing. Run scripts/fetch-pack.sh, or build it as described in data/README.md."
  exit 1
fi

# Xcode's SDK settings would otherwise leak into host build scripts.
env -u SDKROOT -u LIBRARY_PATH IPHONEOS_DEPLOYMENT_TARGET="$IPHONEOS_DEPLOYMENT_TARGET" \
  cargo rustc --locked --manifest-path "$root/core/Cargo.toml" --lib --release --target "$target" --crate-type staticlib

out="$root/ios/build/core/$PLATFORM_NAME"
mkdir -p "$out"
cmp -s "$root/target/$target/release/libdictio_core.a" "$out/libdictio_core.a" ||
  cp "$root/target/$target/release/libdictio_core.a" "$out/"
