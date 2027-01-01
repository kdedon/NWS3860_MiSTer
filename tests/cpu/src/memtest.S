# Memory test through every path: uncached word, halfword and byte stores
# and loads over a 16 KiB block (address-in-address, then inverted, then
# byte patterns), then cached: loads fill the D-cache, stores write
# through (checked uncached), a second pass hits.
#include "../r3k_test.inc"
	.equ	BASE, 0x00080000
	.equ	SIZE, 0x4000

	.text
	.globl	test_main
test_main:
	li	$s0, 0xa0000000 + BASE
	li	$s1, 0x80000000 + BASE
	li	$s2, SIZE

	# 1: word = its address, up then down
	move	$t0, $s0
	addu	$t1, $s0, $s2
1:	sw	$t0, 0($t0)
	addiu	$t0, 4
	bne	$t0, $t1, 1b
	nop
2:	addiu	$t0, -4
	lw	$t2, 0($t0)
	nop
	bne	$t2, $t0, f1
	nop
	bne	$t0, $s0, 2b
	nop

	# 2: complement, written by halfwords
	move	$t0, $s0
3:	nor	$t2, $t0, $zero
	sh	$t2, 0^HX($t0)
	srl	$t2, 16
	sh	$t2, 2^HX($t0)
	addiu	$t0, 4
	bne	$t0, $t1, 3b
	nop
	move	$t0, $s0
4:	lw	$t2, 0($t0)
	nor	$t3, $t0, $zero
	bne	$t2, $t3, f2
	lhu	$t2, 2^HX($t0)
	srl	$t3, 16
	bne	$t2, $t3, f2
	addiu	$t0, 4
	bne	$t0, $t1, 4b
	nop

	# 3: bytes = low address byte + 0x5a, read back as bytes and words
	move	$t0, $s0
5:	addiu	$t2, $t0, 0x5a
	sb	$t2, 0($t0)
	addiu	$t0, 1
	bne	$t0, $t1, 5b
	nop
	move	$t0, $s0
6:	lbu	$t2, 0($t0)
	addiu	$t3, $t0, 0x5a
	andi	$t3, 0xff
	bne	$t2, $t3, f3
	addiu	$t0, 1
	bne	$t0, $t1, 6b
	nop
	lw	$t2, 0x100($s0)		# bytes 5a 5b 5c 5d
	nop
	CHECK	$t2, LEBE(0x5d5c5b5a, 0x5a5b5c5d), 4

	# 4: cached: fill, write through, hit
	move	$t0, $s1
	addu	$t1, $s1, $s2
7:	lw	$t2, 0($t0)		# fill
	xor	$t3, $t0, $s2
	sw	$t3, 0($t0)		# write-through hit
	addiu	$t0, 4
	bne	$t0, $t1, 7b
	nop
	move	$t0, $s0
	addu	$t1, $s0, $s2
8:	lw	$t2, 0($t0)		# memory has it
	lui	$t3, 0x2000
	subu	$t3, $t0, $t3		# kseg0 address
	xor	$t3, $s2
	bne	$t2, $t3, f5
	addiu	$t0, 4
	bne	$t0, $t1, 8b
	nop
	move	$t0, $s1
	addu	$t1, $s1, $s2
9:	lw	$t2, 0($t0)		# cache has it
	xor	$t3, $t0, $s2
	bne	$t2, $t3, f6
	addiu	$t0, 4
	bne	$t0, $t1, 9b
	nop
	PASS
f1:	FAIL	1
f2:	FAIL	2
f3:	FAIL	3
f5:	FAIL	5
f6:	FAIL	6
