# Block refill (REFILL words, read from the test device): a D-miss fills
# the aligned block around it, an I-miss too (seen through SwC); a bus error
# on a later word of the block gives DBE/IBE and keeps the words before it.
#include "../r3k_test.inc"
	.equ	REFILL, 0x20
	.equ	BERR2, 0x9fa00008	# two failing words, cached alias
	.text
	.globl	test_main
test_main:
	lui	$t0, %hi(TESTDEV)
	lw	$s7, REFILL($t0)
	nop

	# D: miss on word 1 of a block, then isolated loads of words 0..3
	li	$s0, 0xa0050000
	li	$s1, 0x80050000
	li	$t0, 0x11110000
	sw	$t0, 0($s0)
	addiu	$t0, 1
	sw	$t0, 4($s0)
	addiu	$t0, 1
	sw	$t0, 8($s0)
	addiu	$t0, 1
	sw	$t0, 12($s0)
	lw	$t1, 4($s1)
	nop
	CHECK	$t1, 0x11110001, 1
	li	$s2, 0			# word index
	li	$s3, 4
1:	jal	iso_hit			# v0 = hit at s1 + 4 * s2
	sll	$a0, $s2, 2
	jal	in_block		# v1 = expected
	li	$a1, 1
	bne	$v0, $v1, f2
	addiu	$s2, 1
	bne	$s2, $s3, 1b
	nop

	# I: run two instructions at the start of a block, then look at the
	# block through the swapped caches
	la	$t0, iblk
	li	$t1, 0x20000000
	subu	$s1, $t0, $t1		# kseg0 alias
	jalr	$s1
	nop
	li	$s2, 0
2:	jal	iso_hit_swc		# both instructions ran: words 0, 1 hit
	sll	$a0, $s2, 2
	jal	in_block
	li	$a1, 0
	sltiu	$t0, $s2, 2
	or	$v1, $v1, $t0
	bne	$v0, $v1, f3
	addiu	$s2, 1
	bne	$s2, $s3, 2b
	nop

	# D refill hitting the failing words: DBE when the block reaches them
	li	$s1, 0x9fa00000
	EXPECT_EXC 3f
	lw	$t1, 0($s1)
	nop
	sltiu	$t0, $s7, 4		# no error: block of 1 or 2
	beqz	$t0, f4
	nop
	CHECK	$t1, 0, 5
	b	4f
	nop
3:	sltiu	$t0, $s7, 4
	bnez	$t0, f4
	nop
	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (7<<2), 6
4:	li	$s2, 0			# words 0, 1 were filled
	li	$s3, 2
5:	jal	iso_hit
	sll	$a0, $s2, 2
	jal	in_block
	li	$a1, 0
	bne	$v0, $v1, f7
	addiu	$s2, 1
	bne	$s2, $s3, 5b
	nop

	# I refill there: nops until the failing word, or IBE at once
	li	$s1, 0x9fa10000		# fresh lines (other tag)
	EXPECT_EXC 6f
	li	$t0, 0x9fa00000
	jr	$t0
	nop
	FAIL	8
6:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (6<<2), 9
	LDS	$t1, S_EPC
	li	$t2, BERR2
	sltiu	$t0, $s7, 4
	bnez	$t0, 7f
	nop
	addiu	$t2, -8			# whole block fails at its first word
7:	bne	$t1, $t2, f10
	nop
	PASS

f2:	FAIL	2
f3:	FAIL	3
f4:	FAIL	4
f7:	FAIL	7
f10:	FAIL	10

# v1 = 1 if word a0/4 is in the block of word a1 (REFILL = s7 words)
in_block:
	srl	$t0, $a0, 2
	xor	$t0, $t0, $a1
	subu	$t1, $zero, $s7
	and	$t0, $t0, $t1
	jr	$ra
	sltiu	$v1, $t0, 1

# v0 = 1 if an isolated load of s1 + a0 hits (SR.CM clear)
iso_hit:
	li	$t0, SR_BEV|SR_IsC
	b	8f
	nop
iso_hit_swc:
	li	$t0, SR_BEV|SR_IsC|SR_SwC
8:	mtc0	$t0, $12
	addu	$t1, $s1, $a0
	nop
	lw	$t2, 0($t1)
	nop
	mfc0	$t3, $12
	li	$t0, SR_BEV
	mtc0	$t0, $12
	nop
	nop
	li	$t0, SR_CM
	and	$t3, $t3, $t0
	jr	$ra
	sltiu	$v0, $t3, 1

	.data
	.align	4
iblk:	jr	$ra
	nop
	.word	0, 0
