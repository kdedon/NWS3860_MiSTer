# Branch delay slot: the slot always executes, link registers, not-taken
# links, every condition at its boundary.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$t0, 0
	b	1f
	addiu	$t0, 1			# delay slot executes
	addiu	$t0, 100		# skipped
1:	CHECK	$t0, 1, 1

	li	$t0, 0
	li	$t1, 1
	bne	$t1, $t1, 1f		# not taken: slot and fall-through execute
	addiu	$t0, 1
	addiu	$t0, 2
1:	CHECK	$t0, 3, 2

	# each condition: taken at 0 / -1 / 1 as the instruction defines
	li	$s0, 0
	li	$t1, -1
	li	$t2, 1
	blez	$zero, 1f
	nop
	FAIL	3
1:	bgtz	$zero, 2f
	nop
	bltz	$t1, 1f
	nop
2:	FAIL	4
1:	bgez	$zero, 1f
	nop
	FAIL	5
1:	bltz	$zero, 2f
	nop
	bgtz	$t2, 1f
	nop
2:	FAIL	6
1:	blez	$t2, 2f
	nop
	bgez	$t1, 2f
	nop
	beq	$t1, $t2, 2f
	nop
	beq	$t2, $t2, 1f
	nop
2:	FAIL	7

	# links: JAL, BGEZAL taken, BLTZAL not taken, JALR with rd != 31
1:	jal	3f
	li	$s1, 0x55		# delay slot runs before the target
ret1:	CHECK	$s1, 0x55, 8
	la	$t8, ret1
	bne	$s2, $t8, 9f
	nop
	li	$ra, 0
	bgezal	$zero, 4f
	nop
ret2:	li	$ra, 0
	bltzal	$t2, 9f			# not taken, r31 still written
	nop
ret3:	CHECKL	$ra, ret3, 10
	la	$t3, 5f
	jalr	$s3, $t3
	nop
ret4:	CHECKL	$s3, ret4, 11

	# branch on a value written by the previous instruction (forwarding)
	li	$t6, 7
	addiu	$t6, -7
	beqz	$t6, 1f
	nop
	FAIL	14
1:	PASS

3:	move	$s2, $ra
	jr	$ra
	nop
4:	CHECKL	$ra, ret2, 15
	b	ret2
	nop
5:	jr	$s3
	nop
9:	FAIL	16
