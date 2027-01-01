# ALU, HI/LO, overflow traps, branch/link basics
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$t0, 0x7fffffff
	li	$t1, 1
	addu	$t2, $t0, $t1
	CHECK	$t2, 0x80000000, 1
	sltiu	$t3, $t1, -1		# imm sign-extends, compares unsigned
	CHECK	$t3, 1, 2
	slti	$t3, $t1, -1
	CHECK	$t3, 0, 3
	li	$t4, 0x80000000
	li	$t5, 33
	srav	$t3, $t4, $t5		# shift amount uses low 5 bits
	CHECK	$t3, 0xc0000000, 4
	nor	$t3, $zero, $zero
	CHECK	$t3, 0xffffffff, 5

	# ADD overflow: trap, destination unchanged, EPC = add
	li	$t2, 0x1234
	EXPECT_EXC 1f
ov_add:	add	$t2, $t0, $t1
	FAIL	6
1:	CHECK	$t2, 0x1234, 7
	LDS	$t3, S_CAUSE
	andi	$t3, $t3, 0x7c
	CHECK	$t3, (12<<2), 8
	LDS	$t3, S_EPC
	CHECKL	$t3, ov_add, 9
	EXPECT_EXC 1f
	addi	$t2, $t0, 1
	FAIL	10
1:	EXPECT_EXC 1f
	sub	$t2, $t4, $t1
	FAIL	11
1:	CHECK	$t2, 0x1234, 12

	# multiply / divide
	li	$t0, -3
	li	$t1, 7
	mult	$t0, $t1
	mflo	$t2
	mfhi	$t3
	CHECK	$t2, -21, 20
	CHECK	$t3, 0xffffffff, 21
	multu	$t0, $t1
	mfhi	$t3
	CHECK	$t3, 6, 22
	nop
	div	$zero, $t0, $t1		# -3/7 = 0 rem -3
	mflo	$t2
	mfhi	$t3
	CHECK	$t2, 0, 23
	CHECK	$t3, -3, 24
	nop
	div	$zero, $t0, $zero	# R3000: lo = 1 (negative dividend), hi = dividend
	mflo	$t2
	mfhi	$t3
	CHECK	$t2, 1, 25
	CHECK	$t3, -3, 26
	nop
	divu	$zero, $t1, $zero
	mflo	$t2
	CHECK	$t2, 0xffffffff, 27
	li	$t0, 0x80000000
	li	$t1, -1
	div	$zero, $t0, $t1
	mflo	$t2
	mfhi	$t3
	CHECK	$t2, 0x80000000, 28
	CHECK	$t3, 0, 29
	mthi	$t1
	mtlo	$zero
	mfhi	$t2
	CHECK	$t2, 0xffffffff, 30

	# branch delay slot always executes; link registers
	li	$t2, 0
	b	1f
	addiu	$t2, $t2, 1
	FAIL	40
1:	CHECK	$t2, 1, 41
	li	$t0, 1
	bltzal	$t0, 2f			# not taken, but r31 is still written
	nop
lnk:	CHECKL	$ra, lnk, 42
	jal	3f
	nop
	FAIL	43
2:	FAIL	44
3:	li	$t0, 0
	la	$t1, 4f
	jalr	$t3, $t1
	addiu	$t0, 5
	FAIL	45
4:	CHECK	$t0, 5, 46
	PASS
