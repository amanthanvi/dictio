#!/bin/sh
# Downloads the built dictionary for the edition in data/edition.env.
set -eu
cd "$(dirname "$0")/.."
. data/edition.env
if [ -f build/en.dictio ] && echo "$PACK_SHA256  build/en.dictio" | shasum -a 256 -c - >/dev/null 2>&1; then
  echo "build/en.dictio is already edition $EDITION"
  exit 0
fi
mkdir -p build
scripts/download.sh en.dictio build/en.dictio.part
echo "$PACK_SHA256  build/en.dictio.part" | shasum -a 256 -c - > /dev/null
mv build/en.dictio.part build/en.dictio
echo "build/en.dictio is edition $EDITION"
