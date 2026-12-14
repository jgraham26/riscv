#include <stdint.h>
#include <stddef.h>

#define PHYS_RAM_BASE      0x80000000ULL
#define VIRT_KERNEL_BASE   0xFFFFFFFF80000000ULL
#define VIRT_OFFSET        (VIRT_KERNEL_BASE - PHYS_RAM_BASE)

#define PHYS_UART_BASE     0x10000000ULL
#define VIRT_UART_BASE     0xFFFFFFFF10000000ULL
#define HALT_VIRT_ADDR     (VIRT_KERNEL_BASE + 0xFFF8ULL)

#define USER_CODE_VA       0x0000000000400000ULL
#define USER_DEMAND_VA     0x0000000000401000ULL
#define USER_STACK_TOP     0x0000000000400F00ULL

#define VIRT_TO_PHYS(va) ((uint64_t)(uintptr_t)(va) & 0x00000000FFFFFFFFULL)
#define PHYS_TO_VIRT(pa) ((uint64_t)(pa) | 0xFFFFFFFF00000000ULL)

/* Sv39 Page Table Entry Bits */
#define PTE_V (1ULL << 0)
#define PTE_R (1ULL << 1)
#define PTE_W (1ULL << 2)
#define PTE_X (1ULL << 3)
#define PTE_U (1ULL << 4)
#define PTE_G (1ULL << 5)
#define PTE_A (1ULL << 6)
#define PTE_D (1ULL << 7)

#define SATP_MODE_SV39 (8ULL << 60)

/* Syscall & SBI numbers */
#define SBI_SHUTDOWN   0x08
#define SYS_WRITE      1
#define SYS_EXIT       93

extern uint8_t __page_pool_start[];
extern uint8_t __page_pool_end[];
extern void s_trap_vector(void);

static uintptr_t next_free_page_phys = 0;
static uint64_t *root_pt_virt = NULL;
static uint64_t  root_pt_phys = 0;

static volatile int sum_fault_tested = 0;
static volatile int demand_page_handled = 0;
static volatile int mmu_active = 0;

/* =========================================================================
 * Early Physical & Virtual UART Helpers
 * ========================================================================= */
static inline uintptr_t uart_base(void) {
    return mmu_active ? VIRT_UART_BASE : PHYS_UART_BASE;
}

static void uart_putc(char c) {
    volatile uint8_t *thr = (volatile uint8_t *)(uart_base() + 0);
    volatile uint8_t *lsr = (volatile uint8_t *)(uart_base() + 5);
    while ((*lsr & (1 << 5)) == 0);
    *thr = (uint8_t)c;
}

static void uart_puts(const char *s) {
    while (*s) {
        if (*s == '\n') uart_putc('\r');
        uart_putc(*s++);
    }
}

static void uart_puthex(uint64_t v) {
    const char hex[] = "0123456789abcdef";
    uart_puts("0x");
    for (int i = 60; i >= 0; i -= 4) {
        uart_putc(hex[(v >> i) & 0xf]);
    }
}

static void kernel_halt(uint64_t code) {
    if (mmu_active) {
        *(volatile uint64_t *)HALT_VIRT_ADDR = code;
    } else {
        *(volatile uint64_t *)0x8000FFF8ULL = code;
    }
    while (1);
}

/* =========================================================================
 * Physical 4 KiB Page Frame Allocator & Sv39 Page Table Mapper
 * ========================================================================= */
static uint64_t alloc_phys_page(void) {
    uint64_t pa = next_free_page_phys;
    uint64_t limit = VIRT_TO_PHYS(__page_pool_end);
    if (pa + 4096ULL > limit) {
        uart_puts("KERNEL PANIC: Out of physical pages!\n");
        kernel_halt(99);
    }
    next_free_page_phys += 4096ULL;

    uint64_t *va = (uint64_t*)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(pa) : pa);
    for (int i = 0; i < 512; i++) va[i] = 0;
    return pa;
}

