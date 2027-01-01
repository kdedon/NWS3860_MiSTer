#!/bin/bash
# The busy error test must pass on the SCSI chip and fail on copies of it with
# a fault planted. usage: busy_faults.sh
here=$(cd "$(dirname "$0")" && pwd); rtl=$here/../../../rtl/news
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
F=news_cxd1180.sv; bad=0
run() {        # name, pass or fail, sed script
  rm -rf "$work/t"; mkdir -p "$work/t/rtl/news" "$work/t/rtl/dec"
  cp "$rtl"/news_{dmac0266,cxd1180,disk,fdc}.sv "$work/t/rtl/news"; cp "$rtl/../dec/kmin_scsi_ddr.sv" "$work/t/rtl/dec"
  cp "$here"/{Makefile,tb_scsi.cpp,tb_scsi.sv,waive.vlt} "$work/t"
  sed -i "$3" "$work/t/rtl/news/$F"
  [ "$2" = fail ] && cmp -s "$rtl/$F" "$work/t/rtl/news/$F" && { echo "FAIL $1: nothing changed"; bad=1; return; }
  make -s -C "$work/t" RTL="$work/t/rtl/news" obj/Vtb_scsi >"$work/log" 2>&1 ||
    { echo "FAIL $1: does not build"; grep -m3 -E '%(Error|Warning)' "$work/log"; bad=1; return; }
  local got=pass s
  for s in 1 2; do nice "$work/t/obj/Vtb_scsi" $s busy >"$work/out" 2>&1 || { got=fail; break; }; done
  if [ $got = "$2" ]; then echo "PASS $1: $(grep -m1 'busy error' "$work/out" | cut -d: -f2- | sed 's/^ *//')"
  else echo "FAIL $1: the test says $got"; bad=1; fi
}
LOST='mode\[2\] && quiet_cnt == T_SETTLE;'
ICR='{c_ack, c_bsy, c_sel, c_atn, c_dbus} <= 5.d0;'
run "no fault" pass ''
run "only on the clock when 400 ns are over, SEL counted" fail "s/assign busy_lost = .*/assign busy_lost = lost \&\& mode[2];/"
run "only on the clock when 400 ns are over" fail "s/$LOST/mode[2] \&\& quiet_cnt == T_SETTLE - 1'b1;/"
run "without the wait" fail "s/$LOST/mode[2] \&\& !bus_bsy;/"
run "after 200 ns" fail "s/$LOST/mode[2] \&\& quiet_cnt >= T_SETTLE \/ 2;/"
run "SEL counted as BSY" fail "s/$LOST/mode[2] \&\& quiet_cnt == T_SETTLE \&\& !o_sel;/"
run "without BSYI" fail "s/$LOST/quiet_cnt == T_SETTLE;/"
run "from the DMA mode bit" fail "s/$LOST/(mode[2] || mode[1]) \&\& quiet_cnt == T_SETTLE;/"
run "time not restarted by BSY" fail "s/if (!rst_n || bus_bsy)  /if (!rst_n)/"
run "command register kept" fail "s/if (busy_lost) $ICR//"
run "DMA mode kept" fail "s/if (lost || busy_lost) mode\[1\]/if (lost) mode[1]/"
run "register 7 leaves the error bit" fail "/addr == 3'd7) begin/,/end/s/busyerr <= 1'b0;//"
run "interrupt without the error bit" fail "/if (busy_lost) begin/,/end/s/busyerr <= 1'b1;//"
run "BSYI kept by a bus reset" fail "/if (own_rst) begin/,/end/s/mode <= 8'h00;/mode <= mode;/"
exit $bad
