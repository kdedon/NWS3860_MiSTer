#!/bin/bash
# Every register that NWS3860.sdc gives two clocks must load only with the
# R3000's clock enable. Greps the always_ff blocks and names behind those
# constraints.   check_ce.sh [repo]
cd "${1:-$(dirname "$0")/../../..}" || exit 1
fails=0
res() { [ -z "$2" ] && echo "PASS $1" || { echo "$2"; echo "FAIL $1"; fails=$((fails + 1)); }; }

bad=$(grep -n "always_ff" rtl/cpu/*.sv rtl/fpu/*.sv | grep -v "/r3000_throttle.sv:" |
	grep -v "always_ff @(posedge clk) if (en[) ]" | grep -v '\$error')
write='      always_ff @(posedge clk) if (w_v[b]) mem[w_addr] <= w_data[b];'
n=$(grep -cFx -- "$write" rtl/cpu/ce_lutram.sv)
bad=$(echo "$bad" | grep -vF "rtl/cpu/ce_lutram.sv:$(grep -nFx -m1 -- "$write" rtl/cpu/ce_lutram.sv | cut -d: -f1):")
[ "$n" = 1 ] || bad="$bad ce_lutram: $n writes of mem, 1 expected"
res "u_r3000: every register steps with en, but for the MLABs in ce_lutram" "$bad"

# An MLAB takes its write pins on every clock. In ce_lutram they are the
# registers w_*, loaded in one block that steps with en; no other module of
# the R3000 has an MLAB.
bad=$(grep -nE 'ramstyle *= *"[^"]*MLAB' rtl/cpu/*.sv rtl/fpu/*.sv | grep -v "^rtl/cpu/ce_lutram.sv:")
bad+=$(awk '
	{ sub(/\/\/.*/, "") }
	/always_ff @\(posedge clk\) if \(en\) begin$/ { blk = 1 }
	{ line = $0
	  while (match(line, /(^|[^a-z_0-9])w_(v|addr|data)(\[[^]]*\])? *<?=[^=]/)) {
		t = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
		if (t ~ /<=/ && blk) { sub(/ *<=.*/, "", t); gsub(/[^a-z_]/, "", t); n[t]++ }
		else if ($0 !~ /^  initial w_v = /) print " ce_lutram:" NR ": " $0 } }
	/^  end$/ { blk = 0 }
	END { if (n["w_v"] != 1 || n["w_addr"] != 1 || n["w_data"] != 1) print " ce_lutram: w_* not each loaded once with en" }' \
	rtl/cpu/ce_lutram.sv)
res "u_r3000: the MLABs' write pins come from registers that step with en" "$bad"