static void map_page_4k(uint64_t *l2_va, uint64_t va, uint64_t pa, uint64_t flags) {
    uint64_t vpn2 = (va >> 30) & 0x1FFULL;
    uint64_t vpn1 = (va >> 21) & 0x1FFULL;
    uint64_t vpn0 = (va >> 12) & 0x1FFULL;
    uint64_t off  = mmu_active ? VIRT_OFFSET : 0ULL;

    uint64_t *l1_va;
    if ((l2_va[vpn2] & PTE_V) == 0) {
        uint64_t l1_pa = alloc_phys_page();
        l2_va[vpn2] = ((l1_pa >> 12) << 10) | PTE_V;
        l1_va = (uint64_t *)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(l1_pa) : l1_pa);
    } else {
        uint64_t l1_pa = ((l2_va[vpn2] >> 10) & 0xFFFFFFFFFFFULL) << 12;
        l1_va = (uint64_t *)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(l1_pa) : l1_pa);
    }

    uint64_t *l0_va;
    if ((l1_va[vpn1] & PTE_V) == 0) {
        uint64_t l0_pa = alloc_phys_page();
        l1_va[vpn1] = ((l0_pa >> 12) << 10) | PTE_V;
        l0_va = (uint64_t *)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(l0_pa) : l0_pa);
    } else {
        uint64_t l0_pa = ((l1_va[vpn1] >> 10) & 0xFFFFFFFFFFFULL) << 12;
        l0_va = (uint64_t *)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(l0_pa) : l0_pa);
    }

    l0_va[vpn0] = ((pa >> 12) << 10) | flags | PTE_V | PTE_A | PTE_D;
}

static void map_megapage_2m(uint64_t *l2_va, uint64_t va, uint64_t pa, uint64_t flags) {
    uint64_t vpn2 = (va >> 30) & 0x1FFULL;
    uint64_t vpn1 = (va >> 21) & 0x1FFULL;
    uint64_t off  = mmu_active ? VIRT_OFFSET : 0ULL;

    uint64_t *l1_va;
    if ((l2_va[vpn2] & PTE_V) == 0) {
        uint64_t l1_pa = alloc_phys_page();
        l2_va[vpn2] = ((l1_pa >> 12) << 10) | PTE_V;
        l1_va = (uint64_t *)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(l1_pa) : l1_pa);
    } else {
        uint64_t l1_pa = ((l2_va[vpn2] >> 10) & 0xFFFFFFFFFFFULL) << 12;
        l1_va = (uint64_t *)(uintptr_t)(mmu_active ? PHYS_TO_VIRT(l1_pa) : l1_pa);
    }

    /* Leaf PTE at Level 1 (2 MiB megapage, PPN[0] = 0) */
    l1_va[vpn1] = ((pa >> 12) << 10) | flags | PTE_V | PTE_A | PTE_D;
}

/* =========================================================================
 * Machine-Mode SBI Handler (runs at physical addresses)
 * ========================================================================= */
uint64_t m_trap_handler(uint64_t mcause, uint64_t mepc, uint64_t sbi_eid) {
    if (mcause == 9ULL) {
        if (sbi_eid == SBI_SHUTDOWN) {
            *(volatile uint64_t *)0x8000FFF8ULL = 1;
            while (1);
        }
        return mepc + 4;
    }
    *(volatile uint64_t *)0x8000FFF8ULL = 3;
    while (1);
    return mepc;
}

/* =========================================================================
 * User-Mode Payload (copied to physical frame mapped at 0x0000_0000_0040_0000)
 * ========================================================================= */
static void __attribute__((naked)) user_payload_template(void) {
    asm volatile(
        /* 1. Prepare user message on user stack & invoke SYS_WRITE(1, buf, len) */
        "addi sp, sp, -32\n"
        "li t0, 0x206f6c6c6548\n"    /* "Hello " (6 bytes) */
        "sd t0, 0(sp)\n"
        "li t0, 0x0a2143534952\n"    /* "RISC!\n" (6 bytes) */
        "sd t0, 6(sp)\n"
        "li a0, 1\n"                 /* fd = stdout */
        "mv a1, sp\n"                /* user buffer VA */
        "li a2, 12\n"                /* length = 12 */
        "li a7, 1\n"                 /* SYS_WRITE */
        "ecall\n"

        /* 2. Touch unmapped demand-paged VA 0x401000 -> triggers scause=15 */
        "li t1, 0x401000\n"
        "li t2, 0xCAFEBABE12345678\n"
        "sd t2, 0(t1)\n"
        "ld t3, 0(t1)\n"
        "bne t2, t3, 1f\n"

        /* 3. Exit cleanly via SYS_EXIT(0) */
        "li a0, 0\n"
        "li a7, 93\n"
        "ecall\n"
        "1:\n"
        "li a0, 1\n"
        "li a7, 93\n"
        "ecall\n"
    );
}

/* =========================================================================
 * Supervisor-Mode Trap & Syscall Handler (Higher-Half Virtual Space)
 * ========================================================================= */
struct trap_frame {
    uint64_t ra;
    uint64_t t[7];
    uint64_t a[8];
    uint64_t user_sp;
};

