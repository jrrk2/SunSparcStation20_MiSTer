/* SPDX-License-Identifier: GPL-2.0-or-later
 *
 * start.S: the reset entry of the DDR3 start-up program (vc707/ddrinit),
 * which the open flow's board top gives the machine as its PROM until the
 * LiteDRAM core is initialised (rtl/vc707/litedram_boot.sv).
 *
 * The CPU starts at address 0 in boot mode: instructions come from the PROM
 * (here litedram_boot's ROM) whatever their address, data accesses with the
 * MMU and caches off go to physical memory with PA[35:32] = 0, uncached.
 * The image is linked at 0 and copied from the PROM (read through ASI 0x2f,
 * PA 0xF_F000_0000 up) to the RAM at physical 0, so its constants and
 * variables are at their link addresses while its code goes on coming from
 * the PROM. The instruction cache is turned on after the copy (the PROM
 * area is cacheable; the data cache stays off, since LiteDRAM's registers
 * sit in space the core takes for RAM), and icache_off() turns it off and
 * flash-clears it before the hand-over, so the real PROM, at the same
 * addresses, finds no line of this one. The stack is at the top of the
 * RAM (64 KB). Traps stay off
 * except the window traps; anything else ends in bad_trap, which prints
 * its type on ttya and stops.
 *
 * Every CPU leaves reset here; only CPU 0 (MMU control bits 3:2, as the
 * core reports it) runs the program, the others wait in the PROM.
 */

#define PSR_EF          0x00001000
#define PSR_PIL_MASK    0x00000f00
#define PSR_S           0x00000080
#define PSR_PS          0x00000040
#define PSR_ET          0x00000020
#define RAM_TOP         0x00010000      /* litedram_boot's RAM: 64 KB at PA 0 */
#define PROM_PA_LOW     0xf0000000      /* PA 0xF_F000_0000 through ASI 0x2f */
#define TTYA_CTRL       0xf1100004      /* ESCC channel A, through ASI 0x2f */
#define TTYA_DATA       0xf1100006
#define MCNTL_IE        0x00000200      /* MMU control: instruction cache on */

        .section .text.start, "ax", @progbits
        .globl trap_table
trap_table:
        /* tt 0x00: reset */
        sethi %hi(reset), %l4
        jmp %l4 + %lo(reset)
        nop
        nop
        /* tt 0x01-0x04 */
        .rept 4
        ba bad_trap
        rd %psr, %l0
        nop
        nop
        .endr
        /* tt 0x05: window overflow */
        ba window_overflow
        rd %psr, %l0
        nop
        nop
        /* tt 0x06: window underflow */
        ba window_underflow
        rd %psr, %l0
        nop
        nop
        /* tt 0x07-0xff */
        .rept 249
        ba bad_trap
        rd %psr, %l0
        nop
        nop
        .endr

reset:
        lda [%g0] 4, %l0                /* MMU control: bits 3:2 the CPU */
        srl %l0, 2, %l0
        andcc %l0, 3, %g0
        bne park
        nop
        wr %g0, (PSR_S | PSR_PS | PSR_PIL_MASK), %psr  /* ET=0, CWP=0, no FPU */
        nop ; nop ; nop
        wr %g0, 2, %wim                 /* window 1 invalid */
        nop ; nop ; nop
        wr %g0, %tbr                    /* the trap table is at 0 */
        nop ; nop ; nop

        /* the image into the RAM at its link address */
        set PROM_PA_LOW, %g1
        set image_end, %g2
        clr %g3
1:      lda [%g1 + %g3] 0x2f, %g4
        st %g4, [%g3]
        add %g3, 4, %g3
        cmp %g3, %g2
        blu 1b
        nop

        lda [%g0] 4, %g1                /* the instruction cache on */
        set MCNTL_IE, %g2
        or %g1, %g2, %g1
        sta %g1, [%g0] 4
        nop ; nop ; nop

        set RAM_TOP - 96, %sp
        clr %fp
        rd %psr, %g1
        or %g1, PSR_ET, %g1             /* traps on (for the window traps), PIL 15 */
        wr %g1, %psr
        nop ; nop ; nop
        call main
        nop
