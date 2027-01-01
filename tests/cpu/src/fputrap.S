# R3010 on the integer pipeline: CpU for every COP1 class with CU1=0,
# LWC1/SWC1/MFC1/MTC1/CFC1/CTC1 data paths, BC1T/BC1F after a compare
# with and without the one-instruction gap, and precise FP interrupts
# (Int5 = IP7): EPC at the FP instruction, BD in a delay slot, destination
# and flags untouched, masked traps left pending.
#include "../r3k_test.inc"
	.equ	S_FCR,  24
	.equ	IP7,    0x8000
	.equ	SR_FP,  SR_BEV|SR_CU1|IP7|SR_IEc

	# next exception is recorded by fpe_record (cause, epc, fcr31), which
	# clears FCR31 and resumes at lbl
	.macro	EXPECT_FPE lbl
	SET_HOOK fpe_record
	la	$t8, \lbl
	lui	$t9, %hi(SCRATCH)
	sw	$t8, %lo(SCRATCH+16)($t9)
	.endm

	# CPU_OFF insn: insn with CU1=0 raises CpU, CE=1
	.macro	CPU_OFF code, insn:vararg
	EXPECT_EXC 1f
	\insn
	FAIL	\code
1:	LDS	$t1, S_CAUSE
	li	$t2, 0x3000007c
	and	$t1, $t1, $t2
	CHECK	$t1, 0x10000000|(11<<2), \code
	.endm

	.data
	.align	3
buf:	.word	0x3f800000, 0x40490fdb, 0x00000000, 0x3ff00000
	.word	0, 0, 0, 0
	.text
	.globl	test_main
test_main:
	la	$s0, buf
	CPU_OFF	1, mfc1 $t0, $f0
	CPU_OFF	2, mtc1 $t0, $f0
	CPU_OFF	3, cfc1 $t0, $31
	CPU_OFF	4, ctc1 $zero, $31
	CPU_OFF	5, bc1t 9f
	CPU_OFF	6, add.s $f0, $f0, $f0
	CPU_OFF	7, lwc1 $f0, 0($s0)
	CPU_OFF	8, swc1 $f0, 0($s0)
	CPU_OFF	9, c.eq.d $f0, $f2
9:
	li	$t0, SR_BEV|SR_CU1
	mtc0	$t0, $12
	nop
	ctc1	$zero, $31

	# data paths
	li	$t0, 0x12345678
	mtc1	$t0, $f1
	li	$t1, 5
	mfc1	$t1, $f1
	move	$t2, $t1		# load delay: old t1
	CHECK	$t1, 0x12345678, 10
	CHECK	$t2, 5, 11
	li	$t3, 7
	mfc1	$t3, $f1
	addiu	$t4, $t3, 0		# old t3 in the delay slot
	CHECK	$t4, 7, 12
	lwc1	$f2, 4($s0)
	mfc1	$t1, $f2		# LWC1 result used at once
	nop
	CHECK	$t1, 0x40490fdb, 13
	lwc1	$f4, 8($s0)		# double 1.0 in f4/f5
	lwc1	$f5, 12($s0)
	add.d	$f6, $f4, $f4
	swc1	$f6, 16($s0)
	swc1	$f7, 20($s0)
	lw	$t1, 16($s0)
	lw	$t2, 20($s0)
	nop
	CHECK	$t1, 0, 14
	CHECK	$t2, 0x40000000, 15
	lui	$t5, 0x2000		# cached alias of buf
	subu	$t5, $s0, $t5
	swc1	$f2, 24($t5)
	lwc1	$f8, 24($t5)
	lwc1	$f9, 24($s0)
	mfc1	$t1, $f8
	mfc1	$t2, $f9
	nop
	CHECK	$t1, 0x40490fdb, 16
	CHECK	$t2, 0x40490fdb, 17
	li	$t0, -1
	ctc1	$t0, $31		# cause + enables: Int5, but IEc is 0
	cfc1	$t1, $31
	ctc1	$zero, $31
	cfc1	$t2, $0
	cfc1	$t3, $5
	nop
	CHECK	$t1, 0x0083ffff, 18
	CHECK	$t2, 0x340, 19
	CHECK	$t3, 0, 20
	mfc0	$t1, $13
	nop
	andi	$t1, $t1, IP7
	CHECK	$t1, 0, 21

	# BC1T/BC1F on CpCond1: one instruction after the compare, and straight after
	lwc1	$f0, 0($s0)		# 1.0
	mtc1	$zero, $f10		# 0.0 single and double
	mtc1	$zero, $f11
	c.lt.s	$f10, $f0
	nop
	bc1t	1f
	nop
	FAIL	22
1:	c.lt.s	$f0, $f10
	bc1t	2f
	nop
	b	3f
	nop
2:	FAIL	23
3:	c.eq.s	$f0, $f0
	bc1f	4f
	li	$t0, 1			# delay slot runs either way
	b	5f
	nop
4:	FAIL	24
5:	CHECK	$t0, 1, 25
	c.le.d	$f4, $f10		# 1.0 <= 0.0: false
	bc1f	6f
	nop
	FAIL	56
