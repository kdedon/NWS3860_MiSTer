# A pending interrupt unmasked by RFE in a JR delay slot is taken on the
# jump target (EPC = target, BD clear); unmasked by MTC0 SR, it is taken on
# the next instruction.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$s0, TESTDEV
	li	$t0, 1
	sw	$t0, IRQSET($s0)		# Int0 -> IP2, held
	li	$t0, SR_BEV | 0x400 | SR_IEp	# masked by IEc = 0
	mtc0	$t0, $12
	nop
	nop
	EXPECT_EXC_K 1f
	la	$t0, 2f
	jr	$t0
	rfe				# IEc <- IEp
	FAIL	1
2:	nop
	FAIL	2
1:	li	$t0, 1
	sw	$t0, IRQCLR($s0)
	LDS	$t1, S_CAUSE
	li	$t2, 0x8000fc7c
	and	$t1, $t1, $t2
	CHECK	$t1, 0x400, 3
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 4
	LDS	$t1, S_SR
	andi	$t1, 0x3f
	CHECK	$t1, 0x04, 5			# IEc pushed to IEp

	# interrupt on a branch target after RFE in a taken branch's delay slot
	li	$t0, 1
	sw	$t0, IRQSET($s0)
	li	$t0, SR_BEV | 0x400 | SR_IEp
	mtc0	$t0, $12
	nop
	EXPECT_EXC_K 1f
	beq	$zero, $zero, 2f
	rfe
	FAIL	6
2:	nop
	FAIL	7
1:	li	$t0, 1
	sw	$t0, IRQCLR($s0)
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 8

	# MTC0 SR unmasks: taken on the next instruction
	li	$t0, 1
	sw	$t0, IRQSET($s0)
	EXPECT_EXC_K 1f
	li	$t0, SR_BEV | 0x400 | SR_IEc
	mtc0	$t0, $12
2:	nop
	FAIL	9
1:	li	$t0, 1
	sw	$t0, IRQCLR($s0)
	li	$t0, SR_BEV
	mtc0	$t0, $12
	LDS	$t1, S_EPC
	CHECKL	$t1, 2b, 10
	PASS