# The altdpram of synthesis: the same pins, and every setting spelt as
# Quartus knows it, since it drops an unknown one with a warning.
bad=$(grep -nE '\baltdpram\b' rtl/cpu/*.sv rtl/fpu/*.sv | grep -v "^rtl/cpu/ce_lutram.sv:")
want='altdpram #(
.intended_device_family("CycloneV"), .lpm_type("altdpram"), .ram_block_type("MLAB"),
.width(W), .widthad(AW), .numwords(2**AW), .width_byteena(1),
.indata_reg("INCLOCK"), .indata_aclr("OFF"), .wraddress_reg("INCLOCK"), .wraddress_aclr("OFF"),
.wrcontrol_reg("INCLOCK"), .wrcontrol_aclr("OFF"), .rdaddress_reg("UNREGISTERED"), .rdaddress_aclr("OFF"),
.rdcontrol_reg("UNREGISTERED"), .rdcontrol_aclr("OFF"), .outdata_reg("UNREGISTERED"), .outdata_aclr("OFF"),
.read_during_write_mode_mixed_ports("DONT_CARE")
) mem (
.inclock(clk), .inclocken(1'\''b1), .wren(w_v[b]), .wraddress(w_addr), .data(w_data[b]), .rdaddress(raddr[r]), .q(word) );'
got=$(sed 's@//.*@@' rtl/cpu/ce_lutram.sv | awk '/^ *altdpram /, /\);/')
[ "$(tr -d ' \t\n' <<<"$want")" = "$(tr -d ' \t\n' <<<"$got")" ] || bad="$bad ce_lutram: altdpram is not as expected: $(diff <(tr ',' '\n' <<<"$want" | tr -d ' \t' | grep .) <(tr ',' '\n' <<<"$got" | tr -d ' \t' | grep .) | grep '^>' | head -5 | tr '\n' ' ')"
res "u_r3000: the altdpram has its pins and settings" "$bad"

# In these files a ce_* register is assigned only in blocks that open with
# "if (ce)", and those blocks assign nothing else.
check() {
	awk -v f="$1" '
		/always_(ff|comb)/ { blk = ($0 ~ /always_ff @\(posedge clk\) if \(ce\)/); ff = /always_ff/ }
		/^  (assign|logic|end$)/ && !/always/ { if ($0 !~ /^  end/) ff = 0 }
		ff && /<=/ {
			line = $0; sub(/\/\/.*/, "", line)
			while (match(line, /(^|[ ;{(])[a-z_0-9]+(\[[^]]*\])? *<= /)) {
				t = substr(line, RSTART, RLENGTH); line = substr(line, RSTART + RLENGTH)
				gsub(/[ ;{(]/, "", t); sub(/(\[.*)?<=.*/, "", t)
				if (line ~ /^[^;]*\)/ && t == "") continue
				isce = (t ~ /^ce_/)
				if (isce != blk) print f ":" NR ": " t
			}
		}' "$1"
}
res "n38_top ce_* registers" "$(check rtl/news/n38_top.sv)"
if [ -f rtl/news/n38_cpu_io.sv ]; then
	res "n38_cpu_io ce_* registers" "$(check rtl/news/n38_cpu_io.sv)"
else
	echo "SKIP n38_cpu_io.sv is not there yet"
fi

if [ -f rtl/news/n38_core.sv ]; then
	bad=
	grep -Eq "\) *u_r3000 *\(|r3000_r3010 +u_r3000" rtl/news/n38_core.sv || bad="no instance u_r3000"
	grep -Eq "\) *u_cpu_io *\(|n38_cpu_io +u_cpu_io" rtl/news/n38_core.sv || bad="$bad no instance u_cpu_io"
	res "instance names in n38_core" "$bad"
else
	echo "SKIP n38_core.sv is not there yet"
fi

# 68030: every register steps on ce or ce_f; the cache's three blocks without
# an enable need the snoop port tied off; the SDC must name every ce_f one.
bad=$(grep -nE "always *@ *\(posedge clk" rtl/m68k/*.v |
	grep -vE "if \((ce|ce_f|ce_r|mwe|tag_we)\)")
n=$(echo "$bad" | grep -c "ap030_cache.v:")
[ "$n" = 3 ] && bad=$(echo "$bad" | grep -v "ap030_cache.v:")
grep -q "\.snoop_we(1'b0)" rtl/news/n38_iop_cpu.sv || bad="$bad snoop port in use"
grep -qE "wire +mwe += ce &&" rtl/m68k/ap030_regfile.v || bad="$bad mwe without ce"
grep -qE "wire +tag_we = ce &&" rtl/m68k/ap030_cache.v || bad="$bad tag_we without ce"
res "68030: every register steps with ce or ce_f" "$bad"
bad=
for r in $(awk '/always @\(posedge clk\)/ { f = /if \(ce_f\)/ } /^always @\*|^assign|^wire/ { f = 0 }
	f { sub(/\/\/.*/, ""); n = split($0, p, ";"); for (i = 1; i <= n; i++)
		if (match(p[i], /[a-z_0-9]+ *<=/)) { t = substr(p[i], RSTART, RLENGTH); sub(/ *<=/, "", t); print t } }' \
	rtl/m68k/ap030_bus.v rtl/m68k/ap030_core.v | sort -u); do
	grep -q "|$r\*" NWS3860.sdc || bad="$bad $r"
done
res "68030: the SDC names every ce_f register" "$bad"

bad=$(grep -n "always_ff" rtl/dec/kmin_scc.sv rtl/vendor/k8000/z8030_scc_channel.sv |
	grep -v "always_ff @(posedge clk) if (ce) begin" | grep -v "begin   // every clock$")
res "SCC: every register steps with its enable" "$bad"

bad=
for f in rtl/news/*.sv rtl/m68k/*.v; do grep -q " $f\$" files.qip || bad="$bad $f not in files.qip"; done
for f in $(grep -o "[^ ]*\.\(sv\|v\|vhd\|sdc\|qip\)$" files.qip); do [ -f "$f" ] || bad="$bad $f missing"; done
res "files.qip" "$bad"
bad=$(scripts/mkpll.py --check && tb/news/vid225/check_pll.py rtl/pll/pll_vid.v sys/pll_hdmi/pll_hdmi_0002.v rtl/news/news_fbscan.sv) && bad=
res "PLL" "$bad"
exit $fails
