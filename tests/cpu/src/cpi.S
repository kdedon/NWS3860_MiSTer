# Throughput windows for the bench (MARK writes between them): a cached ALU
# loop, a cold sweep of loads with write-through stores, and a cold
# load-only sweep, all running from kseg0. Results are checked by lockstep.
#include "../r3k_test.inc"
	.equ	MARK, 0x1c
	.text
	.globl	test_main
test_main:
	la	$t0, windows
	li	$t1, 0x20000000
	subu	$t0, $t0, $t1		# kseg0 alias of the RAM copy
	jalr	$t0
	nop
	PASS

	.data
windows:
	lui	$t7, %hi(TESTDEV)
	li	$a0, 2000
	move	$v0, $zero
	sw	$zero, MARK($t7)
1:	addu	$v0, $v0, $a0		# 1: cached loop
	xor	$v1, $v0, $a0
	sll	$v1, $v1, 3
	subu	$v0, $v0, $v1
	or	$v1, $v1, $a0
	addiu	$a0, $a0, -1
	bnez	$a0, 1b
	nop
	sw	$zero, MARK($t7)
	li	$a0, 0x80200000		# 2: load, add, store back, 64 KiB cold
	li	$a1, 0x80210000
2:	lw	$t0, 0($a0)
	nop
	addu	$v0, $v0, $t0
	sw	$a0, 0($a0)
	addiu	$a0, $a0, 4
	bne	$a0, $a1, 2b
	nop
	sw	$zero, MARK($t7)
	li	$a0, 0x80300000		# 3: load-only, 64 KiB cold
	li	$a1, 0x80310000
3:	lw	$t0, 0($a0)
	addiu	$a0, $a0, 4
	bne	$a0, $a1, 3b
	addu	$v0, $v0, $t0
	sw	$zero, MARK($t7)
	jr	$ra
	nop
