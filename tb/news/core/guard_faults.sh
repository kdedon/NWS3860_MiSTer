#!/bin/bash
# The guard's stop must fail tb_core and the IOP bench with a fault planted.
# usage: guard_faults.sh (XT= the MIPS tools, as for make core)
here=$(cd "$(dirname "$0")" && pwd); top=$here/../../..
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
bad=0
make -s -C "$here" XT="${XT:-$top/tools/cache/xtools}" "$here/out/boot.bin" || exit 1
run() {        # name, file, sed script, bench: core or iop
  rm -rf "$work/t"; mkdir -p "$work/t/tb/news"
  cp -r "$top/rtl" "$work/t"; cp -r "$here" "$here/../iop_cpu" "$work/t/tb/news"
  rm -rf "$work/t/tb/news/core/obj_"*
  sed -i "$3" "$work/t/rtl/$2"
  cmp -s "$top/rtl/$2" "$work/t/rtl/$2" && { echo "FAIL $1: nothing changed"; bad=1; return; }
  if [ "$4" = core ]; then
    make -s -C "$work/t/tb/news/core" "$work/t/tb/news/core/obj_core/Vtb_core" >"$work/log" 2>&1 &&
      nice "$work/t/tb/news/core/obj_core/Vtb_core" +prog="$here/out/boot.bin" >"$work/out" 2>&1
  else
    WORK="$work/iop" "$work/t/tb/news/iop_cpu/run.sh" >"$work/out" 2>&1
  fi
  if grep -q "^FAIL" "$work/out"; then echo "PASS $1: $(grep -m1 -E '^  |^FAIL' "$work/out" | sed 's/^ *//')"
  else echo "FAIL $1: not found"; bad=1; fi
}
run "the R3000 runs on while held" news/n38_core.sv "s/\.ce(cpu_go)/.ce(1'b1)/" core
run "the 68030 is not told" news/n38_core.sv "s/\.hold(disk_held)/.hold(1'b0)/" core
run "the guard off lets go" news/news_disk.sv "s/    if (!rst_n)                                           held <= 1'b0;/    if (!rst_n || !guard) held <= 1'b0;/" core
run "the 68030 steps while held" news/n38_iop_cpu.sv "s/ce   <= step \&\& !hold;/ce   <= step;/" iop
exit $bad
