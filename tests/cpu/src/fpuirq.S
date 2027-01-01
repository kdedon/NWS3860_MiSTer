# Workload for random interrupt injection with the FPU: V, Z and O traps
# enabled, so FP operations trap precisely (some in delay slots) while
# external interrupts arrive. The handler skips a trapping FP operation
# (and its branch, in a delay slot) and returns from the others.
#include "../r3k_test.inc"
	.equ	FPEN, 0xe00			# EV, EZ, EO
	.data
buf:	.space	64
	.text
	.globl	test_main
test_main:
	SET_HOOK handler
	lui	$t9, %hi(SCRATCH)
	sw	$zero, %lo(SCRATCH+24)($t9)
	sw	$zero, %lo(SCRATCH+28)($t9)
	li	$s7, SR_BEV | SR_CU1 | 0xfc00 | SR_IEc
	mtc0	$s7, $12
	li	$t0, FPEN
	ctc1	$t0, $31
	la	$s0, buf
	li	$s1, 400			# iterations
	li	$s2, 0x2468ace1
	li	$s3, 0
loop:
	sll	$t0, $s2, 3
	xor	$s2, $s2, $t0
	srl	$t0, $s2, 5
	xor	$s2, $s2, $t0
	# operands: normal (exponent 100..163), huge, zero or infinity
	jal	mkfp
	move	$a0, $s2
	mtc1	$v0, $f0
	jal	mkfp
	srl	$a0, $s2, 7
	mtc1	$v0, $f2
	jal	mkfp
	srl	$a0, $s2, 14
	srl	$t1, $v0, 23
	andi	$t1, $t1, 0xff
	li	$t2, 0xfe
	bne	$t1, $t2, 1f
	nop
	lui	$v0, 0x3f80			# no huge divisor: a tiny quotient traps E
1:	mtc1	$v0, $f4
	sw	$v0, 0($s0)
	mul.s	$f6, $f0, $f2
	div.s	$f8, $f0, $f4
	lwc1	$f10, 0($s0)
	sub.s	$f12, $f2, $f10
	mfc1	$t2, $f6
	mfc1	$t3, $f8
	addu	$s3, $s3, $t2
	addu	$s3, $s3, $t3
	cvt.d.s	$f14, $f0
	cvt.d.s	$f16, $f2
	add.d	$f18, $f14, $f16
	swc1	$f18, 4($s0)
	swc1	$f19, 8($s0)
	c.lt.s	$f0, $f2
	bc1t	2f
	mul.s	$f20, $f2, $f4			# delay slot
2:	andi	$t1, $s2, 1
	beqz	$t1, 3f
	cvt.w.s	$f22, $f2			# delay slot
3:	mfc1	$t4, $f22
	lw	$t5, 4($s0)
	addu	$s3, $s3, $t4
	addu	$s3, $s3, $t5
	addiu	$s1, -1
	bnez	$s1, loop
	nop
	PASS

# v0 = FP single from a0: sign a0[0], exponent from a0[3:1], mantissa a0
mkfp:
	andi	$t0, $a0, 0xe
	sll	$t1, $a0, 31
	li	$t2, 0x7fffff
	and	$v0, $a0, $t2
	or	$v0, $v0, $t1
	li	$t2, 2
	beq	$t0, $t2, 9f			# zero
	li	$t2, 4
	beq	$t0, $t2, 8f			# infinity
	li	$t2, 6
	beq	$t0, $t2, 7f			# huge
	sll	$t0, $t0, 2			# exponent 100, 132, 140, 148 or 156
	addiu	$t0, $t0, 100
	sll	$t0, $t0, 23
	jr	$ra
	or	$v0, $v0, $t0
7:	lui	$t0, 0x7f00
	jr	$ra
	or	$v0, $v0, $t0
8:	lui	$t0, 0x7f80
	jr	$ra
	or	$v0, $t1, $t0
9:	jr	$ra
	move	$v0, $t1

handler:				# k0, k1 only
	mfc0	$k0, $13
	nop
	andi	$k1, $k0, 0x7c
	bnez	$k1, bad
	andi	$k1, $k0, 0x8000
	beqz	$k1, 1f
	nop
	cfc1	$k1, $31
	nop
	srl	$k1, $k1, 12
	andi	$k1, $k1, 0x1c			# cause V Z O
	beqz	$k1, 1f
	li	$k1, FPEN
	ctc1	$k1, $31			# FP trap: clear the cause, skip
	lui	$k1, %hi(SCRATCH)
	lw	$k0, %lo(SCRATCH+28)($k1)
	nop
	addiu	$k0, 1
	sw	$k0, %lo(SCRATCH+28)($k1)
	mfc0	$k1, $13
	mfc0	$k0, $14
	bltz	$k1, 2f				# BD: the branch target is after the slot
	addiu	$k0, 4
	jr	$k0
	rfe
2:	addiu	$k0, 4
	jr	$k0
	rfe
1:	lui	$k1, %hi(SCRATCH)
	lw	$k0, %lo(SCRATCH+24)($k1)
	nop
	addiu	$k0, 1
	sw	$k0, %lo(SCRATCH+24)($k1)
	mfc0	$k0, $14
	nop
	jr	$k0
	rfe
bad:	FAIL	1
