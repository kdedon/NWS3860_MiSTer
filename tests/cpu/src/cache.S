# Cache isolation (SR.IsC), SR.CM on isolated loads, partial-store
# invalidation, swap (SR.SwC) to write the I-cache. Runs uncached from kseg1.
# Direct-mapped caches, 1-word lines, sizes from the test device.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	lui	$t4, %hi(TESTDEV)
	lw	$s7, 0x14($t4)		# CACHES: D-cache KiB in [15:0]
	nop
	andi	$s7, 0xffff
	sll	$s7, 10
	li	$s0, 0x80030000		# kseg0 view
	li	$s1, 0xa0030000		# kseg1 view (same phys)
	li	$t0, 0x11111111
	sw	$t0, 0($s1)
	lw	$t1, 0($s0)		# fill D-cache line
	nop
	CHECK	$t1, 0x11111111, 1

	li	$t0, SR_BEV|SR_IsC
	mtc0	$t0, $12
	nop
	nop
	li	$t0, 0x22222222
	sw	$t0, 0($s0)		# isolated word store: cache only
	lw	$t1, 0($s0)
	nop
	mfc0	$t2, $12
	nop
	CHECK	$t1, 0x22222222, 2
	li	$t3, SR_CM
	and	$t2, $t2, $t3
	CHECK	$t2, 0, 3		# hit -> CM clear
	lw	$t1, 0x4000($s0)	# 64 KiB caches: different tag, same index only if size <= 16 KiB
	addu	$t4, $s0, $s7		# s0 + D-cache size: same index, other tag
	lw	$t1, 0($t4)
	nop
	mfc0	$t2, $12
	nop
	and	$t2, $t2, $t3
	CHECK	$t2, SR_CM, 4		# miss -> CM set, data still the line
	CHECK	$t1, 0x22222222, 5
	sb	$zero, 0($s0)		# isolated partial store: invalidates
	lw	$t1, 0($s0)
	nop
	mfc0	$t2, $12
	nop
	and	$t2, $t2, $t3
	CHECK	$t2, SR_CM, 6

	li	$t0, SR_BEV
	mtc0	$t0, $12
	nop
	nop
	lw	$t1, 0($s1)		# memory never saw the isolated stores
	nop
	CHECK	$t1, 0x11111111, 7
	lw	$t1, 0($s0)		# line invalid -> refetch from memory
	nop
	CHECK	$t1, 0x11111111, 8

	# swap: isolated store while swapped writes the I-cache
	la	$t0, func_li1
	li	$s2, 0xa0060000
	lw	$t1, 0($t0)
	lw	$t2, 4($t0)
	lw	$t3, 8($t0)
	sw	$t1, 0($s2)		# RAM: li v0,1 ; jr ra ; nop
	sw	$t2, 4($s2)
	sw	$t3, 8($s2)
	la	$t0, func_li2
	lw	$t5, 0($t0)		# li v0,2
	li	$s3, 0x80060000
	li	$t0, SR_BEV|SR_IsC|SR_SwC
	mtc0	$t0, $12
	nop
	nop
	sw	$t5, 0($s3)		# lands in the I-cache
	sw	$t2, 4($s3)
	sw	$t3, 8($s3)
	li	$t0, SR_BEV
	mtc0	$t0, $12
	nop
	nop
	jalr	$s3
	li	$v0, 0
	CHECK	$v0, 2, 9		# executed the cache copy
	lw	$t1, 0($s2)
	nop
	CHECK	$t1, 0x24020001, 10	# memory still holds li v0,1
	PASS

func_li1:
	li	$v0, 1
	jr	$ra
	nop
func_li2:
	li	$v0, 2
