# MULT/DIV interlock: MFHI/MFLO right after the op wait for the result,
# results and the R3000 special cases.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$t0, 0x12345678
	li	$t1, 0x9abcdef0
	multu	$t0, $t1
	mfhi	$t2			# no nops: hardware interlock
	mflo	$t3
	CHECK	$t2, 0x0b00ea4e, 1
	CHECK	$t3, 0x242d2080, 2
	mult	$t0, $t1
	mflo	$t3
	mfhi	$t2
	CHECK	$t2, 0xf8cc93d6, 3	# signed
	CHECK	$t3, 0x242d2080, 4

	li	$t0, -7
	li	$t1, 2
	div	$zero, $t0, $t1
	mfhi	$t2
	mflo	$t3
	CHECK	$t2, -1, 5
	CHECK	$t3, -3, 6
	divu	$zero, $t0, $t1
	mflo	$t3
	CHECK	$t3, 0x7ffffffc, 7

	li	$t0, 0x80000000
	li	$t1, -1
	div	$zero, $t0, $t1
	mflo	$t3
	mfhi	$t2
	CHECK	$t3, 0x80000000, 8
	CHECK	$t2, 0, 9

	li	$t0, 5
	div	$zero, $t0, $zero
	mflo	$t3
	mfhi	$t2
	CHECK	$t3, -1, 10
	CHECK	$t2, 5, 11

	# independent work overlaps the divide
	li	$t0, 100
	li	$t1, 7
	divu	$zero, $t0, $t1
	addiu	$t4, $zero, 1
	addiu	$t4, 1
	sll	$t4, 2
	mfhi	$t2
	CHECK	$t4, 8, 12
	CHECK	$t2, 2, 13
	mflo	$t3
	CHECK	$t3, 14, 14
	PASS
