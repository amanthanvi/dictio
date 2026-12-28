#!/bin/sh
# Build the host tool even when Xcode supplies a device SDK. Its output
# belongs to the caller's build directory, never to the downloaded pack.
set -eu
if [ "$#" -ne 1 ] || [ -z "$1" ]; then
  echo "usage: scripts/mobile-pack.sh output.dictio" >&2
  exit 2
fi
root=$(cd "$(dirname "$0")/.." && pwd)
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
if [ "$(uname)" = Darwin ]; then
  unset SDKROOT LIBRARY_PATH IPHONEOS_DEPLOYMENT_TARGET
  SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
  export SDKROOT
  # Xcode puts the raw toolchain clang ahead of the /usr/bin SDK shim.
  export CC=/usr/bin/cc
fi
exec cargo run --quiet --locked --profile builder --manifest-path "$root/core/Cargo.toml" \
  --example mobile_pack -- "$root/build/en.dictio" "$1"
