# The FPU on Int3 (a CPU built with FPU_INT = 3): a trap arrives with
# Cause.IP5 alone, SR bit 13 masks it, SR bit 15 has no say, and a masked
# one stays pending until it is unmasked.
#include "../r3k_test.inc"
	.equ	S_FCR,  24
	.equ	FPIP,   0x2000

	.macro	EXPECT_FPE lbl
	SET_HOOK fpe_record
	la	$t8, \lbl
	lui	$t9, %hi(SCRATCH)
	sw	$t8, %lo(SCRATCH+16)($t9)
	.endm

	.text
	.globl	test_main
test_main:
	li	$t0, SR_BEV|SR_CU1
	mtc0	$t0, $12
	nop
	nop
	mtc1	$zero, $f10
	li	$t0, 0x800			# EV
	ctc1	$t0, $31

	# bit 13 set, bit 15 clear: precise trap
	li	$t0, SR_BEV|SR_CU1|FPIP|SR_IEc
	mtc0	$t0, $12
	EXPECT_FPE 2f
1:	div.s	$f12, $f10, $f10
	FAIL	1
2:	LDS	$t1, S_CAUSE
	CHECK	$t1, FPIP, 2
	LDS	$t1, S_EPC
	CHECKL	$t1, 1b, 3
	LDS	$t1, S_FCR
	CHECK	$t1, 0x10800, 4

	# every other bit set, 15 included: no trap, pending
	lui	$t9, %hi(EXC_HOOK)
	sw	$zero, %lo(EXC_HOOK)($t9)
	li	$t0, 0x800
	ctc1	$t0, $31
	li	$t0, SR_BEV|SR_CU1|(0xfc00 & ~FPIP)|SR_IEc
	mtc0	$t0, $12
	nop
	nop
	div.s	$f12, $f10, $f10
	cfc1	$t1, $31
	nop
	nop
	CHECK	$t1, 0x10800, 5
	mfc0	$t1, $13
	nop
	andi	$t1, $t1, 0xfc00
	CHECK	$t1, FPIP, 6

	# unmasked: taken
	EXPECT_FPE 3f
	li	$t0, SR_BEV|SR_CU1|FPIP|SR_IEc
	mtc0	$t0, $12
	nop
	nop
	nop
	nop
	nop
	FAIL	7
3:	LDS	$t1, S_CAUSE
	CHECK	$t1, FPIP, 8
	PASS

fpe_record:
	lui	$k1, %hi(SCRATCH)
	mfc0	$k0, $13
	nop
	sw	$k0, %lo(SCRATCH+S_CAUSE)($k1)
	mfc0	$k0, $14
	nop
	sw	$k0, %lo(SCRATCH+S_EPC)($k1)
	cfc1	$k0, $31
	nop
	nop
	sw	$k0, %lo(SCRATCH+S_FCR)($k1)
	ctc1	$zero, $31
	lw	$k0, %lo(SCRATCH+16)($k1)
	nop
	jr	$k0
	rfe
