#!/bin/sh
# Run the Dictio editorial quality benchmark or edition comparison locally.
#
# Examples:
#   scripts/check-quality.sh eval build/en.dictio
#   scripts/check-quality.sh compare build/old.dictio build/new.dictio --limit 25
#   scripts/check-quality.sh inspect build/en.dictio run bank tell
#
# Respects CARGO_TARGET_DIR if set by the caller.
set -eu
cd "$(dirname "$0")/.."

if [ "$#" -lt 1 ]; then
  exec cargo run --locked -q --profile builder --example quality -p dictio-core -- --help
fi

exec cargo run --locked -q --profile builder --example quality -p dictio-core -- "$@"
