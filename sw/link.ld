OUTPUT_ARCH(riscv)
ENTRY(_start)

KERNEL_PHYS_BASE   = 0x80000000;
KERNEL_VIRT_BASE   = 0xFFFFFFFF80000000;
KERNEL_VIRT_OFFSET = KERNEL_VIRT_BASE - KERNEL_PHYS_BASE;

SECTIONS
{
    . = KERNEL_VIRT_BASE;

    .text : AT(ADDR(.text) - KERNEL_VIRT_OFFSET) {
        *(.text.init)
        *(.text .text.*)
    }

    .rodata : AT(ADDR(.rodata) - KERNEL_VIRT_OFFSET) {
        . = ALIGN(8);
        *(.rodata .rodata.*)
    }

    .data : AT(ADDR(.data) - KERNEL_VIRT_OFFSET) {
        . = ALIGN(8);
        *(.data .data.*)
        *(.sdata .sdata.*)
    }

    .bss : AT(ADDR(.bss) - KERNEL_VIRT_OFFSET) {
        . = ALIGN(8);
        __bss_start = .;
        *(.bss .bss.*)
        *(.sbss .sbss.*)
        . = ALIGN(8);
        __bss_end = .;
    }

    /* 4 KiB-aligned page allocator pool & stack inside 64 KiB RAM (0x80000000..0x8000FFF0) */
    . = ALIGN(4096);
    __page_pool_start = .;
    . += 0xA000; /* 10 x 4 KiB pages for Sv39 page tables + U-mode frames */
    __page_pool_end = .;

    . = KERNEL_VIRT_BASE + 0xF000;
    _stack_top = .;
}