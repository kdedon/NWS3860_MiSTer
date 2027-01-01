#!/bin/bash
# CPU + FPU gate: lint, directed tests at three memory latencies with
# r3kiss lockstep, FPU latencies against the R3010, DUT trace vs gxemul
# where gxemul models the test, and
# aoR3000-style random blocks (COP1 streams included), random interrupt
# injection, a throttled clock enable; the same with KN02's 4-word block
# refill and 6-deep buffer; other cache sizes and write-buffer depths; the
# real SDRAM path (clock-enable port, adaptor, controller, timing models)
# on one 100 MHz clock with the CPU at 50 and 16.67 MHz; the FPU unit bench;
# the SDRAM port against timing models; the FPU on Int3 (Sony NEWS).
# Reads that pass queued writes are checked on every
# run (cached, no queued write in the block); also with every read in
# order. CPU modes: big-endian (tests built -EB, r3kiss
# big-endian in lockstep), and the run-time R2000 settings as a 3100 in the
# combined core and as an IRIS 4D/20 and 4D/25 would set them. Every
# machine register must step only with the clock enable (the multicycle
# constraints rely on it).
# usage: gate.sh [-q] [-j parts at a time, default 4]
H=$(cd "$(dirname "$0")" && pwd); ROOT=$H/../..
. "$ROOT/tools/env.sh"
N=1000000; J=4
while getopts qj: o; do case $o in q) N=100000 ;; j) J=$OPTARG ;; *) exit 2 ;; esac; done
DIRECTED="branch loaddelay alu muldiv buserr ibeds exc irq irqrfe irqbd bev kuie tlb tlbvec
	tlbifr tlbts tlbtsf tlbtsd random cache cachefill cachesize cachereplay wbflush memtest
	fpu fputrap fplat ujump cp0cf refill pwsinval cpuid wbdepth color wbpass pstime"
# gxemul has no load delay, no AdES on misaligned stores, no SR.TS, Random
# per instruction, can't interrupt a delay slot, and records an interrupt
# with the instruction that unmasked it
GXOK="branch alu muldiv buserr ibeds bev kuie tlb tlbvec fpu"
RAND="arith branch data exception interrupt opsweep tlbcmd tlbdata tlbfetch fpu"
RAND0="branch data exception interrupt tlbdata fpu"     # blocks run cached from kseg0
CE="fpu fputrap exc irqbd wbflush tlbvec wbpass"           # clock enable on half the cycles
CACHES=("12 12 4 1" "16 17 6 1" "17 12 4 1" "16 17 6 4" "12 12 4 4")   # log2 bytes I D, wbuf depth, refill words
SYS=("1 50" "4 50" "4 16.67")                # SDRAM path: refill words, CPU MHz
RFLAGS=""
LATS=("--lat 0 --seed 1" "--lat 3 --seed 2" "--lat 9 --seed 3")
fails=0
res() { echo "$1"; case "$1" in PASS*) ;; *) fails=$((fails + 1)) ;; esac; }

