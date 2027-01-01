# Fetches close behind a TLB write. The target of "tlbwr; jr; rfe" must see
# the new entry: one refill per fetch miss, never a second entry for the
# page (SR.TS clear). With an invalid entry a second copy would keep
# faulting after the handler has made the first one valid.
#   s7 refills taken, s6 general TLB exceptions taken
#include "../r3k_test.inc"

	.equ	ASID,  3 << 6
	.equ	FRAMEA, 0x00041000
	.equ	FRAMEB, 0x00042000

	.macro	HI va
	li	$t0, \va | ASID
	mtc0	$t0, $10
	.endm
	.macro	LO lo
	li	$t0, \lo
	mtc0	$t0, $2
	.endm
	# PROBE reg: reg = Index for the page in EntryHi
	.macro	PROBE reg
	nop
	tlbp
	nop
	nop
	mfc0	\reg, $0
	nop
	.endm
	.macro	NOTS code
	mfc0	$t1, $12
	li	$t2, 1 << 21
	and	$t1, $t1, $t2
	CHECK	$t1, 0, \code
	.endm

	.text
	.globl	test_main
test_main:
	mtc0	$zero, $12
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
	# refill handler at 0x80000000
	la	$t0, utlb
	li	$t1, 0xa0000000
	li	$t2, 8
1:	lw	$t3, 0($t0)
	addiu	$t0, 4
	sw	$t3, 0($t1)
	addiu	$t2, -1
	bnez	$t2, 1b
	addiu	$t1, 4
	# two frames of code returning 1 and 2, entered at 0 or 4
	la	$t0, codea
	li	$t1, 0xa0000000 + FRAMEA
	li	$t2, 0xa0000000 + FRAMEB
	lw	$t3, 0($t0)
	lw	$t4, 4($t0)
	lw	$t5, 8($t0)
	sw	$t3, 0($t1)
	sw	$t4, 4($t1)
	sw	$t3, 0($t2)
	sw	$t5, 4($t2)
	sw	$t3, 8($t1)
	sw	$zero, 12($t1)
	sw	$t3, 8($t2)
	sw	$zero, 12($t2)

	# valid entry: one refill, one entry
	li	$s5, 4
	li	$s0, 0x00500000
1:	li	$s7, 0
	li	$v0, 0
	ori	$t0, $s0, ASID
	mtc0	$t0, $10
	LO	FRAMEA | 0x200
	nop
	jalr	$s0
	nop
	CHECK	$v0, 1, 1
	CHECK	$s7, 1, 2
	NOTS	3
	ori	$t0, $s0, ASID
	mtc0	$t0, $10
	PROBE	$t1
	bltz	$t1, f4
	li	$t2, 0x800f0000		# Index still holds the match: drop it
	mtc0	$t2, $10
	mtc0	$zero, $2
	nop
	tlbwi
	mtc0	$t0, $10
	PROBE	$t1
	bgez	$t1, f5
	addiu	$s5, -1
	bnez	$s5, 1b
	addiu	$s0, 0x1000

	# invalid entry: the general handler finds it by TLBP and makes it valid
	li	$s7, 0
	li	$s6, 0
	li	$v0, 0
	SET_HOOK inval
	HI	0x00600000
	LO	0
	li	$s0, 0x00600000
	jalr	$s0
	nop
	CHECK	$v0, 1, 10
	CHECK	$s7, 1, 11
	CHECK	$s6, 1, 12
	NOTS	13

	# a page in use is moved to the other frame, the target three behind
	HI	0x00600000
	PROBE	$t1
	LO	FRAMEB | 0x200
	nop
	la	$ra, 2f
	tlbwi
	jr	$s0
	nop
2:	CHECK	$v0, 2, 20
	CHECK	$s7, 1, 21
	NOTS	22

	# one page in two address spaces: after EntryHi changes, the target
	# three behind comes from the new one
	LO	FRAMEB | 0x200
	li	$t0, 0x00700000 | 5 << 6
	mtc0	$t0, $10
	li	$t1, 20 << 8
	mtc0	$t1, $0
	nop
	tlbwi
	LO	FRAMEA | 0x200
	HI	0x00700000
	li	$t1, 21 << 8
	mtc0	$t1, $0
	nop
	tlbwi
	li	$s0, 0x00700004
	jalr	$s0
	nop
	CHECK	$v0, 1, 30
	li	$t0, 0x00700000 | 5 << 6
	la	$ra, 3f
	mtc0	$t0, $10
	jr	$s0
	nop
3:	CHECK	$v0, 2, 31
	CHECK	$s7, 1, 32
	NOTS	33
	PASS
f4:	FAIL	4
f5:	FAIL	5

codea:	jr	$ra
	li	$v0, 1
	li	$v0, 2

utlb:	mfc0	$k1, $14
	addiu	$s7, 1
	nop
	tlbwr
	jr	$k1
	rfe
	nop
	nop

inval:	addiu	$s6, 1
	sltiu	$k0, $s6, 4		# give up on a fault that repeats
	beqz	$k0, f14
	nop
	li	$k0, FRAMEA | 0x200
	tlbp
	mtc0	$k0, $2
	nop
	nop
	tlbwi
	mfc0	$k1, $14
	nop
	jr	$k1
	rfe
f14:	FAIL	14
