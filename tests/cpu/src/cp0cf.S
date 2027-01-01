# CFC0 is not a Reserved Instruction: the R3000 raises RI only for an
# undefined major opcode or SPECIAL function. CFC0 reads the CP0 register
# like MFC0, with the load delay. Ultrix's FP emulator runs
# "cfc0 t8, $14" (EPC) when it emulates a CVT.W that trapped E (operand out
# of range), in kernel mode inside the FP interrupt.
#include "../r3k_test.inc"
	.equ	IP7,    0x8000
	.equ	SR_FP,  SR_BEV|SR_CU1|IP7|SR_IEc

	.data
	.align	3
two31:	.word	0x00000000, 0x41e00000		# 2^31 as a double
	.text
	.globl	test_main
test_main:
	# a plain CFC0 of SR and of EPC (set by a syscall)
	li	$t0, SR_BEV|SR_CU1
	mtc0	$t0, $12
	nop
	cfc0	$t1, $12
	li	$t2, 5
	cfc0	$t2, $12
	move	$t3, $t2		# load delay: old t2
	CHECK	$t1, SR_BEV|SR_CU1, 1
	CHECK	$t3, 5, 2
	CHECK	$t2, SR_BEV|SR_CU1, 3
	EXPECT_EXC 1f
2:	syscall
	FAIL	4
1:	cfc0	$t1, $14
	nop
	CHECKL	$t1, 2b, 5

	# Ultrix's emulator: CVT.W.D of 2^31 traps E; the handler reads EPC
	# with CFC0 and loads the word before it
	li	$t0, SR_FP
	mtc0	$t0, $12
	ctc1	$zero, $31
	la	$t0, two31
	lwc1	$f2, 0($t0)
	lwc1	$f3, 4($t0)
	SET_HOOK fpe_cfc0
	li	$s0, 0
	.word	0x00000003		# the word the emulator compares with 3
3:	cvt.w.d	$f4, $f2
	FAIL	6
4:	CHECKL	$s0, 3b, 7
	CHECK	$s1, 3, 8
	CHECK	$s2, 0x8000|(0<<2), 9
	CHECK	$s3, 0x20000, 10
	PASS

fpe_cfc0:
	lui	$k0, %hi(EXC_HOOK)
	sw	$zero, %lo(EXC_HOOK)($k0)
	mfc0	$s2, $13
	cfc1	$s3, $31
	cfc0	$s0, $14
	nop
	addi	$k1, $s0, -4
	lw	$s1, 0($k1)
	ctc1	$zero, $31
	la	$k0, 4b
	jr	$k0
	rfe