halt:   ba halt
        nop

park:   ba park
        nop

/* icache_off: the instruction cache off and flash-cleared (ASI 0x36) */
        .globl icache_off
icache_off:
        lda [%g0] 4, %o0
        set MCNTL_IE, %o1
        andn %o0, %o1, %o0
        sta %o0, [%g0] 4
        nop ; nop ; nop
        sta %g0, [%g0] 0x36
        nop ; nop ; nop
        retl
        nop

/* the window traps, as in tests/cpu/src/runtime.S: rotate the WIM, spill
 * or fill the 16 registers of the window at its %sp, return to the save
 * or restore that trapped */
window_overflow:
        mov %wim, %l3
        mov %g1, %l7
        srl %l3, 1, %g1
        sll %l3, 7, %l4
        or %l4, %g1, %g1
        and %g1, 0xff, %g1
        mov %g0, %wim
        nop ; nop ; nop
        save
        std %l0, [%sp + 0x00]
        std %l2, [%sp + 0x08]
        std %l4, [%sp + 0x10]
        std %l6, [%sp + 0x18]
        std %i0, [%sp + 0x20]
        std %i2, [%sp + 0x28]
        std %i4, [%sp + 0x30]
        std %i6, [%sp + 0x38]
        restore
        mov %g1, %wim
        nop ; nop ; nop
        mov %l7, %g1
        wr %l0, %psr
        nop ; nop ; nop
        jmp %l1
        rett %l2

window_underflow:
        mov %wim, %l3
        sll %l3, 1, %l4
        srl %l3, 7, %l5
        or %l5, %l4, %l5
        and %l5, 0xff, %l5
        mov %l5, %wim
        nop ; nop ; nop
        restore
        restore
        ldd [%sp + 0x00], %l0
        ldd [%sp + 0x08], %l2
        ldd [%sp + 0x10], %l4
        ldd [%sp + 0x18], %l6
        ldd [%sp + 0x20], %i0
        ldd [%sp + 0x28], %i2
        ldd [%sp + 0x30], %i4
        ldd [%sp + 0x38], %i6
        save
        save
        wr %l0, %psr
        nop ; nop ; nop
        jmp %l1
        rett %l2

/* any other trap: "TRAP tt" and the PC on ttya, then stop. Runs in the
 * trap window; the out registers are free (they belong to no window in
 * use), the locals are its own. */
bad_trap:
        rd %tbr, %l3
        srl %l3, 4, %l3
        and %l3, 0xff, %l3
        mov 'T', %o0
        call trap_putc
        nop
        mov ' ', %o0
        call trap_putc
        nop
        mov %l3, %o1
        call trap_hex
        mov 8, %o2
        mov ' ', %o0
        call trap_putc
        nop
        mov %l1, %o1
        call trap_hex
        mov 32, %o2
        mov '\r', %o0
        call trap_putc
        nop
        mov '\n', %o0
        call trap_putc
        nop
2:      ba 2b
        nop

/* trap_hex: %o1 in hex, its low %o2 bits (a multiple of 4); %o3-%o5 used */
trap_hex:
        mov %o7, %o5
1:      sub %o2, 4, %o2
        srl %o1, %o2, %o3
        and %o3, 15, %o3
        cmp %o3, 10
        bl 2f
        add %o3, '0', %o0
        add %o3, 'a' - 10, %o0
2:      call trap_putc
        nop
        tst %o2
        bne 1b
        nop
        jmp %o5 + 8
        nop

/* trap_putc: %o0 on ttya once its transmitter is empty; %o3/%o4 kept */
trap_putc:
        set TTYA_CTRL, %g5
3:      lduba [%g5] 0x2f, %g6
        andcc %g6, 4, %g0
        be 3b
        nop
        set TTYA_DATA, %g5
        retl
        stba %o0, [%g5] 0x2f
