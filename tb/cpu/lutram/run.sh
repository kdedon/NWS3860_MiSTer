#!/usr/bin/env bash
# Reads soon after a write of the MLABs behind a clock enable (tb_lutram.sv),
# then the same with a fault planted in the forward of ce_lutram: every case
# must see it. All of it with the arrays of simulation and again with the
# altdpram of synthesis, on the model beside this file or ALTDPRAM=<file>.
#   usage: run.sh [clocks]
set -u
here=$(cd "$(dirname "$0")" && pwd); root=$here/../../..; n=${1:-200000}
work=$(mktemp -d); trap 'rm -rf "${work:?}"' EXIT
fails=0; hit='wire hit = FWD && w_addr == raddr\[r\];'
bench() {      # name, ce_lutram, write buffer depth
	local pre=; [ "$form" = altdpram ] && pre="$here/synthesis.sv ${ALTDPRAM:-$here/altdpram.sv}"
	verilator --binary --timing -j 2 -Wno-fatal -Wno-lint -Wno-style --x-initial unique --x-assign unique -GDEPTH="$3" \
		--top-module tb_lutram --Mdir "$work/$1" $pre "$2" "$root"/rtl/cpu/{r3000_regfile,r3000_wbuf}.sv "$root/rtl/fpu/r3010_fgr.sv" \
		"$here/tb_lutram.sv" >"$work/$1.log" 2>&1 || { tail -20 "$work/$1.log"; echo "FAIL build $1"; fails=$((fails + 1)); }
}
for form in array altdpram; do
for depth in 4 6; do
	bench $form$depth "$root/rtl/cpu/ce_lutram.sv" $depth
	for mode in +running "+spaced +ce_lutram_garbage"; do
		for seed in 1 2; do
			"$work/$form$depth/Vtb_lutram" $mode +seed=$seed +n="$n" | grep -v '^- ' >"$work/out"
			[ $seed$depth$form = 14array ] && grep -v '^PASS' "$work/out"
			r=$(grep '^PASS' "$work/out") && echo "$r [$form, $mode]" || { echo "FAIL [$form, $mode]"; fails=$((fails + 1)); }
		done
	done
done
done
fault() {
	mkdir -p "$work/f"; sed "s/$2/$3/" "$root/rtl/cpu/ce_lutram.sv" >"$work/f/ce_lutram.sv"
	cmp -s "$work/f/ce_lutram.sv" "$root/rtl/cpu/ce_lutram.sv" && { echo "FAIL not planted: $1"; fails=$((fails + 1)); return; }
	local o=f$RANDOM; bench "$o" "$work/f/ce_lutram.sv" 4
	for mode in +running "+spaced +ce_lutram_garbage"; do
		[ "$mode" = +running ] && cases=$4 || cases=$5
		"$work/$o/Vtb_lutram" $mode +seed=1 +n="$n" >"$work/out"
		all=$(grep -cE "($cases) .* reads" "$work/out"); seen=$(grep -E "($cases) .* reads" "$work/out" | grep -vcE ' 0 +wrong$')
		if [ "$all" -ge 6 ] && [ "$seen" = "$all" ] && grep -q '^FAIL' "$work/out"; then echo "PASS fault seen in $seen of $all cases: $1 [$form, $mode]"
		else grep -E "($cases) .* 0 +wrong$" "$work/out"; echo "FAIL fault seen in $seen of $all cases: $1 [$form, $mode]"; fails=$((fails + 1)); fi
	done
}
a="next clock|two writes running|cancelled write shown"
b="one clock stopped|200 or more stopped|two writes running|cancelled write shown"
for form in array altdpram; do
fault "no forward" "$hit" "wire hit = 1'b0;" "$a" "$b"
fault "forward for the wrong entry" "$hit" "wire hit = FWD \&\& (w_addr ^ AW'(1)) == raddr[r];" "$a" "$b"
fault "a cancelled write lands" "w_v    <= we;" "w_v    <= '1;" "after a cancelled write" "after a cancelled write"
done
[ $fails = 0 ]
