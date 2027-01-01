# Interrupt on a branch delay slot: EPC = branch, Cause.BD, the slot runs
# once after the return. The line rises k = 1..24 ticks after the store
# that arms it, in a chain of branches with delay slots; some k must land
# on a slot.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	SET_HOOK irqbd_h
	li	$s1, 1			# k
	li	$s7, 0			# interrupts taken on a delay slot
loop:	li	$s0, 0			# delay slots run
	li	$s6, 0			# interrupts taken
	li	$t0, SR_BEV|0x400|SR_IEc
	mtc0	$t0, $12
	sll	$t2, $s1, 8
	ori	$t2, 1
	lui	$t9, %hi(TESTDEV)
	sw	$t2, IRQDLY($t9)
	.rept	32
	b	1f
	addiu	$s0, 1
1:
	.endr
	li	$t0, SR_BEV
	mtc0	$t0, $12
	CHECK	$s0, 32, 1
	bnez	$s6, 2f
	nop
	FAIL	2
2:	addiu	$s1, 1
	sltiu	$t0, $s1, 25
	bnez	$t0, loop
	nop
	bnez	$s7, 3f
	nop
	FAIL	3
3:	PASS

irqbd_h:
	mfc0	$k0, $13
	mfc0	$k1, $14
	andi	$s4, $k0, 0x7c
	beqz	$s4, 1f
	nop
	FAIL	50
1:	bgez	$k0, 2f			# BD clear
	nop
	lw	$s4, 0($k1)		# EPC must be one of the chain's branches
	li	$t8, 0x10000001
	beq	$s4, $t8, 3f
	nop
	FAIL	51
3:	addiu	$s7, 1
2:	addiu	$s6, 1
	lui	$s4, %hi(TESTDEV)
	li	$k0, 0x3f
	sw	$k0, IRQCLR($s4)
	lw	$k0, IRQSET($s4)	# lines are clear once this read returns
	jr	$k1
	rfe
