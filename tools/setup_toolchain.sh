#!/bin/bash
# Fetch the mipsel cross toolchain (Ubuntu noble debs, unpacked without root)
# and SoftFloat 3e into tools/cache, then build r3kiss.
# Pre-seed tools/cache/debs/ with the .deb files to skip the download.
set -euo pipefail
T=$(cd "$(dirname "$0")" && pwd); C=$T/cache
mkdir -p "$C/debs"
POOL=http://archive.ubuntu.com/ubuntu/pool/universe
POOL2=http://security.ubuntu.com/ubuntu/pool/universe
# name sha256 pool-path
while read -r f sum path; do
	d=$C/debs/$f
	if [ ! -f "$d" ]; then
		u=$path/${f//\~/%7e}
		curl -fsSL -o "$d.part" "$POOL/$u" || curl -fsSL -o "$d.part" "$POOL2/$u"
		mv "$d.part" "$d"
	fi
	echo "$sum  $d" | sha256sum -c --quiet
done <<'LIST'
binutils-mipsel-linux-gnu_2.42-2ubuntu1cross5_amd64.deb 678275fa6abda0b7fabbc55ff6a09654701a6c2e86794c7a0b6e773e663e49db b/binutils-mipsen
cpp-13-mipsel-linux-gnu_13.3.0-6ubuntu2~24.04cross1_amd64.deb ea937b6dee764884d87bc2d202f865553d9aa93894d557e4620a4cfd1770ebbb g/gcc-13-cross-mipsen
gcc-13-mipsel-linux-gnu_13.3.0-6ubuntu2~24.04cross1_amd64.deb 01195b41970b22bcfad792d5ac4c16d26b4a590ffad39f87bbd5a7d455d3ac8b g/gcc-13-cross-mipsen
gcc-13-mipsel-linux-gnu-base_13.3.0-6ubuntu2~24.04cross1_amd64.deb b29e9a892b88a45206f87f06565a8e661dc213cc1ea015266113fefdd852f0b7 g/gcc-13-cross-mipsen
libgcc-13-dev-mipsel-cross_13.3.0-6ubuntu2~24.04cross1_all.deb 6302f486ad716ba486be60d2321b5efda4208d0b6774e7ff07f5047e7576f223 g/gcc-13-cross-mipsen
LIST
rm -rf "$C/xtools"
for f in "$C"/debs/*.deb; do dpkg -x "$f" "$C/xtools"; done

SF_URL=${SF_URL:-https://github.com/ucb-bar/berkeley-softfloat-3.git}
SF_REV=7ba7965422693f5f45b41378481f25916673d3b1
if [ ! -d "$C/softfloat/.git" ]; then
	git clone -q "$SF_URL" "$C/softfloat"
fi
git -C "$C/softfloat" checkout -q "$SF_REV"
make -s -C "$C/softfloat/build/Linux-x86_64-GCC" -j8 SPECIALIZE_TYPE=8086-SSE >/dev/null
make -s -C "$T/iss"
. "$T/env.sh"
mipsel-linux-gnu-gcc-13 --version | head -1