uint64_t s_trap_handler(uint64_t scause, uint64_t sepc, uint64_t stval, struct trap_frame *tf) {
    /* 1. Delegated U-mode ECALL (Syscall) */
    if (scause == 8ULL) {
        uint64_t syscall_num = tf->a[7];
        if (syscall_num == SYS_WRITE) {
            const char *user_buf = (const char *)tf->a[1];
            size_t len = (size_t)tf->a[2];

            /* First access with SUM=0 to verify Supervisor User Memory protection traps! */
            if (!sum_fault_tested) {
                volatile char probe = user_buf[0];
                (void)probe;
            }

            /* Enable sstatus.SUM (bit 18) to read user buffer safely */
            uint64_t sum_bit = (1ULL << 18);
            asm volatile("csrs sstatus, %0" :: "r"(sum_bit));
            uart_puts("[S-Kernel] User syscall write: ");
            for (size_t i = 0; i < len; i++) {
                uart_putc(user_buf[i]);
            }
            asm volatile("csrc sstatus, %0" :: "r"(sum_bit));

            tf->a[0] = len;
            return sepc + 4;
        } else if (syscall_num == SYS_EXIT) {
            if (tf->a[0] != 0 || !sum_fault_tested || !demand_page_handled) {
                uart_puts("[S-Kernel] U-Mode exit verification failed!\n");
                kernel_halt(4);
            }
            uart_puts("[S-Kernel] U-Mode exited cleanly (code 0). Requesting SBI shutdown...\n");
            asm volatile (
                "li a7, %0\n"
                "ecall\n"
                :: "i"(SBI_SHUTDOWN)
                : "a7", "memory"
            );
        }
    }

    /* 2. Delegated Load Page Fault (scause = 13) -> triggered by SUM=0 probe! */
    if (scause == 13ULL && !sum_fault_tested) {
        sum_fault_tested = 1;
        uart_puts("[S-Kernel] Verified SUM=0 Load Page Fault at stval = ");
        uart_puthex(stval);
        uart_puts("\n");
        /* Skip the 4-byte lb/lbu probe instruction in S-mode */
        return sepc + 4;
    }

    /* 3. Delegated Store Page Fault (scause = 15) -> Demand Paging for 0x401000! */
    if (scause == 15ULL && (stval & ~0xFFFULL) == USER_DEMAND_VA && !demand_page_handled) {
        demand_page_handled = 1;
        uart_puts("[S-Kernel] Demand-paging 4 KiB frame for stval = ");
        uart_puthex(stval);
        uart_puts("\n");

        uint64_t new_pa = alloc_phys_page();
        map_page_4k(root_pt_virt, USER_DEMAND_VA, new_pa, PTE_R | PTE_W | PTE_U);
        asm volatile("sfence.vma %0, zero" :: "r"(USER_DEMAND_VA) : "memory");
        /* Re-execute the faulting U-mode store instruction! */
        return sepc;
    }

    uart_puts("[S-Kernel] UNHANDLED TRAP! scause=");
    uart_puthex(scause);
    uart_puts(" sepc=");
    uart_puthex(sepc);
    uart_puts(" stval=");
    uart_puthex(stval);
    uart_puts("\n");
    kernel_halt(5);
    return sepc;
}

/* =========================================================================
 * Higher-Half S-Mode Kernel Entry (runs at 0xFFFF_FFFF_8000_xxxx)
 * ========================================================================= */
