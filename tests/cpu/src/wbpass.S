# Reads and the write buffer. A cached read (D or I refill) goes ahead of
# queued writes unless one of them lies in its refill block; it then waits
# for the buffer to drain. Uncached reads (memory and I/O) wait for every
# queued write. With CPUCFG bit 2 every read waits. The bench counts reads
# that went ahead (RDPASS) and fails any that should not have.
#
# The sequence runs cached from kseg0, twice: the first pass warms the
# I-cache; the second, on fresh data, is checked. Results:
#   s0 A  uncached store, cached load elsewhere: passes
#   s1 B  uncached store, cached load of the same word: waits, sees it
#   s2 C  store to another word of the load's block: passes only with
#         one-word refills; both words read back new
#   s3 D  byte store into the loaded word: waits, merged
#   s4 E  I/O store, cached load: passes
#   a3 F  I/O store, uncached memory load: waits
#   v1 H  store, I-cache miss elsewhere: passes
#   fp I  code stored through kseg1, run through kseg0: the refill waits
#   gp J  store, passing load, BC0F loop: spins while the store is queued
#   s5    data mismatches, a bit per check
#include "../r3k_test.inc"
	.equ	REFILL, 0x20
	.equ	CPUCFG, 0x24
	.equ	RDPASS, 0x30

	.text
	.globl	test_main
test_main:
	lui	$s7, %hi(TESTDEV)
	li	$s6, 0x20000000

	# H: the I-side block of ifn must miss in pass 2: invalidate it
	# through the swapped, isolated caches (uncached code)
	la	$t0, seq
	subu	$s0, $t0, $s6		# kseg0 alias
	li	$a0, 0xa0060000
	jalr	$s0
	li	$a2, 0
	jal	inval_ifn
	nop
	la	$t0, seq
	subu	$s0, $t0, $s6
	li	$a0, 0xa0061000
	jalr	$s0
	li	$a2, 1

	lw	$t0, CPUCFG($s7)
	lw	$t1, REFILL($s7)
	andi	$t0, 4
	sltiu	$t2, $t0, 1		# t2 = 1: reads pass
	sltiu	$t1, $t1, 2		# t1 = 1: one-word refill
	and	$t1, $t1, $t2
	bne	$s0, $t2, f1
	nop
	bnez	$s1, f2
	nop
	bne	$s2, $t1, f3
	nop
	bnez	$s3, f4
	nop
	bne	$s4, $t2, f5
	nop
	bnez	$a3, f6
	nop
	bne	$v1, $t2, f7
	nop
	bnez	$fp, f8
	nop
	bnez	$s5, f9
	nop
	beqz	$t2, 1f
	nop
	beqz	$gp, f10
	nop
	PASS
1:	bnez	$gp, f10
	nop
	PASS
f1:	FAIL	1
f2:	FAIL	2
f3:	FAIL	3
f4:	FAIL	4
f5:	FAIL	5
f6:	FAIL	6
f7:	FAIL	7
f8:	FAIL	8
f9:	move	$a1, $s5
	FAIL	9
f10:	FAIL	10

# invalidate ifn's 8 words in the I-cache (SwC|IsC, partial stores)
inval_ifn:
	la	$t0, ifn
	subu	$t0, $t0, $s6
	li	$t1, SR_BEV|SR_IsC|SR_SwC
	li	$t2, SR_BEV
	mtc0	$t1, $12
	nop
	nop
	sb	$zero, 0($t0)
	sb	$zero, 4($t0)
	sb	$zero, 8($t0)
	sb	$zero, 12($t0)
	sb	$zero, 16($t0)
	sb	$zero, 20($t0)
	sb	$zero, 24($t0)
	sb	$zero, 28($t0)
	mtc0	$t2, $12
	nop
	jr	$ra
	nop

	# RD reg: reg = RDPASS (an uncached read: the buffer is empty after)
	.macro	RD reg
	lw	\reg, RDPASS($s7)
	nop
	.endm

	# ERR a, b, bit: s5 |= bit unless a == b
	.macro	ERR a, b, bit
	xor	$t8, \a, \b
	beqz	$t8, 97f
	nop
	ori	$s5, \bit
97:
	.endm

# a0: uncached base of fresh data (4 KB), a1: its kseg0 view
	.balign	32
seq:
	move	$t7, $ra
	li	$t0, 0x20000000
	subu	$a1, $a0, $t0
	li	$s5, 0
	li	$t1, 0x5a5a1234

	# A
	RD	$t5
	sw	$t1, 0($a0)
	lw	$t2, 0x100($a1)
	nop
	RD	$t6
	subu	$s0, $t6, $t5

	# B
	RD	$t5
	sw	$t1, 0x200($a0)
	lw	$t2, 0x200($a1)
	nop
	RD	$t6
	subu	$s1, $t6, $t5
	ERR	$t2, $t1, 1

	# C
	RD	$t5
	sw	$t1, 0x304($a0)
	lw	$t2, 0x300($a1)
	nop
	lw	$t3, 0x304($a1)
	nop
	RD	$t6
	subu	$s2, $t6, $t5
	ERR	$t2, $zero, 2
	ERR	$t3, $t1, 4

	# D
	RD	$t5
	li	$t3, 0xa5
	sb	$t3, 0x401^BX($a0)
	lw	$t2, 0x400($a1)
	nop
	RD	$t6
	subu	$s3, $t6, $t5
	li	$t3, 0xa500
	ERR	$t2, $t3, 8

	# E
	RD	$t5
	sw	$zero, IRQCLR($s7)
	lw	$t2, 0x500($a1)
	nop
	RD	$t6
	subu	$s4, $t6, $t5

	# F
	RD	$t5
	sw	$zero, IRQCLR($s7)
	lw	$t2, 0x600($a0)
	nop
	RD	$t6
	subu	$a3, $t6, $t5

	# G: an I/O read sees the I/O write before it
	li	$t3, 0x20
	sw	$t3, IRQSET($s7)
	lw	$t2, IRQSET($s7)
	nop
	andi	$t2, 0x3f
	ERR	$t2, $t3, 16
	sw	$t3, IRQCLR($s7)
	lw	$t2, IRQSET($s7)
	nop
	andi	$t2, 0x3f
	ERR	$t2, $zero, 32

	# H
	RD	$t5
	sw	$t1, 0x700($a0)
	jal	ifn
	nop
	RD	$t6
	subu	$v1, $t6, $t5

	# I: two instructions at a0 + ((seq + 2 KB) & 0xfe0), 2 KB from seq in
	# the index of any I-cache size (a0 is 4 KB aligned)
	la	$t3, seq
	addiu	$t3, 0x800
	andi	$t3, 0xfe0
	addu	$t3, $t3, $a0
	RD	$t5
	li	$t2, 0x34021234		# ori v0, zero, 0x1234
	sw	$t2, 4($t3)
	li	$t2, 0x03e00008		# jr ra; stored last, so its refill waits
	sw	$t2, 0($t3)		# and the second word's finds the buffer empty
	li	$t0, 0x20000000
	subu	$t3, $t3, $t0
	jalr	$t3
	li	$v0, 0
	RD	$t6
	subu	$fp, $t6, $t5
	li	$t3, 0x1234
	ERR	$v0, $t3, 64

	# J
	RD	$t5
	li	$gp, 0
	sw	$t1, 0x900($a0)
	lw	$t2, 0xa00($a1)
1:	bc0f	1b
	addiu	$gp, 1
	addiu	$gp, -1

	jr	$t7
	nop

	.balign	32
ifn:
	jr	$ra
	nop
	.rept	6
	nop
	.endr
