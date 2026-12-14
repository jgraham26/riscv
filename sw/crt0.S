.section .text.init
.global _start
_start:
    /* Set physical stack pointer before MMU is enabled */
    la sp, _stack_top

    /* Install M-mode trap vector (physical address before paging) */
    la t0, m_trap_vector
    csrw mtvec, t0

    /* Zero .bss */
    la t0, __bss_start
    la t1, __bss_end
1:
    bgeu t0, t1, 2f
    sd zero, 0(t0)
    addi t0, t0, 8
    j 1b
2:
    call m_mode_init

    /* Halt if m_mode_init ever returns */
    li t0, 0x8000FFF8
    li t1, 2
    sd t1, 0(t0)
3:
    j 3b

/* =========================================================================
 * Machine-Mode SBI Trap Vector (handles S-mode ECALLs & MTI -> STIP injection)
 * ========================================================================= */
.section .text
.align 4
.global m_trap_vector
m_trap_vector:
    /* Switch to physical M-mode stack (0x8000FF00) so higher-half S-mode sp never misses RAM */
    csrw mscratch, sp
    li   sp, 0x8000FF00

    addi sp, sp, -128
    sd ra,   0(sp)
    sd t0,   8(sp)
    sd t1,  16(sp)
    sd t2,  24(sp)
    sd t3,  32(sp)
    sd t4,  40(sp)
    sd t5,  48(sp)
    sd t6,  56(sp)
    sd a0,  64(sp)
    sd a1,  72(sp)
    sd a2,  80(sp)
    sd a3,  88(sp)
    sd a4,  96(sp)
    sd a5, 104(sp)
    sd a6, 112(sp)
    sd a7, 120(sp)

    csrr a0, mcause
    csrr a1, mepc
    mv   a2, a7      /* Pass sbi_eid directly from register a7 */
    call m_trap_handler
    csrw mepc, a0

    ld ra,   0(sp)
    ld t0,   8(sp)
    ld t1,  16(sp)
    ld t2,  24(sp)
    ld t3,  32(sp)
    ld t4,  40(sp)
    ld t5,  48(sp)
    ld t6,  56(sp)
    ld a0,  64(sp)
    ld a1,  72(sp)
    ld a2,  80(sp)
    ld a3,  88(sp)
    ld a4,  96(sp)
    ld a5, 104(sp)
    ld a6, 112(sp)
    ld a7, 120(sp)
    addi sp, sp, 128

    csrr sp, mscratch
    mret

/* =========================================================================
 * Supervisor-Mode Trap Vector (Higher-Half Virtual Address)
 * ========================================================================= */
.align 4
.global s_trap_vector
s_trap_vector:
    /* Swap sp with sscratch if coming from U-mode (sscratch holds kernel trap stack) */
    csrrw sp, sscratch, sp
    bnez sp, 1f
    /* If sscratch was 0, trap came from S-mode: restore kernel sp */
    csrrw sp, sscratch, sp
1:
    addi sp, sp, -144
    sd ra,    0(sp)
    sd t0,    8(sp)
    sd t1,   16(sp)
    sd t2,   24(sp)
    sd t3,   32(sp)
    sd t4,   40(sp)
    sd t5,   48(sp)
    sd t6,   56(sp)
    sd a0,   64(sp)
    sd a1,   72(sp)
    sd a2,   80(sp)
    sd a3,   88(sp)
    sd a4,   96(sp)
    sd a5,  104(sp)
    sd a6,  112(sp)
    sd a7,  120(sp)
    csrr t0, sscratch
    sd t0,  128(sp) /* Save user sp (or 0 if S-mode trap) */

    /* Clear sscratch while in S-mode so nested S-mode traps keep kernel sp */
    csrw sscratch, zero

    csrr a0, scause
    csrr a1, sepc
    csrr a2, stval
    mv   a3, sp      /* Pass trap frame pointer so syscall can read a0..a7 */
    call s_trap_handler
    csrw sepc, a0

    /* Restore sscratch (user sp if returning to U-mode, 0 if returning to S-mode) */
    ld t0,  128(sp)
    csrw sscratch, t0

    ld ra,    0(sp)
    ld t0,    8(sp)
    ld t1,   16(sp)
    ld t2,   24(sp)
    ld t3,   32(sp)
    ld t4,   40(sp)
    ld t5,   48(sp)
    ld t6,   56(sp)
    ld a0,   64(sp)
    ld a1,   72(sp)
    ld a2,   80(sp)
    ld a3,   88(sp)
    ld a4,   96(sp)
    ld a5,  104(sp)
    ld a6,  112(sp)
    ld a7,  120(sp)
    addi sp, sp, 144

    /* Swap back to user sp if sscratch != 0 */
    csrrw sp, sscratch, sp
    bnez sp, 2f
    csrrw sp, sscratch, sp
2:
    sret