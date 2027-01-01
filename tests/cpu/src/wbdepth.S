# Eight stores in a row from cached code, twice (the first pass fills the
# I-cache): the write buffer fills to its depth (the bench checks the
# depth with --wb-fill), then drains in order.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$s0, 0xa0070000
	li	$s1, 2
	la	$t0, burst
	li	$t1, 0x20000000
	subu	$t0, $t0, $t1		# kseg0 alias: cached
	jalr	$t0
	nop
	lw	$t1, 28($s0)
	nop
	CHECK	$t1, 8, 1
	lw	$t1, 0($s0)
	nop
	CHECK	$t1, 1, 2
	PASS

burst:
	li	$t1, 1
	li	$t2, 2
	li	$t3, 3
	li	$t4, 4
	li	$t5, 5
	li	$t6, 6
	li	$t7, 7
	li	$t8, 8
1:	sw	$zero, 0($s0)
	sw	$zero, 28($s0)
	sw	$t1, 0($s0)
	sw	$t2, 4($s0)
	sw	$t3, 8($s0)
	sw	$t4, 12($s0)
	sw	$t5, 16($s0)
	sw	$t6, 20($s0)
	sw	$t7, 24($s0)
	sw	$t8, 28($s0)
	addiu	$s1, -1
	bnez	$s1, 1b
	nop
	jr	$ra
	nop