void kernel_high_main(void) {
    mmu_active = 1;

    /* Update stack pointer to higher-half virtual alias and install higher-half stvec */
    asm volatile(
        "add sp, sp, %0\n"
        "csrw stvec, %1\n"
        :: "r"(VIRT_OFFSET), "r"(s_trap_vector)
    );

    /* Unmap low identity megapage (0x80000000) so kernel runs purely in higher half */
    root_pt_virt[(PHYS_RAM_BASE >> 30) & 0x1FFULL] = 0;
    asm volatile("sfence.vma zero, zero" ::: "memory");

    uart_puts("[S-Kernel] Running in higher-half Sv39 virtual space!\n");

    /* Allocate physical page for U-mode code & stack, copy user payload */
    uint64_t user_pa = alloc_phys_page();
    uint8_t *user_va_kernel = (uint8_t *)(uintptr_t)PHYS_TO_VIRT(user_pa);
    const uint8_t *src = (const uint8_t *)(uintptr_t)user_payload_template;
    for (int i = 0; i < 256; i++) {
        user_va_kernel[i] = src[i];
    }

    /* Map USER_CODE_VA (0x400000) with U=1, R=1, W=1, X=1 */
    map_page_4k(root_pt_virt, USER_CODE_VA, user_pa, PTE_R | PTE_W | PTE_X | PTE_U);
    asm volatile("sfence.vma zero, zero" ::: "memory");

    uart_puts("[S-Kernel] Dropping to U-mode at 0x0000000000400000...\n");

    /* Configure sscratch = kernel trap stack, sp = USER_STACK_TOP, SPP = 0 (U-mode), SPIE = 1 */
    uint64_t sstatus;
    uint64_t kernel_trap_sp = VIRT_KERNEL_BASE + 0xF000ULL;
    asm volatile("csrr %0, sstatus" : "=r"(sstatus));
    sstatus &= ~(1ULL << 8); /* SPP = 0 (U-mode) */
    sstatus |=  (1ULL << 5); /* SPIE = 1 */
    asm volatile(
        "csrw sscratch, %0\n"
        "csrw sstatus,  %1\n"
        "csrw sepc,     %2\n"
        "mv   sp,       %3\n"
        "sret\n"
        :: "r"(kernel_trap_sp), "r"(sstatus), "r"(USER_CODE_VA), "r"(USER_STACK_TOP)
    );
}

/* =========================================================================
 * S-Mode Physical Trampoline (builds initial Sv39 page tables, enables satp)
 * ========================================================================= */
void s_mode_trampoline(void) {
    uart_puts("[S-Boot] Building initial Sv39 page tables...\n");

    next_free_page_phys = VIRT_TO_PHYS(__page_pool_start);
    root_pt_phys = alloc_phys_page();
    root_pt_virt = (uint64_t *)(uintptr_t)PHYS_TO_VIRT(root_pt_phys);
    uint64_t *l2_phys = (uint64_t *)(uintptr_t)root_pt_phys;

    /* 1. Temporary identity map for 0x80000000 (2 MiB megapage) */
    map_megapage_2m(l2_phys, PHYS_RAM_BASE, PHYS_RAM_BASE, PTE_R | PTE_W | PTE_X | PTE_G);

    /* 2. Higher-half kernel map: 0xFFFFFFFF80000000 -> 0x80000000 (2 MiB megapage) */
    map_megapage_2m(l2_phys, VIRT_KERNEL_BASE, PHYS_RAM_BASE, PTE_R | PTE_W | PTE_X | PTE_G);

    /* 3. Higher-half UART MMIO map: 0xFFFFFFFF10000000 -> 0x10000000 (4 KiB page) */
    map_page_4k(l2_phys, VIRT_UART_BASE, PHYS_UART_BASE, PTE_R | PTE_W | PTE_G);

    /* Enable Sv39 paging & jump to higher-half kernel_high_main */
    uint64_t satp_val = SATP_MODE_SV39 | (root_pt_phys >> 12);
    uint64_t high_entry_va = PHYS_TO_VIRT(kernel_high_main);

    asm volatile(
        "csrw satp, %0\n"
        "sfence.vma zero, zero\n"
        "jr %1\n"
        :: "r"(satp_val), "r"(high_entry_va)
        : "memory"
    );
}

/* =========================================================================
 * Machine-Mode Entry (configures delegation & drops to S-mode)
 * ========================================================================= */
void m_mode_init(void) {
    uart_puts("[M-Boot] Configuring trap delegation and entering S-mode...\n");

    /* Delegate U-mode ECALL (8) & Page Faults (12, 13, 15) to S-mode */
    uint64_t medeleg_val = (1ULL << 8) | (1ULL << 12) | (1ULL << 13) | (1ULL << 15);
    uint64_t mideleg_val = (1ULL << 1) | (1ULL << 5) | (1ULL << 9);
    asm volatile("csrw medeleg, %0" :: "r"(medeleg_val));
    asm volatile("csrw mideleg, %0" :: "r"(mideleg_val));

    /* Drop to S-mode (MPP = 01) at physical address of s_mode_trampoline */
    uint64_t mstatus;
    asm volatile("csrr %0, mstatus" : "=r"(mstatus));
    mstatus = (mstatus & ~(3ULL << 11)) | (1ULL << 11);
    uint64_t tramp_phys = VIRT_TO_PHYS(s_mode_trampoline);
    asm volatile(
        "csrw mstatus, %0\n"
        "csrw mepc,    %1\n"
        "mret\n"
        :: "r"(mstatus), "r"(tramp_phys)
    );
}