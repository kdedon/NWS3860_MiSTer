# Workload for random interrupt injection: interrupts stay enabled over
# loads, stores, MULT/DIV, branches and their delay slots, SYSCALL, MTC0 SR
# and JR/RFE. The handler counts interrupts and returns.
#include "../r3k_test.inc"
	.data
buf:	.space	64
	.text
	.globl	test_main
test_main:
	SET_HOOK handler
	lui	$t9, %hi(SCRATCH)
	sw	$zero, %lo(SCRATCH+24)($t9)
	li	$s7, SR_BEV | 0xfc00 | SR_IEc
	li	$s6, SR_BEV | 0xfc00 | SR_IEp
	mtc0	$s7, $12
	la	$s0, buf
	li	$s1, 600			# iterations
	li	$s2, 0x12345678
	li	$s3, 0
loop:
	addu	$s3, $s3, $s2
	sll	$t0, $s2, 3
	xor	$s2, $s2, $t0
	srl	$t0, $s2, 5
	xor	$s2, $s2, $t0
	andi	$t1, $s2, 0x3c
	addu	$t1, $t1, $s0
	sw	$s2, 0($t1)
	lw	$t2, 0($t1)
	lb	$t3, 1^BX($t1)
	addu	$s3, $s3, $t2
	multu	$s2, $s3
	lwl	$t4, 7^BX($t1)
	lwr	$t4, 4^BX($t1)
	mflo	$t5
	addu	$s3, $s3, $t5
	andi	$t0, $s2, 1
	beqz	$t0, 1f
	lw	$t6, 0($t1)			# load in a delay slot
	divu	$s3, $s2
	addu	$s3, $s3, $t6
	mfhi	$t5
	addu	$s3, $s3, $t5
1:	andi	$t0, $s2, 2
	bnez	$t0, 2f
	addu	$s3, $s3, $t3
	syscall
2:	mtc0	$s6, $12			# IEc = 0, IEp = 1
	la	$t0, 3f
	jr	$t0
	rfe
3:	jal	4f
	sw	$s3, 4($s0)
	b	5f
	nop
4:	jr	$ra
	addiu	$s3, 1
5:	addiu	$s1, -1
	bnez	$s1, loop
	nop
	PASS

handler:				# k0, k1 only
	mfc0	$k0, $13
	nop
	andi	$k0, 0x7c
	beqz	$k0, 1f
	li	$k1, 8<<2
	bne	$k0, $k1, bad
	nop
	mfc0	$k0, $14			# SYSCALL (never in a delay slot here)
	nop
	addiu	$k0, 4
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
