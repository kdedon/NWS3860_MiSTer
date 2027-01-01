# R3010 basics: CpU when CU1=0 (CE=1), FCR0, single/double arithmetic,
# compare + BC1T, divide-by-zero flags, CVT.W rounding.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	EXPECT_EXC 1f
	mfc1	$t0, $f0
	FAIL	1
1:	LDS	$t1, S_CAUSE
	li	$t2, 0x3000007c
	and	$t1, $t1, $t2
	CHECK	$t1, 0x10000000|(11<<2), 2

	li	$t0, SR_BEV|SR_CU1
	mtc0	$t0, $12
	nop
	cfc1	$t1, $0
	nop
	CHECK	$t1, 0x340, 3
	ctc1	$zero, $31

	li	$t0, 0x3f800000		# 1.0f
	mtc1	$t0, $f0
	li	$t0, 0x40000000		# 2.0f
	mtc1	$t0, $f2
	add.s	$f4, $f0, $f2
	mfc1	$t1, $f4
	nop
	CHECK	$t1, 0x40400000, 4

	mtc1	$zero, $f6		# 1.5 double in f6/f7
	li	$t0, 0x3ff80000
	mtc1	$t0, $f7
	mul.d	$f8, $f6, $f6
	mfc1	$t1, $f8
	mfc1	$t2, $f9
	nop
	CHECK	$t1, 0, 5
	CHECK	$t2, 0x40020000, 6

	c.lt.s	$f0, $f2
	nop
	bc1t	2f
	nop
	FAIL	7
2:	c.lt.s	$f2, $f0
	nop
	bc1f	3f
	nop
	FAIL	8
3:	mtc1	$zero, $f10
	div.s	$f12, $f0, $f10		# 1/0, Z disabled: +inf, flag + cause Z
	mfc1	$t1, $f12
	cfc1	$t2, $31
	nop
	CHECK	$t1, 0x7f800000, 9
	CHECK	$t2, 0x00008020, 10

	ctc1	$zero, $31
	li	$t0, 0x40200000		# 2.5f -> 2 (round to nearest even)
	mtc1	$t0, $f14
	cvt.w.s	$f16, $f14
	mfc1	$t1, $f16
	nop
	CHECK	$t1, 2, 11
	PASS
