# Random decrements once per cycle, not once per instruction: across a
# MULT/MFLO interlock it drops by at least the multiply latency.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$t2, 7
	li	$t3, 3
	mfc0	$t0, $1
	mult	$t2, $t3
	mflo	$t4
	mfc0	$t1, $1
	nop
	CHECK	$t4, 21, 1
	srl	$t0, 8
	srl	$t1, 8
	subu	$t5, $t0, $t1		# cycles mod 56
	bgtz	$t5, 1f
	nop
	addiu	$t5, 56
1:	sltiu	$t6, $t5, 12
	beqz	$t6, 2f
	nop
	FAIL	2
2:	sltiu	$t6, $t0, 8		# range 8..63
	beqz	$t6, 3f
	nop
	FAIL	3
3:	PASS
