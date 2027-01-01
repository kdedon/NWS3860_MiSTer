# Cached partial-word stores (CPUCFG bit 0 from the test device): merged
# into a hit (R3000), or the line they index written invalid, hit or miss
# (R2000). Memory gets every store (write-through). Lines are looked at
# with isolated loads.
#include "../r3k_test.inc"
	.equ	CACHES, 0x14
	.equ	CPUCFG, 0x24
	.text
	.globl	test_main
test_main:
	lui	$t9, %hi(TESTDEV)
	lw	$s7, CPUCFG($t9)
	lw	$s6, CACHES($t9)
	andi	$s7, 1			# 1: invalidate
	andi	$s6, 0xffff
	sll	$s6, 10			# D-cache bytes
	li	$s0, 0xa0060000		# uncached
	li	$s1, 0x80060000		# cached, same word
	addu	$s2, $s1, $s6		# cached, same index, other tag
	addu	$s3, $s0, $s6

	# hit: memory merges; the line merges or goes invalid
	li	$t0, 0x11223344
	sw	$t0, 0($s0)
	lw	$t1, 0($s1)		# fill
	nop
	CHECK	$t1, 0x11223344, 1
	li	$t0, 0xaa
	sb	$t0, 1^BX($s1)
	lw	$t1, 0($s0)
	nop
	CHECK	$t1, 0x1122aa44, 2
	jal	iso_load
	move	$a0, $s1
	bnez	$s7, 1f
	nop
	CHECK	$v1, 0, 3		# merge: hit, merged data
	CHECK	$v0, 0x1122aa44, 4
	b	2f
	nop
1:	CHECK	$v1, SR_CM, 5		# invalidate: miss
2:	lw	$t1, 0($s1)		# merged word either way (refilled when invalid)
	nop
	CHECK	$t1, 0x1122aa44, 6
	jal	iso_load
	move	$a0, $s1
	CHECK	$v1, 0, 7

	# halfword on a hit
	sh	$zero, 2^HX($s1)
	lw	$t1, 0($s1)
	nop
	CHECK	$t1, 0x0000aa44, 8
	lw	$t1, 0($s0)
	nop
	CHECK	$t1, 0x0000aa44, 9

	# miss: the line holds s1's word; a partial store to s2 leaves it
	# (merge) or invalidates it (invalidate); memory at s2 merges
	li	$t0, 0x55667788
	sw	$t0, 0($s3)
	lw	$t1, 0($s1)		# line = s1
	nop
	CHECK	$t1, 0x0000aa44, 10
	sh	$zero, 0^HX($s2)
	lw	$t1, 0($s3)
	nop
	CHECK	$t1, 0x55660000, 11
	jal	iso_load
	move	$a0, $s1
	bnez	$s7, 3f
	nop
	CHECK	$v1, 0, 12		# merge: s1's line untouched
	CHECK	$v0, 0x0000aa44, 13
	b	4f
	nop
3:	CHECK	$v1, SR_CM, 14		# invalidate: gone
4:	jal	iso_load
	move	$a0, $s2
	CHECK	$v1, SR_CM, 15		# s2 is never in the cache
	lw	$t1, 0($s2)		# fill s2
	nop
	CHECK	$t1, 0x55660000, 16
	jal	iso_load
	move	$a0, $s1
	CHECK	$v1, SR_CM, 17		# s2 replaced s1
	PASS

# v0 = isolated load of a0, v1 = SR.CM after it
iso_load:
	li	$t0, SR_BEV|SR_IsC
	mtc0	$t0, $12
	nop
	nop
	lw	$v0, 0($a0)
	nop
	mfc0	$v1, $12
	li	$t0, SR_BEV
	mtc0	$t0, $12
	li	$t0, SR_CM
	and	$v1, $v1, $t0
	jr	$ra
	nop
