#!/bin/bash
# Clone the rpajarola GXemul fork into tools/cache/gxemul, apply the r3ktest
# patch and build. -fwrapv is required: without it GCC deletes the ADD/SUB
# overflow checks. GX_URL may point at a local clone.
set -euo pipefail
T=$(cd "$(dirname "$0")" && pwd); G=$T/cache/gxemul
GX_URL=${GX_URL:-https://github.com/rpajarola/gxemul.git}
GX_REV=05353ccd210b602295758abfb6179bd9ede29eb0
rm -rf "$G"
mkdir -p "$T/cache"
git clone -q "$GX_URL" "$G"
git -C "$G" checkout -q "$GX_REV"
git -C "$G" apply "$T/patches/gxemul-r3ktest.patch"
cd "$G"
./configure --disable-sdl >"$T/cache/gxemul-configure.log" 2>&1
make -j8 COPTIM="-fstrict-aliasing -fomit-frame-pointer -fpeephole -O3 -DNDEBUG -fwrapv" >"$T/cache/gxemul-make.log" 2>&1
test -x gxemul && echo "gxemul built: $G/gxemul"
