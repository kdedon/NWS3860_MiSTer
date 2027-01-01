# FPU latency and overlap windows for the bench (MARK writes between them),
# run twice from kseg0; the second pass is measured. Each item is a pair of
# windows: the same code with a short and a long run of the measured
# sequence, closed by an MFC1 that waits for the last result. Window pair
# differences divided by the run-length difference give cycles per op.
# Overlap items compare windows that differ only in independent work that
# should hide in the light cycles of a multiply or divide. Windows that
# only change FCR31 separate items 21 and 22.
#include "../r3k_test.inc"
	.equ	MARK, 0x1c
	.text
	.globl	test_main
test_main:
	li	$t0, SR_BEV|SR_CU1
	mtc0	$t0, $12
	nop
	la	$s0, windows
	li	$t1, 0x20000000
	subu	$s0, $s0, $t1		# kseg0 alias of the RAM copy
	jalr	$s0			# warm the I-cache
	nop
	jalr	$s0
	nop
	PASS

	.macro	REP n, insns:vararg
	.rept	\n
	\insns
	.endr
	.endm

	# WIN n, insns: MARK, n x insns, wait for fd, MARK
	.macro	WIN n, fd, insns:vararg
	cfc1	$t0, $31		# drain
	sw	$zero, MARK($t7)
	REP	\n, \insns
	mfc1	$t0, \fd
	nop
	.endm

	.macro	PAIR fd, insns:vararg
	WIN	4, \fd, \insns
	WIN	12, \fd, \insns
	.endm

	.macro	LDS1 fr, val
	li	$t0, \val
	mtc1	$t0, \fr
	.endm

	.macro	INIT
	ctc1	$zero, $31
	LDS1	$f0, 0x3f800000		# 1.0f in f0, f1 = 1.0d high
	LDS1	$f1, 0x3ff00000
	mtc1	$zero, $f2		# 0.0 s and d
	mtc1	$zero, $f3
	LDS1	$f4, 0x3f800000		# 1.0f, f5 = 1.0d high
	LDS1	$f5, 0x3ff00000
	LDS1	$f8, 0x3f800000
	LDS1	$f9, 0x3ff00000
	LDS1	$f12, 0x3f800000
	mtc1	$zero, $f14		# 1.0d
	LDS1	$f15, 0x3ff00000
	LDS1	$f10, 1
	mtc1	$zero, $f20
	LDS1	$f21, 0x3ff00000
	mtc1	$zero, $f22
	LDS1	$f23, 0x3ff00000
	mtc1	$zero, $f24
	LDS1	$f25, 0x3ff00000
	mtc1	$zero, $f26
	LDS1	$f27, 0x3ff00000
	mtc1	$zero, $f28
	mtc1	$zero, $f29
	mtc1	$zero, $f0
	.endm

	.macro	Q11
	cvt.d.s	$f6, $f8
	cvt.s.d	$f8, $f6
	.endm
	.macro	Q12
	cvt.s.d	$f8, $f6
	mov.d	$f6, $f8
	.endm
	.macro	Q13
	cvt.w.s	$f10, $f12
	cvt.s.w	$f12, $f10
	.endm
	.macro	Q14
	cvt.s.w	$f12, $f10
	mov.s	$f10, $f12
	.endm
	.macro	Q15
	cvt.w.d	$f10, $f14
	cvt.d.w	$f14, $f10
	.endm
	.macro	Q16
	cvt.d.w	$f14, $f10
	mov.s	$f10, $f14
	.endm
	.macro	Q17
	c.lt.d	$f0, $f2
	bc1t	1f
	nop
1:
	.endm
	.macro	ADDS n
	.rept	\n
	add.d	$f26, $f26, $f28
	.endr
	.endm
	.macro	MULS n
	.rept	\n
	mul.d	$f26, $f26, $f28
	.endr
	.endm
	# OVL: one window, the macro body measured
	.macro	OVL m:vararg
	cfc1	$t0, $31
	sw	$zero, MARK($t7)
	\m
	mfc1	$t0, $f20
	nop
	.endm

	.macro	DV2
	div.d	$f20, $f22, $f24
	ADDS	2
	.endm
	.macro	DV6
	div.d	$f20, $f22, $f24
	ADDS	6
	.endm
	.macro	MA1
	mul.d	$f20, $f22, $f24
	ADDS	1
	.endm
	.macro	DM1
	div.d	$f20, $f22, $f24
	MULS	1
	.endm
	.macro	DM3
	div.d	$f20, $f22, $f24
	MULS	3
	.endm
	.macro	DD
	div.d	$f26, $f22, $f24
	div.d	$f20, $f22, $f24
	.endm
	.macro	MM
	mul.d	$f26, $f22, $f24
	mul.d	$f20, $f22, $f24
	.endm

	.data
windows:
	lui	$t7, %hi(TESTDEV)
	INIT
	# 1-3: moves
	PAIR	$f0, mov.d $f0, $f0
	PAIR	$f0, abs.d $f0, $f0
	PAIR	$f0, neg.d $f0, $f0
	# 4-6: add (f0 = 0.0, f2 = 0.0)
	PAIR	$f0, add.s $f0, $f0, $f2
	PAIR	$f0, add.d $f0, $f0, $f2
	PAIR	$f0, sub.d $f0, $f0, $f2
	# 7-10: multiply, divide by 1.0
	PAIR	$f0, mul.s $f0, $f0, $f4
	PAIR	$f0, mul.d $f0, $f0, $f4
	PAIR	$f0, div.s $f0, $f0, $f4
	PAIR	$f0, div.d $f0, $f0, $f4
	# 11-16: conversions in dependent pairs
	PAIR	$f8, Q11
	PAIR	$f8, Q12
	PAIR	$f12, Q13
	PAIR	$f12, Q14
	PAIR	$f14, Q15
	PAIR	$f14, Q16
	# 17: compare, branch on it
	PAIR	$f0, Q17
	# 18: adds hide under DIV.D (2 or 6 dependent adds)
	OVL	DV2
	OVL	DV6
	# 19: an add hides under MUL.D
	OVL	mul.d $f20, $f22, $f24
	OVL	MA1
	# 20: multiplies hide under DIV.D (1 or 3 dependent)
	OVL	DM1
	OVL	DM3
	# 21: independent divides and multiplies do not overlap each other
	OVL	div.d $f20, $f22, $f24
	OVL	DD
	OVL	MM
	cfc1	$t0, $31
	sw	$zero, MARK($t7)
	# 22: stall mode (Inexact enabled): independent adds, then normal mode
	li	$t0, 0x80
	ctc1	$t0, $31
	PAIR	$f20, add.d $f20, $f22, $f24
	cfc1	$t0, $31
	sw	$zero, MARK($t7)
	ctc1	$zero, $31
	PAIR	$f20, add.d $f20, $f22, $f24
	cfc1	$t0, $31
	sw	$zero, MARK($t7)
	REP	4, nop			# the store drains before the return's fetch
	sw	$zero, MARK($t7)
	jr	$ra
	nop
