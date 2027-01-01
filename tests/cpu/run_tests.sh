#!/bin/bash
# Build the tests and run each on gxemul (golden, r3ktest machine, traced) and
# r3kiss, then diff the two traces.
# usage: run_tests.sh [test ...]   (default: all src/*.S)
H=$(cd "$(dirname "$0")" && pwd); . "$H/../../tools/env.sh"
make -s -C "$H" >/dev/null || exit 1
tests=${*:-$(cd "$H/src" && ls *.S | sed 's/\.S$//')}
for t in $tests; do
	e=$H/out/$t.elf
	g=$(GXEMUL_R3KTRACE=$H/out/$t.gxtrace GXEMUL_R3KTRACE_MAX=5000000 \
		timeout 120 gxemul -q -E r3ktest -i "$e" 2>&1 | tail -1)
	i=$(r3kiss -n 5000000 -t "$H/out/$t.trace" "$e" | tail -1 | cut -d' ' -f1,3)
	c=$(python3 -I "$TOOLS/tracecmp.py" "$H/out/$t.gxtrace" "$H/out/$t.trace" | head -1)
	printf "%-10s gxemul: %-34.34s r3kiss: %-12s cmp: %s\n" "$t" "$g" "$i" "$c"
done
