# Interrupts: software IP0, hardware Int0 via the test device, IM masking,
# IEc gating, Cause.IP visibility while masked.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	SET_HOOK irq_handler
	lui	$t9, %hi(SCRATCH)
	sw	$zero, %lo(SCRATCH)($t9)
	li	$t0, SR_BEV|0x100|SR_IEc	# IM0, IEc
	mtc0	$t0, $12
	li	$t0, 0x100
	mtc0	$t0, $13			# set software interrupt 0
	nop
	nop
	nop
	LDS	$t1, S_CAUSE
	andi	$t1, 0x17c
	CHECK	$t1, 0x100, 1			# taken, ExcCode 0, IP0 seen

	# hardware Int0 -> IP2, masked first
	li	$t0, SR_BEV|SR_IEc		# IM all zero
	mtc0	$t0, $12
	li	$s0, TESTDEV
	li	$t0, 1
	sw	$t0, IRQSET($s0)
	nop
	nop
	mfc0	$t1, $13
	nop
	andi	$t1, 0xfc00
	CHECK	$t1, 0x400, 2			# pending, visible, not taken
	SET_HOOK irq_handler
	lui	$t9, %hi(SCRATCH)
	sw	$zero, %lo(SCRATCH)($t9)
	li	$t0, SR_BEV|0x400		# IM2 but IEc=0: still not taken
	mtc0	$t0, $12
	nop
	nop
	LDS	$t1, S_CAUSE
	CHECK	$t1, 0, 3
	li	$t0, SR_BEV|0x400|SR_IEc
	mtc0	$t0, $12
	nop
	nop
	nop
	LDS	$t1, S_CAUSE
	andi	$t1, 0xfc7c
	CHECK	$t1, 0x400, 4
	PASS

irq_handler:				# record cause, clear the sources, return
	mfc0	$k0, $13
	lui	$k1, %hi(SCRATCH)
	sw	$k0, %lo(SCRATCH)($k1)
	mtc0	$zero, $13
	lui	$k1, %hi(TESTDEV)
	li	$k0, 0x3f
	sw	$k0, IRQCLR($k1)
	mfc0	$k0, $14
	nop
	jr	$k0
	rfe
