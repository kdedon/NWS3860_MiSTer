# Cache sizing and flushing as NetBSD's mips1 locore does it: sizes found by
# isolated stores at power-of-two offsets (MIN 4 KiB, MAX 256 KiB) must be
# the configured sizes (test device CACHES); after the flush (isolated SB
# to every line, the I-cache swapped in) every line of both caches misses.
#include "../r3k_test.inc"

	.equ	CACHES, 0x14
	.equ	MIN_CACHE, 4096
	.equ	MAX_CACHE, 262144

	.text
	.globl	test_main
test_main:
	lui	$t9, %hi(TESTDEV)
	lw	$s6, CACHES($t9)
	nop
	srl	$s4, $s6, 16
	sll	$s4, 10			# I-cache bytes
	andi	$s5, $s6, 0xffff
	sll	$s5, 10			# D-cache bytes

	# fill some lines: D by cached loads, I by swapped isolated word stores
	li	$t0, 0x80000000
	li	$t1, 0x80000000 + 0x8000
1:	lw	$t2, 0($t0)
	addiu	$t0, 64
	bne	$t0, $t1, 1b
	nop
	li	$t0, SR_BEV|SR_IsC|SR_SwC
	mtc0	$t0, $12
	nop
	nop
	li	$t0, 0x80000000
2:	sw	$t0, 0($t0)
	addiu	$t0, 64
	bne	$t0, $t1, 2b
	nop
	li	$t0, SR_BEV
	mtc0	$t0, $12
	nop
	nop

	li	$a0, SR_BEV
	jal	size_cache		# D-cache
	nop
	bne	$v0, $s5, f1
	li	$a0, SR_BEV|SR_SwC
	jal	size_cache		# I-cache
	nop
	bne	$v0, $s4, f2
	nop

	jal	flush_cache
	nop

	li	$a0, SR_BEV|SR_IsC
	jal	all_miss
	move	$a1, $s5
	bnez	$v0, f3
	li	$a0, SR_BEV|SR_IsC|SR_SwC
	jal	all_miss
	move	$a1, $s4
	bnez	$v0, f4
	nop
	PASS
f1:	FAIL	1
f2:	FAIL	2
f3:	FAIL	3
f4:	FAIL	4

	# a0 = SR to size under (SwC picks the cache); returns v0 = size or 0
size_cache:
	mfc0	$t0, $12
	nop
	li	$v0, SR_IsC
	or	$v0, $a0
	mtc0	$v0, $12
	nop
	nop
	nop
	li	$v0, MIN_CACHE
	li	$v1, 0x80000000
	li	$t2, MAX_CACHE
1:	addu	$t1, $v0, $v1
	sw	$zero, 0($t1)
	bne	$v0, $t2, 1b
	sll	$v0, $v0, 1
	li	$v0, -1
	sw	$v0, 0($v1)
	li	$v0, MIN_CACHE
2:	addu	$t1, $v0, $v1
	lw	$t3, 0($t1)
	nop
	bne	$t3, $zero, 3f
	nop
	bne	$v0, $t2, 2b
	sll	$v0, $v0, 1
	move	$v0, $zero
3:	mtc0	$t0, $12
	nop
	nop
	nop
	nop
	jr	$ra
	nop

	# isolated SB to every word: I-cache (s4 bytes, swapped), D-cache (s5)
flush_cache:
	mfc0	$t3, $12
	nop
	li	$v0, SR_BEV|SR_IsC|SR_SwC
	mtc0	$v0, $12
	nop
	nop
	li	$t0, 0x80000000
	addu	$t1, $t0, $s4
1:	sb	$zero, 0($t0)
	sb	$zero, 4($t0)
	sb	$zero, 8($t0)
	sb	$zero, 12($t0)
	addiu	$t0, 16
	bne	$t0, $t1, 1b
	nop
	li	$v0, SR_BEV|SR_IsC
	mtc0	$v0, $12
	nop
	nop
	li	$t0, 0x80000000
	addu	$t1, $t0, $s5
2:	sb	$zero, 0($t0)
	sb	$zero, 4($t0)
	sb	$zero, 8($t0)
	sb	$zero, 12($t0)
	addiu	$t0, 16
	bne	$t0, $t1, 2b
	nop
	mtc0	$t3, $12
	nop
	nop
	jr	$ra
	nop

	# a0 = isolating SR, a1 = bytes: v0 = number of lines that hit
all_miss:
	mfc0	$t3, $12
	nop
	mtc0	$a0, $12
	nop
	nop
	li	$v0, 0
	li	$t0, 0x80000000
	addu	$t1, $t0, $a1
	li	$t4, SR_CM
1:	lw	$t2, 0($t0)
	addiu	$t0, 4
	mfc0	$t2, $12
	nop
	and	$t2, $t4
	bnez	$t2, 2f
	nop
	addiu	$v0, 1
2:	bne	$t0, $t1, 1b
	nop
	mtc0	$t3, $12
	nop
	nop
	jr	$ra
	nop
