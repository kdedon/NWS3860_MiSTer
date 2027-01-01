# IBE on a branch delay slot fetched from a mapped page that points at the
# bus-error window, cached and uncached: EPC = branch, Cause.BD.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$t0, 0
	li	$t1, 0x80000000		# unique kseg0 VPNs never match
1:	mtc0	$t1, $10
	mtc0	$zero, $2
	sll	$t2, $t0, 8
	mtc0	$t2, $0
	nop
	tlbwi
	addiu	$t0, 1
	addiu	$t1, 0x1000
	sltiu	$t2, $t0, 64
	bnez	$t2, 1b
	nop
	li	$t0, 0x02a00008		# jr s5 at the end of a RAM page
	li	$t1, 0xa0046ffc
	sw	$t0, 0($t1)
	li	$t0, 0x00d00000		# 0x00d00000 -> RAM 0x46000
	mtc0	$t0, $10
	li	$t0, 0x00046300		# V G
	mtc0	$t0, $2
	li	$t0, 10 << 8
	mtc0	$t0, $0
	nop
	tlbwi
	li	$s3, 0x1f800300		# 0x00d01000 -> bus-error window: V G, then N V G
	li	$s1, 2
6:	li	$t0, 0x00d01000
	mtc0	$t0, $10
	mtc0	$s3, $2
	li	$t0, 11 << 8
	mtc0	$t0, $0
	nop
	tlbwi
	la	$s5, f12
	li	$s2, 0x00d00ffc
	EXPECT_EXC 7f
	jr	$s2
	nop
	FAIL	12
7:	LDS	$t1, S_CAUSE
	li	$t2, 0x8000007c
	and	$t1, $t1, $t2
	CHECK	$t1, 0x80000000|(6<<2), 13
	LDS	$t1, S_EPC
	bne	$t1, $s2, f14
	nop
	addiu	$s1, -1
	bnez	$s1, 6b
	ori	$s3, 0x800
	PASS
f12:	FAIL	12
f14:	FAIL	14
