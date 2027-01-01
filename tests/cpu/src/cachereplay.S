# Physically indexed caches: a mapped page whose index bits above the page
# (color) differ from its frame's reads the physical line. 0x00041000 maps
# frame 0x52000. The I- and D-cache lines are filled through kseg0, memory
# is then changed through kseg1, and the mapped access must hit the stale
# lines. A mapped store must update the kseg0 view's line.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$t0, 0
	li	$t1, 0x80000000		# unique kseg0 VPNs never match
1:	mtc0	$t1, $10
	mtc0	$zero, $2
	sll	$t2, $t0, 8
	mtc0	$t2, $0
	nop
	tlbwi
	addiu	$t0, 1
	addiu	$t1, 0x1000
	sltiu	$t2, $t0, 64
	bnez	$t2, 1b
	nop
	li	$t0, 0x00041000
	mtc0	$t0, $10
	li	$t0, 0x00052700		# D V G
	mtc0	$t0, $2
	li	$t0, 8 << 8
	mtc0	$t0, $0
	nop
	tlbwi

	# data: fill through kseg0, change memory, load mapped
	li	$s0, 0x80052010
	li	$s1, 0xa0052010
	li	$s2, 0x00041010
	li	$t0, 0x11112222
	sw	$t0, 0($s1)
	lw	$t1, 0($s0)		# fill
	li	$t0, 0x33334444
	sw	$t0, 0($s1)		# memory only
	lw	$t1, 0($s2)		# mapped: hits the stale line
	nop
	CHECK	$t1, 0x11112222, 1

	# a mapped store writes through and updates the line
	li	$t0, 0x55556666
	sw	$t0, 0($s2)
	lw	$t1, 0($s0)
	nop
	CHECK	$t1, 0x55556666, 2
	lw	$t1, 0($s1)
	nop
	CHECK	$t1, 0x55556666, 3
	sb	$zero, 1^BX($s2)		# partial store hit merges
	lw	$t1, 0($s0)
	nop
	CHECK	$t1, 0x55550066, 4

	# fetch: run "li v0,1; jr ra; nop" through kseg0, then patch memory
	# to "li v0,2" and run through the mapped page: the stale line runs
	la	$t0, fn
	lw	$t1, 0($t0)
	lw	$t2, 4($t0)
	lw	$t3, 8($t0)
	li	$s3, 0xa0052100
	sw	$t1, 0($s3)
	sw	$t2, 4($s3)
	sw	$t3, 8($s3)
	li	$t4, 0x80052100
	jalr	$t4
	li	$v0, 0
	CHECK	$v0, 1, 5
	li	$t0, 0x24020002		# li v0,2
	sw	$t0, 0($s3)
	li	$t4, 0x00041100
	jalr	$t4
	li	$v0, 0
	CHECK	$v0, 1, 6
	PASS

fn:	li	$v0, 1
	jr	$ra
	nop
