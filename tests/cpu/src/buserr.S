# Bus errors: DBE on load (uncached and cached), DBE in a delay slot (BD),
# IBE on fetch.
#include "../r3k_test.inc"
	.text
	.globl	test_main
test_main:
	li	$s0, BERR
	EXPECT_EXC 1f
dbe1:	lw	$t0, 0($s0)
	FAIL	1
1:	LDS	$t1, S_CAUSE
	li	$t2, 0x8000007c
	and	$t1, $t1, $t2
	CHECK	$t1, (7<<2), 2
	LDS	$t1, S_EPC
	CHECKL	$t1, dbe1, 3

	EXPECT_EXC 2f
br1:	b	3f
	lw	$t0, 4($s0)		# DBE in delay slot: EPC = branch, BD set
3:	FAIL	4
2:	LDS	$t1, S_CAUSE
	li	$t2, 0x8000007c
	and	$t1, $t1, $t2
	CHECK	$t1, 0x80000000|(7<<2), 5
	LDS	$t1, S_EPC
	CHECKL	$t1, br1, 6

	EXPECT_EXC 4f
	li	$t0, 0x9f800010		# cached alias: refill bus error
	lw	$t0, 0($t0)
	FAIL	7
4:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (7<<2), 8

	EXPECT_EXC 5f
	jr	$s0			# IBE: EPC = target
	nop
	FAIL	9
5:	LDS	$t1, S_CAUSE
	andi	$t1, 0x7c
	CHECK	$t1, (6<<2), 10
	LDS	$t1, S_EPC
	CHECK	$t1, BERR, 11
	PASS
