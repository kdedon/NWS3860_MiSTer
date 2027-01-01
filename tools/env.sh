# Source me. Puts the cached mipsel cross toolchain, gxemul and r3kiss on PATH.
TOOLS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export TOOLS CACHE=$TOOLS/cache
export PATH=$CACHE/xtools/usr/bin:$CACHE/gxemul:$TOOLS/iss:$PATH
export LD_LIBRARY_PATH=$CACHE/xtools/usr/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export CROSS=mipsel-linux-gnu-
