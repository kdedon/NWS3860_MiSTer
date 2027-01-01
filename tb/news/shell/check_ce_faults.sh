#!/usr/bin/env bash
# check_ce.sh must pass on the sources and fail on copies with a fault planted
# in the writes of the R3000's MLABs.
set -u
here=$(cd "$(dirname "$0")" && pwd); root=$(cd "$here/../../.." && pwd)
work=$(mktemp -d); trap 'rm -rf "${work:?}"' EXIT
fails=0
names() { (cd "$root" && tar cf - rtl files.qip NWS3860.sv NWS3860.sdc scripts sys/pll_hdmi tb/news/vid225/check_pll.py) | tar xf - -C "$work"; }
fault() {      # name, file, sed script
	names; cp "$work/$2" "$work/was"; sed -i "$3" "$work/$2"
	if cmp -s "$work/was" "$work/$2"; then echo "FAIL not planted: $1"; fails=$((fails + 1)); return; fi
	if r=$("$here/check_ce.sh" "$work" | grep "^FAIL u_r3000"); then echo "PASS caught: $1"
	else echo "FAIL not caught: $1"; fails=$((fails + 1)); fi
}
names; "$here/check_ce.sh" "$work" >"$work/out" && echo "PASS no fault" || { grep -B3 "^FAIL" "$work/out"; echo "FAIL without a fault"; fails=1; }
L=rtl/cpu/ce_lutram.sv
fault "staging registers without en" $L 's/^  always_ff @(posedge clk) if (en) begin/  always_ff @(posedge clk) begin/'
fault "the address loaded without en" $L 's/^    w_addr <= waddr;//; s/^  genvar r, b;/  always_ff @(posedge clk) w_addr <= waddr;\n&/'
fault "the enable from logic" $L 's/^    w_v    <= we;//; s/^  genvar r, b;/  assign w_v = we;\n&/'
fault "the write with its inputs" $L 's/mem\[w_addr\] <= w_data\[b\]/mem[waddr] <= wdata[b]/'
fault "a second write" $L 's/^      logic \[W-1:0\] word;/&\n      always_ff @(posedge clk) if (we[b]) mem[waddr] <= wdata[b];/'
fault "an MLAB elsewhere, written with en" rtl/cpu/r3000_wbuf.sv 's/^  logic          fwd_q;/&\n  (* ramstyle = "MLAB, no_rw_check" *) logic [3:0] x [4];\n  always_ff @(posedge clk) if (en) if (push) x[wp] <= push_be;/'
fault "a write elsewhere without en" rtl/cpu/r3000_wbuf.sv 's/^  logic          fwd_q;/&\n  always_ff @(posedge clk) if (push) x <= push_be;/'
fault "the altdpram's enable before its register" $L 's/(w_v\[b\]),/(we[b]),/'
fault "the altdpram's data before its register" $L 's/(w_data\[b\]),/(wdata[b]),/'
fault "a setting misspelt" $L 's/\.ram_block_type /.ram_blok_type /'
fault "another mode for a read during a write" $L 's/"DONT_CARE"/"OLD_DATA"/'
fault "an altdpram elsewhere" rtl/cpu/r3000_wbuf.sv 's/^  logic          fwd_q;/&\n  altdpram x (.wren(push));/'
[ $fails = 0 ]
