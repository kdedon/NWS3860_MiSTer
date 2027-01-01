#include "r3k_test.inc"
	.section .reset, "ax"
	.globl	_start
_start:					# 0xbfc00000
	j	reset
	nop
	.org	0x100			# BEV UTLB refill
	li	$k1, 0x100
	j	exc_common
	nop
	.org	0x180			# BEV general
	li	$k1, 0x180
	j	exc_common
	nop

	.org	0x200
reset:
	li	$t0, SR_BEV		# kernel, interrupts off, caches not isolated
	mtc0	$t0, $12
	mtc0	$zero, $13
	# install RAM vectors (BEV=0) at 0x80000000 / 0x80000080 via kseg1
	la	$t0, ram_vec
	li	$t1, 0xa0000000
	li	$t2, 8
1:	lw	$t3, 0($t0)
	lw	$t4, 32($t0)
	sw	$t3, 0($t1)
	sw	$t4, 0x80($t1)
	addiu	$t0, 4
	addiu	$t2, -1
	bnez	$t2, 1b
	addiu	$t1, 4
	lui	$t9, %hi(EXC_HOOK)
	sw	$zero, %lo(EXC_HOOK)($t9)
	li	$sp, 0xa0100000
	la	$t0, test_main
	jr	$t0
	nop

ram_vec:				# copied to 0x80000000 and 0x80000080 (8 words each)
	li	$k1, 0x000
	lui	$k0, %hi(exc_common)
	addiu	$k0, %lo(exc_common)
	jr	$k0
	nop
	nop
	nop
	nop
	li	$k1, 0x080
	lui	$k0, %hi(exc_common)
	addiu	$k0, %lo(exc_common)
	jr	$k0
	nop
	nop
	nop
	nop

exc_common:
	lui	$k0, %hi(EXC_HOOK)
	lw	$k0, %lo(EXC_HOOK)($k0)
	nop
	beqz	$k0, 1f
	nop
	jr	$k0
	nop
1:	li	$a0, 0xeee
	mfc0	$a1, $13
	mfc0	$a2, $14
test_fail:				# a0 = code
	lui	$t9, %hi(TESTDEV)
	sll	$a0, $a0, 1
	ori	$a0, $a0, 1
	sw	$a0, TOHOST($t9)
2:	b	2b
	nop
	.globl	test_fail

	# one-shot recording handler; see EXPECT_EXC
	.globl	exc_record
	.globl	exc_record_k
exc_record:
	lui	$k0, %hi(SCRATCH)
	sw	$k1, %lo(SCRATCH+20)($k0)
	sw	$zero, %lo(EXC_HOOK)($k0)
	mfc0	$k1, $13
	nop
	sw	$k1, %lo(SCRATCH+0)($k0)
	mfc0	$k1, $14
	nop
	sw	$k1, %lo(SCRATCH+4)($k0)
	mfc0	$k1, $8
	nop
	sw	$k1, %lo(SCRATCH+8)($k0)
	mfc0	$k1, $12
	nop
	sw	$k1, %lo(SCRATCH+12)($k0)
	lw	$k0, %lo(SCRATCH+16)($k0)
	nop
	jr	$k0
	rfe

exc_record_k:
	lui	$k0, %hi(SCRATCH)
	sw	$k1, %lo(SCRATCH+20)($k0)
	sw	$zero, %lo(EXC_HOOK)($k0)
	mfc0	$k1, $13
	nop
	sw	$k1, %lo(SCRATCH+0)($k0)
	mfc0	$k1, $14
	nop
	sw	$k1, %lo(SCRATCH+4)($k0)
	mfc0	$k1, $8
	nop
	sw	$k1, %lo(SCRATCH+8)($k0)
	mfc0	$k1, $12
	nop
	sw	$k1, %lo(SCRATCH+12)($k0)
	lw	$k0, %lo(SCRATCH+16)($k0)
	nop
	jr	$k0
	nop
