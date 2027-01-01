#!/bin/bash
# Builds and runs the n38_iop_cpu bench with Verilator.
# VASM names a vasmm68k_mot; without it the checked-in iop_test.hex is used.
# IOPROM names the monitor EPROM (64 KB binary) for the traced monitor run.
set -eu
here=$(cd "$(dirname "$0")" && pwd); top=$here/../../..
work=${WORK:-/tmp/n38_iop_cpu}; mkdir -p "$work"
hex() { python3 -c 'import sys
d=open(sys.argv[1],"rb").read(); d+=bytes(-len(d)%4)
for i in range(0,len(d),4): print(d[i:i+4].hex())' "$1"; }
if [ -n "${VASM:-}" ]; then
  "$VASM" -quiet -Fbin -m68030 -m68851 -no-opt -o "$work/iop_test.bin" "$here/iop_test.s"
  hex "$work/iop_test.bin" > "$here/iop_test.hex"
fi
m=$top/rtl/m68k
nice verilator -j 2 --binary --timing --assert -Wno-fatal -Wno-lint -Wno-style -CFLAGS -O1 \
  --output-split 20000 --output-split-cfuncs 500 -I"$m" -I"$m/core" --top-module tb_n38_iop_cpu \
  --Mdir "$work/obj" -o tb "$here/tb_n38_iop_cpu.sv" "$top/rtl/news/n38_iop_cpu.sv" "$top/rtl/cpu/ce_ram.sv" \
  "$m"/ap030_{top,core,memsys,mmu,cache,bus,alu,muldiv,regfile}.v > "$work/build.log" 2>&1 \
  || { grep %Error "$work/build.log"; echo "FAIL: build"; exit 1; }
rc=0
for w in 0 1 6 40; do
  "$work/obj/tb" +prog="$here/iop_test.hex" +maxwait=$w | grep -E 'PASS|FAIL|Error' | tee "$work/r$w.log"
  grep -q ^PASS "$work/r$w.log" || rc=1
done
# stopped and let go now and then
for w in 1 40; do
  "$work/obj/tb" +prog="$here/iop_test.hex" +maxwait=$w +hold | grep -E 'PASS|FAIL|Error' | tee "$work/h$w.log"
  grep -q ^PASS "$work/h$w.log" || rc=1
done
if [ -n "${IOPROM:-}" ]; then
  hex "$IOPROM" > "$work/rom.hex"
  "$work/obj/tb" +rom="$work/rom.hex" +maxclk="${MAXCLK:-20000000}" > "$work/rom.log"
  tail -1 "$work/rom.log"
fi
exit $rc
