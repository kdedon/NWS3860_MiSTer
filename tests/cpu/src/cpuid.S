# PRId and FCR0 read what the configuration says (test device PRID and
# FCR0); writes to either change nothing.
#include "../r3k_test.inc"
	.equ	PRID, 0x28
	.equ	FCR0, 0x2c
	.text
	.globl	test_main
test_main:
	lui	$t9, %hi(TESTDEV)
	lw	$s0, PRID($t9)
	lw	$s1, FCR0($t9)
	mfc0	$t0, $15
	nop
	bne	$t0, $s0, f1
	nop
	li	$t0, 0xffff
	mtc0	$t0, $15
	nop
	nop
	mfc0	$t0, $15
	nop
	bne	$t0, $s0, f2
	nop
	li	$t0, SR_BEV|SR_CU1
	mtc0	$t0, $12
	nop
	nop
	cfc1	$t1, $0
	nop
	bne	$t1, $s1, f3
	nop
	PASS
f1:	FAIL	1
f2:	FAIL	2
f3:	FAIL	3
