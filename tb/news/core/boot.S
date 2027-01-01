# R3000 side of the core bench, linked at a0c00000 and entered through the
# boot window. Results go to a mailbox at 2000, one word each.
        .set noreorder
        .set noat
        .text
        .globl _start
_start: lui   $8, 0xB800            # registers
        li    $9, 0xA0002000        # mailbox
        li    $10, 0x12345678
        sw    $10, 0($9)            # 00 alive
        lbu   $11, 1($9)
        nop
        sw    $11, 4($9)            # 04 byte order: 34
        la    $12, 1f
        jr    $12                   # out of the window
        nop
1:      la    $12, vec              # exception handler to 80000080
        li    $13, 0xA0000080
        li    $14, 12
2:      lw    $15, 0($12)
        addiu $12, $12, 4
        sw    $15, 0($13)
        addiu $14, $14, -1
        bnez  $14, 2b
        addiu $13, $13, 4
        mtc0  $0, $12               # BEV off, interrupts masked
        li    $10, 1
        sw    $10, 0x40($8)         # window off
        sw    $10, 0x84($8)         # LED 1
        li    $20, 0
        lui   $12, 0xBFC0
        lw    $15, 0($12)           # the window is now a bus error
        nop
        sw    $20, 8($9)            # 08 one
        sw    $21, 0xC($9)          # 0C cause
        lui   $12, 0xB000
        lw    $15, 0($12)           # empty UBUS
        nop
        sw    $20, 0x10($9)         # 10 two
        li    $12, 0xB0123458
        sw    $10, 0($12)           # write error: Int4
        li    $14, 100
3:      bnez  $14, 3b
        addiu $14, $14, -1
        mfc0  $15, $13
        lui   $12, 0xBC00
        sw    $15, 0x14($9)         # 14 cause, bit 14
        lw    $16, 0($12)
        nop
        sw    $16, 0x18($9)         # 18 10123458
        mfc0  $15, $13
        nop
        sw    $15, 0x1C($9)         # 1C cause, bit 14 clear
        sw    $10, 0x104($8)        # timer on by the alias
4:      mfc0  $15, $13
        nop
        andi  $15, $15, 0x1000
        beqz  $15, 4b
        nop
        sw    $15, 0x20($9)         # 20 1000
        sw    $0, 0x104($8)
5:      bc0t  5b                    # write buffer empty
        nop
        mfc0  $15, $13
        nop
        andi  $15, $15, 0x1000
        sw    $15, 0x24($9)         # 24 0
# interrupts both ways, 8 rounds
        li    $17, 8
        sw    $10, 0x28($9)         # 28 ready
6:      mfc0  $15, $13
        nop
        andi  $15, $15, 0x0800
        beqz  $15, 6b
        nop
        sw    $0, 0x60($8)          # clear
        lw    $0, 0($9)
        nop
        mfc0  $15, $13
        nop
        andi  $15, $15, 0x0800
        or    $18, $18, $15         # still pending: an error
        sw    $10, 0x20($8)         # answer
        addiu $17, $17, -1
        bnez  $17, 6b
        nop
        sw    $18, 0x2C($9)         # 2C 0
# a masked FPU trap shows on Int3 alone
        lui   $12, 0x2000
        mtc0  $12, $12
        nop
        nop
        li    $12, 0x800
        ctc1  $12, $31
        mtc1  $0, $f0
        nop
        div.s $f2, $f0, $f0
        cfc1  $15, $31
        nop
        mfc0  $15, $13
        nop
        andi  $15, $15, 0xfc00
        sw    $15, 0x38($9)         # 38 2000
        ctc1  $0, $31
# cached code and data: sum 1024 words at 4000
        la    $12, 7f
        li    $13, 0xDFFFFFFF
        and   $12, $12, $13         # to kseg0
        jr    $12
        nop
7:      li    $12, 0x80004000
        li    $14, 1024
        li    $16, 0
8:      lw    $15, 0($12)
        addiu $12, $12, 4
        addiu $14, $14, -1
        bnez  $14, 8b
        addu  $16, $16, $15
        sw    $16, 0x30($9)         # 30 sum
# lock at 3000, counter at 3004: 100 times
        li    $12, 0xA8003000
        li    $13, 0xA0003000
        li    $14, 100
9:      lw    $15, 0($12)
        nop
        bltz  $15, 9b
        nop
        lw    $16, 4($13)
        nop
        addiu $16, $16, 1
        sw    $16, 4($13)
        lw    $16, 4($13)
        nop
        sw    $0, 0($12)
        addiu $14, $14, -1
        bnez  $14, 9b
        nop
        sw    $10, 0x34($9)         # 34 done
10:     b     10b
        nop
vec:    mfc0  $21, $13
        mfc0  $22, $14
        addiu $20, $20, 1
        addiu $22, $22, 4
        jr    $22
        rfe
        nop
        nop
        nop
        nop
        nop
        nop
