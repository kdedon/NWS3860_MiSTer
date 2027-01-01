#!/bin/bash
# Runs the monitor with the console on the display board to its prompt and
# writes the screen. usage: fb.sh [-c] OUT.png [FONT.bin]
#   -c  the NWB-225A (SW1 = 110) with its 1 MB font ROM, else the NWB-512 (011)
# NWS_DATA: directory with roms/ and media/
board=; font=tb/news/fb/obj/krom.bin
[ "$1" = -c ] && { board=c; font=tb/news/fb/obj/fonts.bin; shift; }
out=$(realpath -m "$1"); font=$(realpath -m "${2:-$(dirname "$0")/../../../$font}")
cd "$(dirname "$0")/../../.." || exit 1
H=tb/news/core; mkdir -p $H/out
make -s -C $H boot || { echo "FAIL build"; exit 1; }
opt="+sw1=FB +clks=120000000"; [ $board ] && opt="+sw1=FE +clks=100000000 +color"
nice $H/obj_boot/Vtb_n38 +data="${NWS_DATA:?set NWS_DATA to the directory with roms/ and media/}" +fast $opt +screen=$H/out/fb.pnm "+font=$font" \
  > $H/out/fb.log 2>&1
conv=tb/news/fb/pgm2png.py; [ $board ] && conv=tb/news/vid225/ppm2png.py
grep -q "^ *end at" $H/out/fb.log && python3 $conv $H/out/fb.pnm "$out" && echo "PASS wrote $out" || { echo "FAIL"; exit 1; }
