# A cached load fills the D-cache line; an isolated load then hits it
# (SR.CM clear) and returns the filled word. A kseg1 store does not update
# the cache, so the cached copy goes stale (write-through only via kseg0).
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$s0, 0x80040000
	li	$s1, 0xa0040000
	li	$t0, 0x5a5a1234
	sw	$t0, 0($s1)
	lw	$t1, 0($s0)		# miss: fill
	nop
	li	$t0, 0x0bad0bad
	sw	$t0, 0($s1)		# uncached store: cache keeps 0x5a5a1234
	lw	$t1, 0($s0)		# hit: stale word
	nop
	CHECK	$t1, 0x5a5a1234, 1
	li	$t0, SR_BEV|SR_IsC
	mtc0	$t0, $12
	nop
	nop
	lw	$t1, 0($s0)		# isolated: hit
	nop
	mfc0	$t2, $12
	nop
	li	$t0, SR_BEV
	mtc0	$t0, $12
	nop
	nop
	CHECK	$t1, 0x5a5a1234, 2
	li	$t3, SR_CM
	and	$t2, $t2, $t3
	CHECK	$t2, 0, 3
	PASS
