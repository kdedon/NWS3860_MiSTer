#!/bin/bash
# NEWS-OS 5.0.1U from its disk to X, with the NWB-512 as the console and the
# NWB-251 beside it; logs every access to the NWB-251.
# usage: x251.sh DIR [CLOCKS [SNAPSHOT]]
#   DIR       out: con, log, qlog, snapshots s.<clocks>, screen.pgm (NWB-512)
#   CLOCKS    end, default 6000000000
#   SNAPSHOT  go on from it
# NWS_DATA: directory with roms/ and media/
# XCMD: what is typed after the login, default: X through xinit (~ is Return)
# KEYS: all prompts and answers, in place of the boot, the login and XCMD
out=$(realpath -m "$1"); clks=${2:-6000000000}; from=$3
cd "$(dirname "$0")/../../.." || exit 1
H=tb/news/core; data=${NWS_DATA:?set NWS_DATA to the directory with roms/ and media/}
make -s -j1 -C $H VJOBS=1 boot || { echo "FAIL build"; exit 1; }
mkdir -p "$out"
x=${XCMD:-'PATH=/usr/bin/X11:$PATH;export PATH;xinit >/tmp/x 2>&1 &~'}
keys=${KEYS:-"NEWS> =bo hd(0)~|*Login: =root~|# =$x"}
opt=(+data="$data" +fast +mem=32 +mhz=50 +sw1=FF +dual=2 +nwb251 +hd="$data/media/newsos5-3860.img"
     +con="$out/con" +qlog="$out/qlog" +screen="$out/screen.pgm" +clks="$clks" +beat=50000000
     +save="$out/s" +every=250000000 "+type=$keys")
[ -n "$from" ] && opt+=(+restore="$from")
# about 300,000 clocks a second; the time-out allows half that
timeout $((clks / 150000 + 600)) nice -n 15 $H/obj_boot/Vtb_n38 "${opt[@]}" > "$out/log" 2>&1
echo "exit $?"; grep -E "^PASS|^FAIL|NWB-251:" "$out/log"; tail -5 "$out/con"