6:

	# precise V trap: 0/0 with EV set
	li	$s7, SR_FP
	mtc0	$s7, $12
	li	$t0, 0x800 | 0x4	# EV, flag U set beforehand
	ctc1	$t0, $31
	li	$t0, 0x55555555
	mtc1	$t0, $f12
	EXPECT_FPE 2f
1:	div.s	$f12, $f10, $f10
	FAIL	26
2:	LDS	$t1, S_CAUSE
	CHECK	$t1, IP7, 27		# Int, not BD
	LDS	$t1, S_EPC
	CHECKL	$t1, 1b, 28
	LDS	$t1, S_FCR
	CHECK	$t1, 0x10000|0x800|0x4, 29	# cause V, flags untouched
	mfc1	$t1, $f12
	nop
	CHECK	$t1, 0x55555555, 30

	# in a delay slot: EPC = branch, BD
	li	$t0, 0x800
	ctc1	$t0, $31
	EXPECT_FPE 2f
1:	beq	$zero, $zero, 3f
	sub.s	$f12, $f10, $f10	# 0 - 0 = 0, no trap
	FAIL	31
3:	nop
	EXPECT_FPE 2f
	li	$t0, 0x7f800000		# inf
	mtc1	$t0, $f14
	nop
1:	bne	$zero, $zero, 4f
	sub.s	$f12, $f14, $f14	# inf - inf: V
	FAIL	32
4:	FAIL	33
2:	LDS	$t1, S_CAUSE
	CHECK	$t1, 0x80000000|IP7, 34
	LDS	$t1, S_EPC
	CHECKL	$t1, 1b, 35

	# E on a denormal operand, no enable needed
	ctc1	$zero, $31
	li	$t0, 1
	mtc1	$t0, $f16
	EXPECT_FPE 2f
1:	add.s	$f18, $f16, $f0
	FAIL	36
2:	LDS	$t1, S_FCR
	CHECK	$t1, 0x20000, 37
	LDS	$t1, S_EPC
	CHECKL	$t1, 1b, 38

	# overflow with EO: cause O and I
	li	$t0, 0x200
	ctc1	$t0, $31
	li	$t0, 0x7f000000
	mtc1	$t0, $f20
	EXPECT_FPE 2f
1:	mul.s	$f22, $f20, $f20
	FAIL	39
2:	LDS	$t1, S_FCR
	CHECK	$t1, 0x5000|0x200, 40
	# divide by zero with EZ
	li	$t0, 0x400
	ctc1	$t0, $31
	EXPECT_FPE 2f
1:	div.d	$f24, $f4, $f10
	FAIL	41
2:	LDS	$t1, S_FCR
	CHECK	$t1, 0x8000|0x400, 57

	# masked: the op completes without a write, the interrupt waits for IEc
	li	$t0, SR_FP & ~SR_IEc
	mtc0	$t0, $12
	li	$t0, 0x800
	ctc1	$t0, $31
	li	$t0, 0x66666666
	mtc1	$t0, $f26
	SET_HOOK fpe_record
	div.s	$f26, $f10, $f10
	mfc1	$t1, $f26
	cfc1	$t2, $31
	nop
	CHECK	$t1, 0x66666666, 42
	CHECK	$t2, 0x10800, 43
	mfc0	$t1, $13
	nop
	andi	$t1, $t1, IP7
	CHECK	$t1, IP7, 44
	EXPECT_FPE 2f
	mtc0	$s7, $12		# IEc = 1: taken here or just after
	nop
	nop
	FAIL	45
2:	LDS	$t1, S_CAUSE
	andi	$t1, $t1, 0x7c
	CHECK	$t1, 0, 46

	# CTC1 setting a cause with its enable raises the interrupt
	li	$t0, 0x800 | 0x10000
	EXPECT_FPE 2f
	ctc1	$t0, $31
	nop
	nop
	nop
	FAIL	47
2:	LDS	$t1, S_CAUSE
	CHECK	$t1, IP7, 48

	# LWC1/SWC1 address errors and a bus error on LWC1
	EXPECT_EXC 1f
	lwc1	$f0, 2($s0)
	FAIL	49
1:	LDS	$t1, S_CAUSE
	CHECK	$t1, 4<<2, 50
	EXPECT_EXC 1f
	swc1	$f0, 1($s0)
	FAIL	51
1:	LDS	$t1, S_CAUSE
	CHECK	$t1, 5<<2, 52
	li	$t5, BERR
	EXPECT_EXC 1f
	lwc1	$f2, 0($t5)
	FAIL	53
1:	LDS	$t1, S_CAUSE
	CHECK	$t1, 7<<2, 54
	mfc1	$t1, $f2
	nop
	CHECK	$t1, 0x40490fdb, 55
	PASS

fpe_record:
	lui	$k0, %hi(SCRATCH)
	sw	$zero, %lo(EXC_HOOK)($k0)
	mfc0	$k1, $13
	nop
	sw	$k1, %lo(SCRATCH+0)($k0)
	mfc0	$k1, $14
	nop
	sw	$k1, %lo(SCRATCH+4)($k0)
	cfc1	$k1, $31
	nop
	sw	$k1, %lo(SCRATCH+S_FCR)($k0)
	ctc1	$zero, $31
	lw	$k0, %lo(SCRATCH+16)($k0)
	nop
	jr	$k0
	rfe