make -s -C "$H" lint >/dev/null 2>&1 && res "PASS lint" || res "FAIL lint"
# a file that is missing or has no registers fails its check
noregs() { local f; for f; do grep -qs always_ff "$f" || echo "$f: no registers found"; done; }
# every always_ff of the CPU and FPU steps only with en (the
# throttle makes it; r3000_cpu's own check is an assertion)
bad=$(grep -n "always_ff" "$ROOT"/rtl/cpu/*.sv "$ROOT"/rtl/fpu/*.sv |
	grep -v "/r3000_throttle.sv:" | grep -v "always_ff @(posedge clk) if (en[) ]" | grep -v '\$error' |
	grep -v "/ce_lutram.sv:.*if (w_v\[b\]) mem\[w_addr\] <= w_data\[b\];$")
bad+=$(noregs "$ROOT"/rtl/{cpu/r3000_cpu,fpu/r3010_fpu}.sv)
[ -z "$bad" ] && res "PASS clock enable on every machine register" ||
	{ echo "$bad"; res "FAIL clock enable on every machine register"; }
# the SCC steps on its own clock enable, every second clock; its
# multicycle constraints rely on it
bad=$(grep -n "always_ff" "$ROOT"/rtl/dec/kmin_scc.sv "$ROOT"/rtl/vendor/k8000/z8030_scc_channel.sv |
	grep -v "always_ff @(posedge clk) if (ce) begin" | grep -v "kmin_scc.sv:[0-9]*:  always_ff @(posedge clk) begin   // every clock$")
bad+=$(noregs "$ROOT"/rtl/{dec/kmin_scc,vendor/k8000/z8030_scc_channel}.sv)
n=$(grep -c "// every clock$" "$ROOT"/rtl/dec/kmin_scc.sv)
[ -z "$bad" ] && [ "$n" = 1 ] && res "PASS clock enable on every SCC register" ||
	{ echo "$bad"; res "FAIL clock enable on every SCC register"; }
make -s -C "$H" >/dev/null || { echo "FAIL build"; exit 1; }
make -s -C "$ROOT/tests/cpu" >/dev/null || { echo "FAIL tests build"; exit 1; }
make -s -C "$ROOT/tests/cpu" EB=1 >/dev/null 2>&1 || { echo "FAIL big-endian tests build"; exit 1; }
mkdir -p "$H/out"
part_directed() {
for t in $DIRECTED; do
	e=$ROOT/tests/cpu/out/$t.elf
	for l in "${LATS[@]}"; do
		r=$("$H/obj/Vr3000_cpu" --mdlat $l --trace "$H/out/$t.trace" "$e" | tail -1)
		res "$r [$l]"
	done
	case " $GXOK " in *" $t "*)
		GXEMUL_R3KTRACE=$H/out/$t.gxtrace GXEMUL_R3KTRACE_MAX=5000000 \
			timeout 60 gxemul -q -E r3ktest -i "$e" >/dev/null 2>&1
		c=$(python3 -I "$TOOLS/tracecmp.py" --gx "$H/out/$t.gxtrace" "$H/out/$t.trace" | head -1)
		case "$c" in MATCH*) res "PASS $t gxemul $c" ;; *) res "FAIL $t gxemul $c" ;; esac ;;
	esac
done
# FPU latencies and overlap against the R3010 (window times need memory latency 0)
res "$("$H/obj/Vr3000_cpu" --lat 0 "$ROOT/tests/cpu/out/fplat.elf" | python3 -I "$H/fplat.py")"
# partial-store cycles: R3000 read-modify-write, R2000 invalidate
res "$("$H/obj/Vr3000_cpu" --lat 0 "$ROOT/tests/cpu/out/pstime.elf" | python3 -I "$H/pstime.py")"
res "$("$H/obj/Vr3000_cpu" --lat 0 --pws-inval "$ROOT/tests/cpu/out/pstime.elf" | python3 -I "$H/pstime.py" --inval)"
}
part_random() {
for k in $RAND; do
	n=$N; case $k in arith|branch|data|fpu) ;; *) n=$((N / 50)) ;; esac   # one-instruction blocks
	res "$("$H/obj/Vr3000_cpu" --rand $k $RFLAGS --instrs $n --seed 1 --lat 3 | tail -1)"
done
for k in $RAND0; do
	res "$("$H/obj/Vr3000_cpu" --rand $k --kseg0 --instrs $((N / 50)) --seed 4 --lat 3 | tail -1)"
done
# interrupts taken two retires after the line rose
res "$("$H/obj/Vr3000_cpu" --rand tlbdata --irq-rand 18 --instrs 15000 --seed 53 --lat 0 | tail -1) [irq-rand 18]"
res "$("$H/obj/Vr3000_cpu" --rand tlbfetch --irq-rand 12 --seed 51 --lat 2 | tail -1) [irq-rand 12]"
for t in irqrand fpuirq; do
	for l in "${LATS[@]}"; do
		r=$("$H/obj/Vr3000_cpu" --irq-rand 40 $l "$ROOT/tests/cpu/out/$t.elf" | tail -1)
		res "$r [irq-rand $l]"
	done
done
}
part_modes() {
for t in $CE; do
	res "$("$H/obj/Vr3000_cpu" --ce 50 --lat 3 --seed 5 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [ce 50]"
done
res "$("$H/obj/Vr3000_cpu" --ce 50 --irq-rand 40 --lat 3 --seed 6 "$ROOT/tests/cpu/out/fpuirq.elf" | tail -1) [ce 50, irq-rand]"
res "$("$H/obj/Vr3000_cpu" --ce 50 --rand fpu --instrs $((N / 10)) --seed 7 --lat 3 | tail -1) [ce 50]"
# every read waits for the write buffer to drain (cfg_wb_order)
for t in $DIRECTED; do
	res "$("$H/obj/Vr3000_cpu" --wb-order --lat 3 --seed 8 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [wb-order]"
done
for k in $RAND0; do
	res "$("$H/obj/Vr3000_cpu" --wb-order --rand $k --kseg0 --instrs $((N / 50)) --seed 9 --lat 3 | tail -1) [wb-order]"
done
}
part_kn02() {
# KN02: 4-word block refill, 6-deep write buffer
B=$H/obj_16_16_6_r4/Vr3000_cpu; tag="[kn02 refill 4 wb 6]"
make -s -C "$H" lint WB=6 RF=4 >/dev/null 2>&1 && res "PASS lint $tag" || res "FAIL lint $tag"
if make -s -C "$H" WB=6 RF=4 >/dev/null; then
	for t in $DIRECTED; do
		for l in "${LATS[@]}"; do res "$("$B" --mdlat $l "$ROOT/tests/cpu/out/$t.elf" | tail -1) [$l] $tag"; done
	done
	for k in $RAND; do
		n=$N; case $k in arith|branch|data|fpu) ;; *) n=$((N / 50)) ;; esac
		res "$("$B" --rand $k --instrs $n --seed 11 --lat 3 | tail -1) $tag"
	done
	for k in $RAND0; do
		res "$("$B" --rand $k --kseg0 --instrs $((N / 50)) --seed 12 --lat 3 | tail -1) $tag"
	done
	for t in irqrand fpuirq; do
		res "$("$B" --irq-rand 40 --lat 3 --seed 13 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [irq-rand] $tag"
	done
	for t in $CE; do
		res "$("$B" --ce 50 --lat 3 --seed 14 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [ce 50] $tag"
	done
else res "FAIL build $tag"; fi
}
part_caches() {
for c in "${CACHES[@]}"; do
	set -- $c; B=$H/obj_$1_$2_$3$([ "$4" = 1 ] || echo _r$4)/Vr3000_cpu; tag="[caches $1 $2 wb $3 refill $4]"
	make -s -C "$H" lint ICB=$1 DCB=$2 WB=$3 RF=$4 >/dev/null 2>&1 && res "PASS lint $tag" || res "FAIL lint $tag"
	make -s -C "$H" ICB=$1 DCB=$2 WB=$3 RF=$4 >/dev/null || { res "FAIL build $tag"; continue; }
	for t in $DIRECTED; do
		res "$("$B" --lat 3 --seed 2 "$ROOT/tests/cpu/out/$t.elf" | tail -1) $tag"
	done
	for k in $RAND0; do
		res "$("$B" --rand $k --kseg0 --instrs $((N / 50)) --seed 5 --lat 3 | tail -1) $tag"
	done
done
}
part_big_endian() {
# Big-endian: the main runs again
B=$H/obj_be/Vr3000_cpu; tag="[be]"; E=$ROOT/tests/cpu/out_eb
make -s -C "$H" lint BE=1 >/dev/null 2>&1 && res "PASS lint $tag" || res "FAIL lint $tag"
if make -s -C "$ROOT/tests/cpu" EB=1 >/dev/null 2>&1 && make -s -C "$H" BE=1 >/dev/null; then
	for t in $DIRECTED; do
		for l in "${LATS[@]}"; do res "$("$B" --mdlat $l "$E/$t.elf" | tail -1) [$l] $tag"; done
	done
	res "$("$B" --lat 0 "$E/fplat.elf" | python3 -I "$H/fplat.py") $tag"
	res "$("$B" --lat 0 "$E/pstime.elf" | python3 -I "$H/pstime.py") $tag"
	res "$("$B" --lat 0 --pws-inval "$E/pstime.elf" | python3 -I "$H/pstime.py" --inval) $tag"
	for k in $RAND; do
		n=$N; case $k in arith|branch|data|fpu) ;; *) n=$((N / 50)) ;; esac
		res "$("$B" --rand $k --instrs $n --seed 31 --lat 3 | tail -1) $tag"
	done
	for k in $RAND0; do
		res "$("$B" --rand $k --kseg0 --instrs $((N / 50)) --seed 32 --lat 3 | tail -1) $tag"
	done
	res "$("$B" --rand tlbdata --irq-rand 18 --instrs 15000 --seed 33 --lat 0 | tail -1) [irq-rand 18] $tag"
	for t in irqrand fpuirq; do
		for l in "${LATS[@]}"; do res "$("$B" --irq-rand 40 $l "$E/$t.elf" | tail -1) [irq-rand $l] $tag"; done
	done
	for t in $CE; do
		res "$("$B" --ce 50 --lat 3 --seed 34 "$E/$t.elf" | tail -1) [ce 50] $tag"
	done
	res "$("$B" --ce 50 --rand fpu --instrs $((N / 10)) --seed 35 --lat 3 | tail -1) [ce 50] $tag"
else res "FAIL build $tag"; fi
}
part_r2000_3100() {
# R2000 settings at run time. A 3100 in the combined core: D-cache 64 KB of
# the 128 built, one-word refill, partial stores invalidate, 4 of the 6
# buffer entries, PRId 0x0120; the same build at the KN02 settings too.
B=$H/obj_16_17_6_r4_m16_16/Vr3000_cpu; M="--pws-inval --refill1 --dcache-bits 16 --wb-depth 4 --prid 0x0120"
tag="[3100 settings, 16 17 wb 6 refill 4, D min 16]"
make -s -C "$H" lint ICB=16 DCB=17 WB=6 RF=4 DCMIN=16 >/dev/null 2>&1 && res "PASS lint $tag" || res "FAIL lint $tag"
if make -s -C "$H" ICB=16 DCB=17 WB=6 RF=4 DCMIN=16 >/dev/null; then
	for t in $DIRECTED; do
		for l in "${LATS[@]}"; do res "$("$B" $M --mdlat $l "$ROOT/tests/cpu/out/$t.elf" | tail -1) [$l] $tag"; done
		res "$("$B" --lat 3 --seed 2 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [kn02 settings] $tag"
	done
	for k in $RAND0; do
		res "$("$B" $M --rand $k --kseg0 --instrs $((N / 50)) --seed 41 --lat 3 | tail -1) $tag"
	done
	for t in irqrand fpuirq; do
		res "$("$B" $M --irq-rand 40 --lat 3 --seed 42 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [irq-rand] $tag"
	done
	res "$("$B" $M --lat 0 "$ROOT/tests/cpu/out/pstime.elf" | python3 -I "$H/pstime.py" --inval) $tag"
	for d in 1 4 6; do
		res "$("$B" --wb-depth $d --wb-fill --lat 3 --seed 43 "$ROOT/tests/cpu/out/wbdepth.elf" | tail -1) [wb-depth $d, fills] $tag"
	done
	for p in "0x0120 0x0315" "0x0230 0x0340" "0x0220 0x0320"; do
		set -- $p
		res "$("$B" --prid $1 --fcr0 $2 --lat 3 "$ROOT/tests/cpu/out/cpuid.elf" | tail -1) [PRId $1 FCR0 $2] $tag"
	done
else res "FAIL build $tag"; fi
}
part_r2000_iris() {
# An IRIS 4D/20 and 4D/25, big-endian: I 16 or 64 KB, D 8 or 32 KB, one
# chosen at run time; partial stores invalidate, one-word refill, one
# buffer entry (the board's)
B=$H/obj_16_15_4_r4_m14_13_be/Vr3000_cpu; F="--pws-inval --refill1 --wb-depth 1"
make -s -C "$H" lint ICB=16 ICMIN=14 DCB=15 DCMIN=13 RF=4 BE=1 >/dev/null 2>&1 && res "PASS lint [iris]" || res "FAIL lint [iris]"
if make -s -C "$H" ICB=16 ICMIN=14 DCB=15 DCMIN=13 RF=4 BE=1 >/dev/null; then
	for m in "4D/20 --icache-bits 14 --dcache-bits 13 --prid 0x0216" "4D/25 --icache-bits 16 --dcache-bits 15 --prid 0x0220"; do
		set -- $m; tag="[iris $1 settings, be]"; shift; M="$F $*"
		for t in $DIRECTED; do
			res "$("$B" $M --lat 3 --seed 2 "$ROOT/tests/cpu/out_eb/$t.elf" | tail -1) $tag"
		done
		for k in $RAND0; do
			res "$("$B" $M --rand $k --kseg0 --instrs $((N / 50)) --seed 44 --lat 3 | tail -1) $tag"
		done
		res "$("$B" $M --irq-rand 40 --lat 3 --seed 45 "$ROOT/tests/cpu/out_eb/irqrand.elf" | tail -1) [irq-rand] $tag"
		res "$("$B" $M --lat 0 "$ROOT/tests/cpu/out_eb/pstime.elf" | python3 -I "$H/pstime.py" --inval) $tag"
	done
	res "$("$B" --prid 0x0216 --fcr0 0x0315 --lat 3 "$ROOT/tests/cpu/out_eb/cpuid.elf" | tail -1) [PRId 0x0216 FCR0 0x0315, be]"
else res "FAIL build [iris]"; fi
}
part_sdram() {
# SDRAM path: every directed test, interrupts, a shortened random set
for c in "${SYS[@]}"; do
	set -- $c; B=$H/obj_sys$([ "$1" = 1 ] || echo _r$1)/Vr3000_cpu
	tag="[sdram refill $1 cpu $2 MHz]"; F="--cpu-mhz $2 --lat 3"
	make -s -C "$H" sys RF=$1 >/dev/null || { res "FAIL build $tag"; continue; }
	for t in $DIRECTED; do
		res "$("$B" $F --seed 2 "$ROOT/tests/cpu/out/$t.elf" | tail -1) $tag"
	done
	for t in irqrand fpuirq; do
		res "$("$B" $F --irq-rand 40 --seed 3 "$ROOT/tests/cpu/out/$t.elf" | tail -1) [irq-rand] $tag"
	done
	res "$("$B" $F --ce 50 --seed 5 "$ROOT/tests/cpu/out/wbflush.elf" | tail -1) [ce 50] $tag"
	for k in arith branch data fpu; do
		res "$("$B" $F --rand $k --instrs $((N / 100)) --seed 21 | tail -1) $tag"
	done
	for k in $RAND0; do
		res "$("$B" $F --rand $k --kseg0 --instrs $((N / 1000)) --seed 22 | tail -1) $tag"
	done
done
}
part_fpu_int3() {
# The FPU on Int3, big-endian (Sony NEWS)
B=$H/obj_be_fpi3/Vr3000_cpu; tag="[be, FPU on Int3]"; E=$ROOT/tests/cpu/out_eb
make -s -C "$H" lint BE=1 FPI=3 >/dev/null 2>&1 && res "PASS lint $tag" || res "FAIL lint $tag"
if make -s -C "$H" BE=1 FPI=3 >/dev/null; then
	for t in fpuint3 fpu; do
		for l in "${LATS[@]}"; do res "$("$B" $l "$E/$t.elf" | tail -1) [$l] $tag"; done
	done
	res "$("$B" --rand fpu --instrs $N --seed 51 --lat 3 | tail -1) $tag"
	for l in "${LATS[@]}"; do res "$("$B" --irq-rand 40 $l "$E/fpuirq.elf" | tail -1) [irq-rand $l] $tag"; done
else res "FAIL build $tag"; fi
}
part_units() {
make -s -C "$ROOT/tb/fpu" lint >/dev/null 2>&1 && res "PASS fpu unit lint" || res "FAIL fpu unit lint"
make -s -C "$ROOT/tb/fpu" all >/dev/null 2>&1 || res "FAIL fpu unit build"
"$ROOT/tb/fpu/ladder.sh" quick >/dev/null 2>&1
res "$(tail -1 "$ROOT/tb/fpu/obj_dir/ladder.log" | sed 's/^ladder quick: \([0-9]*\) PASS, 0 FAIL$/PASS fpu unit ladder quick: \1/')"
r=$("$H/lutram/run.sh") && res "PASS reads soon after a write: $(grep -c ^PASS <<<"$r") runs" || { grep ^FAIL <<<"$r"; res "FAIL reads soon after a write"; }
make -s -C "$ROOT/tb/sdram" lint >/dev/null 2>&1 && res "PASS sdram lint" || res "FAIL sdram lint"
res "$(make -s -C "$ROOT/tb/sdram" 2>&1 | grep -E '^(PASS|FAIL)|Error' | head -1)"
}
# The parts are independent: J at a time, each with its own log, shown when
# it ends.
PARTS="directed random modes kn02 caches big_endian r2000_3100 r2000_iris sdram fpu_int3 units"
run_part() {
	local log=$H/out/gate_$1.log
	( fails=0; "part_$1"; [ $fails = 0 ] ) >"$log" 2>&1
	local rc=$?
	grep -q '^PASS' "$log" || rc=1
	[ $rc = 0 ] || echo "$1" >>"$H/out/gate_failed"
	{ cat "$log"; echo "part $1: $([ $rc = 0 ] && echo ok || echo FAILED)"; } | cat
}
: >"$H/out/gate_failed"
for p in $PARTS; do
	while [ "$(jobs -rp | wc -l)" -ge "$J" ]; do wait -n; done
	run_part "$p" &
done
wait
bad=$(sort "$H/out/gate_failed" | tr '\n' ' ')
echo "gate: $fails checks failed before the parts; failed parts: ${bad:-none}"
[ $fails = 0 ] && [ -z "$bad" ]
