# General exception vector: 0xbfc00180 with SR.BEV set, 0x80000080 clear.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	EXPECT_EXC 1f
	syscall
	FAIL	1
1:	LDS	$t1, S_VEC
	CHECK	$t1, 0x180, 2

	mtc0	$zero, $12			# BEV = 0
	nop
	EXPECT_EXC 1f
	syscall
	FAIL	3
1:	LDS	$t1, S_VEC
	CHECK	$t1, 0x080, 4
	LDS	$t1, S_SR
	li	$t2, SR_BEV
	and	$t1, $t1, $t2
	CHECK	$t1, 0, 5

	li	$t0, SR_BEV
	mtc0	$t0, $12
	nop
	EXPECT_EXC 1f
	break
	FAIL	6
1:	LDS	$t1, S_VEC
	CHECK	$t1, 0x180, 7
	PASS
