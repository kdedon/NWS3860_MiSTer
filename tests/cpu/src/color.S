# Cache color prediction: four kuseg pages mapped to physical pages whose
# colors (index bits 16:12) differ from the virtual ones, each by a
# different amount. Loads and stores walk the pages through one base
# register, so its predicted color is wrong at every page change; code
# copied across the boundary of two of the pages runs from there, so
# sequential fetch crosses into a page of another color, and calls back
# and forth. Every value is checked here and by lockstep.
#include "../r3k_test.inc"
	.equ	VA, 0x00400000
	.text
	.globl	test_main
test_main:
	mtc0	$zero, $12		# BEV=0, kernel mode, caches not isolated
	nop
	# invalidate all 64 entries
	li	$t0, 0
	li	$t1, 0x80000000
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
	# VA + 4K*k -> phys[k], global, valid, dirty, cached
	la	$t3, phys
	li	$t0, 0
	li	$t1, VA
2:	lw	$t4, 0($t3)
	mtc0	$t1, $10
	ori	$t4, 0x700
	mtc0	$t4, $2
	sll	$t2, $t0, 8
	mtc0	$t2, $0
	nop
	tlbwi
	addiu	$t3, 4
	addiu	$t0, 1
	addiu	$t1, 0x1000
	sltiu	$t2, $t0, 4
	bnez	$t2, 2b
	nop

	# data: word k*0x101 + n at phys[k] + 0x100 + 4n (kseg1), read through VA
	la	$t3, phys
	li	$t0, 0
3:	lw	$t4, 0($t3)
	lui	$t5, 0xa000
	or	$t4, $t4, $t5
	addiu	$t4, 0x100
	li	$t6, 0
4:	sll	$t7, $t0, 8
	or	$t7, $t7, $t0
	addu	$t7, $t7, $t6
	sll	$t8, $t6, 2
	addu	$t8, $t8, $t4
	sw	$t7, 0($t8)
	addiu	$t6, 1
	sltiu	$t8, $t6, 8
	bnez	$t8, 4b
	nop
	addiu	$t3, 4
	addiu	$t0, 1
	sltiu	$t8, $t0, 4
	bnez	$t8, 3b
	nop

	# one base register across the pages, twice (cold, then warm)
	li	$s7, 2
5:	li	$s0, VA
	li	$v0, 0
	li	$s1, 4
6:	lw	$t0, 0x104($s0)	# k*0x101 + 1
	lw	$t1, 0x108($s0)	# + 2
	addu	$v0, $v0, $t0
	addu	$v0, $v0, $t1
	sb	$t0, 0x10d($s0)		# partial store, then read back
	lw	$t2, 0x10c($s0)
	addiu	$s0, 0x1000
	addiu	$s1, -1
	bnez	$s1, 6b
	addu	$v0, $v0, $t2
	addiu	$s7, -1
	bnez	$s7, 5b
	nop
	# the sum (endian dependent: the byte store) is checked by lockstep
	li	$t9, 0xa0000f80
	sw	$v0, 0($t9)
	# stores through VA, read back through kseg1
	li	$s0, VA + 0x3000
	li	$t0, 0x5a5a1234
	sw	$t0, 0x110($s0)
	li	$s0, VA + 0x1000
	li	$t0, 0x0bad0f00
	sw	$t0, 0x110($s0)
	la	$t3, phys
	lw	$t4, 12($t3)
	lui	$t5, 0xa000
	or	$t4, $t4, $t5
	lw	$t1, 0x110($t4)
	nop
	CHECK	$t1, 0x5a5a1234, 1
	lw	$t4, 4($t3)
	nop
	or	$t4, $t4, $t5
	lw	$t1, 0x110($t4)
	nop
	CHECK	$t1, 0x0bad0f00, 2

	# code across VA+0x2000 / VA+0x3000: copy blk to VA + 0x2FE0
	la	$t0, blk
	la	$t1, blk_end
	li	$t2, VA + 0x2fe0
7:	lw	$t3, 0($t0)
	addiu	$t0, 4
	sw	$t3, 0($t2)
	bne	$t0, $t1, 7b
	addiu	$t2, 4
8:	bc0f	8b			# written to memory before it is fetched
	nop
	li	$s0, VA
	li	$t0, VA + 0x2fe0
	jalr	$t0
	li	$v1, 0
	CHECK	$v1, 0x370, 3
	jalr	$t0			# again, warm
	li	$v1, 0
	CHECK	$v1, 0x370, 4
	PASS

	# position independent: runs from VA + 0x2FE0, crosses into VA + 0x3000
blk:	lw	$t1, 0x1104($s0)	# 0x102
	nop
	addu	$v1, $v1, $t1
	lw	$t1, 0x3104($s0)	# 0x304
	nop
	addu	$v1, $v1, $t1
	lw	$t1, 0x104($s0)	# 1
	nop				# page boundary about here
	addu	$v1, $v1, $t1
	lw	$t1, 0x2108($s0)	# 0x204
	nop
	addu	$v1, $v1, $t1
	lw	$t1, 0x1108($s0)	# 0x103
	nop
	addu	$v1, $v1, $t1
	lw	$t1, 0x3100($s0)	# 0x303
	nop
	addu	$v1, $v1, $t1
	jr	$ra
	subu	$v1, $v1, 0x6a1
blk_end:

	.data
phys:	.word	0x00030000, 0x00047000, 0x0005c000, 0x00061000
