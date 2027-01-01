#!/usr/bin/env bash
# Fetch and build Berkeley SoftFloat 3e and TestFloat 3e (BSD-3) into
# tools/cache/berkeley/. Idempotent; pinned commits.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DST="$ROOT/tools/cache/berkeley"
SF_URL=https://github.com/ucb-bar/berkeley-softfloat-3.git
SF_REV=7ba7965422693f5f45b41378481f25916673d3b1
TF_URL=https://github.com/ucb-bar/berkeley-testfloat-3.git
TF_REV=a9c849f1b0eb0264b626d9686ffae167d996e3be
BUILD=Linux-x86_64-GCC

fetch() {  # url rev dir
  if [ "$(git -C "$3" rev-parse HEAD 2>/dev/null)" != "$2" ]; then
    rm -rf "$3"
    git init -q "$3"
    git -C "$3" fetch -q --depth 1 "$1" "$2"
    git -C "$3" checkout -q FETCH_HEAD
  fi
}

mkdir -p "$DST"
fetch "$SF_URL" "$SF_REV" "$DST/softfloat"
fetch "$TF_URL" "$TF_REV" "$DST/testfloat"

make -s -C "$DST/softfloat/build/$BUILD" -j8 softfloat.a
make -s -C "$DST/testfloat/build/$BUILD" -j8 testfloat_gen \
  SOFTFLOAT_INCLUDE_DIR="$DST/softfloat/source/include" \
  SOFTFLOAT_DIR="$DST/softfloat"

echo "softfloat: $DST/softfloat/build/$BUILD/softfloat.a"
echo "testfloat_gen: $DST/testfloat/build/$BUILD/testfloat_gen"
