#!/bin/bash
# Runs the monitor EPROM to its prompt and checks the text decoded from the
# serial line. usage: prompt.sh [real]
#   default  ROM checksum and RAM test skipped, delays short, line 9 x fast
#   real     the EPROM as it is
# NWS_DATA: directory with roms/ and media/
# NWS_BOOT: directory with boot0.rom and boot1.rom, else the dumps in roms/
cd "$(dirname "$0")/../../.." || exit 1
H=tb/news/core; out=$H/out; mkdir -p $out
make -s -C $H boot || { echo "FAIL build"; exit 1; }
data=${NWS_DATA:?set NWS_DATA to the directory with roms/ and media/}
opt="+fast +clks=60000000"; tag=fast
[ "$1" = real ] && { opt="+clks=3000000000 +beat=20000000"; tag=real; }
[ -n "$NWS_BOOT" ] && opt="$opt +rom=$NWS_BOOT/boot0.rom +idrom=$NWS_BOOT/boot1.rom"
nice $H/obj_boot/Vtb_n38 +data="$data" $opt "+until=NEWS> " +con=$out/$tag.con > $out/$tag.log 2>&1
grep -E "^PASS|^FAIL" $out/$tag.log || echo "FAIL no result"
sum=$(tr -d '\r' < $out/$tag.con | sha256sum | cut -c1-16)
[ "$sum" = ac2516ec78aa8094 ] && echo "PASS console text" || { echo "FAIL console text, $out/$tag.con"; exit 1; }
grep -q "^PASS" $out/$tag.log
