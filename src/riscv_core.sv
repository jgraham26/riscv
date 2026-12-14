`timescale 1ns/1ps

module riscv_core #(
    parameter logic [63:0] RESET_PC = 64'h0000_0000_8000_0000
) (
    input  logic        clk,
    input  logic        rst_n,

    // External Timer Interrupt (from CLINT)
    input  logic        mtip_in,

    // Architectural State Outputs (for Debug)
    output logic [1:0]  priv_mode,
    output logic [63:0] satp_out,

    // Physical Instruction Memory Interface
    output logic [63:0] imem_addr,
    input  logic [31:0] imem_rdata,

    // Physical Data Memory / SoC Bus Interface (shared with PTW)
    output logic [63:0] dmem_addr,
    output logic [63:0] dmem_wdata,
    output logic [7:0]  dmem_wstrb,
    output logic        dmem_we,
    output logic        dmem_re,
    input  logic [63:0] dmem_rdata,

    input logic         msip_in,
    input logic         seip_in
);
    // Hazard & Control Wires
    logic        stall_if, stall_id, stall_ex, stall_mem;
    logic        flush_if, flush_id, flush_ex;
    logic [1:0]  forward_a, forward_b;
    logic        ex_pc_src;
    logic [63:0] ex_pc_target;
    logic        stall_muldiv;
    logic        stall_amo;

    // MMU Wires
    logic        stall_mmu;
    logic [63:0] if_vaddr, if_paddr;
    logic        if_page_fault;
    logic        dmem_re_raw, dmem_we_raw;
    logic [63:0] dmem_vaddr;
    /* verilator lint_off UNUSEDSIGNAL */
    logic [63:0] dmem_paddr;
    /* verilator lint_on UNUSEDSIGNAL */
    logic        dmem_page_fault;
    logic        ptw_mem_re;
    logic [63:0] ptw_mem_addr;
    logic [63:0] core_dmem_addr, core_dmem_wdata;
    logic [7:0]  core_dmem_wstrb;
    logic        core_dmem_we, core_dmem_re;

    // IF/ID Wires
    logic [63:0] if_id_pc, if_id_pc_plus4;
    logic [31:0] if_id_instr;
    logic        if_id_page_fault;

    // ID/EX Wires
    logic [4:0]  id_rs1_addr, id_rs2_addr;
    logic [63:0] id_ex_pc, id_ex_pc_plus4, id_ex_rs1_data, id_ex_rs2_data, id_ex_imm_ext;
    logic [4:0]  id_ex_rs1_addr, id_ex_rs2_addr, id_ex_rd_addr;
    logic [2:0]  id_ex_funct3;
    logic        id_ex_reg_write, id_ex_mem_read, id_ex_mem_write;
    logic        id_ex_branch, id_ex_jump, id_ex_jalr;
    logic        id_ex_alu_src_a, id_ex_alu_src_b, id_ex_is_word_op, id_ex_is_muldiv;
    logic        id_ex_is_amo;
    logic [4:0]  id_ex_amo_op;
    logic [1:0]  id_ex_result_src;
    logic [3:0]  id_ex_alu_control;
    logic        id_ex_csr_en;
    logic [11:0] id_ex_csr_addr;
    logic        id_ex_is_ecall, id_ex_is_ebreak, id_ex_is_mret, id_ex_is_sret;
    logic        id_ex_is_sfence_vma, id_ex_illegal_instr, id_ex_if_page_fault;

    // EX/MEM Wires
    logic [63:0] ex_mem_pc, ex_mem_pc_plus4, ex_mem_alu_result, ex_mem_write_data, ex_mem_fwd_data;
    logic [4:0]  ex_mem_rd_addr;
    logic [2:0]  ex_mem_funct3;
    logic        ex_mem_reg_write, ex_mem_mem_read, ex_mem_mem_write;
    logic [1:0]  ex_mem_result_src;
    logic        ex_mem_is_amo;
    logic [4:0]  ex_mem_amo_op;
    logic [63:0] mstatus_out;
    logic        sfence_vma_out;

    // MEM Trap Wires
    logic        mem_trap_taken;
    logic [63:0] mem_trap_pc, mem_trap_val, mem_trap_cause;

    // MEM/WB & WB Wires
    logic [63:0] mem_wb_pc_plus4, mem_wb_alu_result, mem_wb_read_data;
    logic [4:0]  mem_wb_rd_addr;
    logic        mem_wb_reg_write;
    logic [1:0]  mem_wb_result_src;

    logic        wb_reg_write;
    logic [4:0]  wb_rd_addr;
    logic [63:0] wb_rd_data;

    // Share physical data bus between MEM stage and MMU Page Table Walker
    assign dmem_addr  = ptw_mem_re ? ptw_mem_addr : core_dmem_addr;
    assign dmem_re    = ptw_mem_re ? 1'b1         : core_dmem_re;
    assign dmem_we    = ptw_mem_re ? 1'b0         : core_dmem_we;
    assign dmem_wdata = core_dmem_wdata;
    assign dmem_wstrb = ptw_mem_re ? 8'd0         : core_dmem_wstrb;

    sv39_mmu #(.TLB_ENTRIES(16)) u_mmu (
        .clk             (clk),
        .rst_n           (rst_n),
        .priv_mode       (priv_mode),
        .satp            (satp_out),
        .mstatus         (mstatus_out),
        .sfence_vma      (sfence_vma_out),
        .if_vaddr        (if_vaddr),
        .if_paddr        (if_paddr),
        .if_page_fault   (if_page_fault),
        .dmem_re_in      (dmem_re_raw),
        .dmem_we_in      (dmem_we_raw),
        .dmem_vaddr      (dmem_vaddr),
        .dmem_paddr      (dmem_paddr),
        .dmem_page_fault (dmem_page_fault),
        .stall_mmu       (stall_mmu),
        .ptw_mem_re      (ptw_mem_re),
        .ptw_mem_addr    (ptw_mem_addr),
        .ptw_mem_rdata   (dmem_rdata)
    );

    if_stage #(.RESET_PC(RESET_PC)) u_if (
        .clk              (clk),
        .rst_n            (rst_n),
        .stall_if         (stall_if),
        .flush_if         (flush_if),
        .pc_src           (ex_pc_src),
        .pc_target        (ex_pc_target),
        .if_vaddr         (if_vaddr),
        .if_paddr         (if_paddr),
        .if_page_fault    (if_page_fault),
        .imem_addr        (imem_addr),
        .imem_rdata       (imem_rdata),
        .if_id_pc         (if_id_pc),
        .if_id_pc_plus4   (if_id_pc_plus4),
        .if_id_instr      (if_id_instr),
        .if_id_page_fault (if_id_page_fault)
    );

    id_stage u_id (
        .clk                 (clk),
        .rst_n               (rst_n),
        .stall_id            (stall_id),
        .flush_id            (flush_id),
        .if_id_pc            (if_id_pc),
        .if_id_pc_plus4      (if_id_pc_plus4),
        .if_id_instr         (if_id_instr),
        .if_id_page_fault    (if_id_page_fault),
        .wb_reg_write        (wb_reg_write),
        .wb_rd_addr          (wb_rd_addr),
        .wb_rd_data          (wb_rd_data),
        .id_rs1_addr         (id_rs1_addr),
        .id_rs2_addr         (id_rs2_addr),
        .id_ex_pc            (id_ex_pc),
        .id_ex_pc_plus4      (id_ex_pc_plus4),
        .id_ex_rs1_data      (id_ex_rs1_data),
        .id_ex_rs2_data      (id_ex_rs2_data),
        .id_ex_imm_ext       (id_ex_imm_ext),
        .id_ex_rs1_addr      (id_ex_rs1_addr),
        .id_ex_rs2_addr      (id_ex_rs2_addr),
        .id_ex_rd_addr       (id_ex_rd_addr),
        .id_ex_funct3        (id_ex_funct3),
        .id_ex_reg_write     (id_ex_reg_write),
        .id_ex_mem_read      (id_ex_mem_read),
        .id_ex_mem_write     (id_ex_mem_write),
        .id_ex_branch        (id_ex_branch),
        .id_ex_jump          (id_ex_jump),
        .id_ex_jalr          (id_ex_jalr),
        .id_ex_alu_src_a     (id_ex_alu_src_a),
        .id_ex_alu_src_b     (id_ex_alu_src_b),
        .id_ex_is_word_op    (id_ex_is_word_op),
        .id_ex_is_muldiv     (id_ex_is_muldiv),
        .id_ex_is_amo        (id_ex_is_amo),
        .id_ex_amo_op        (id_ex_amo_op),
        .id_ex_result_src    (id_ex_result_src),
        .id_ex_alu_control   (id_ex_alu_control),
        .id_ex_csr_en        (id_ex_csr_en),
        .id_ex_csr_addr      (id_ex_csr_addr),
        .id_ex_is_ecall      (id_ex_is_ecall),
        .id_ex_is_ebreak     (id_ex_is_ebreak),
        .id_ex_is_mret       (id_ex_is_mret),
        .id_ex_is_sret       (id_ex_is_sret),
        .id_ex_is_sfence_vma (id_ex_is_sfence_vma),
        .id_ex_illegal_instr (id_ex_illegal_instr),
        .id_ex_if_page_fault (id_ex_if_page_fault)
    );

    ex_stage u_ex (
        .clk                 (clk),
        .rst_n               (rst_n),
        .stall_ex            (stall_ex),
        .flush_ex            (flush_ex),
        .stall_muldiv        (stall_muldiv),
        .forward_a           (forward_a),
        .forward_b           (forward_b),
        .ex_mem_fwd_data     (ex_mem_fwd_data),
        .mem_wb_fwd_data     (wb_rd_data),
        .mtip_in             (mtip_in),
        .mem_trap_taken      (mem_trap_taken),
        .mem_trap_pc         (mem_trap_pc),
        .mem_trap_val        (mem_trap_val),
        .mem_trap_cause      (mem_trap_cause),
        .id_ex_pc            (id_ex_pc),
        .id_ex_pc_plus4      (id_ex_pc_plus4),
        .id_ex_rs1_data      (id_ex_rs1_data),
        .id_ex_rs2_data      (id_ex_rs2_data),
        .id_ex_imm_ext       (id_ex_imm_ext),
        .id_ex_rs1_addr      (id_ex_rs1_addr),
        .id_ex_rd_addr       (id_ex_rd_addr),
        .id_ex_funct3        (id_ex_funct3),
        .id_ex_reg_write     (id_ex_reg_write),
        .id_ex_mem_read      (id_ex_mem_read),
        .id_ex_mem_write     (id_ex_mem_write),
        .id_ex_branch        (id_ex_branch),
        .id_ex_jump          (id_ex_jump),
        .id_ex_jalr          (id_ex_jalr),
        .id_ex_alu_src_a     (id_ex_alu_src_a),
        .id_ex_alu_src_b     (id_ex_alu_src_b),
        .id_ex_is_word_op    (id_ex_is_word_op),
        .id_ex_is_muldiv     (id_ex_is_muldiv),
        .id_ex_is_amo        (id_ex_is_amo),
        .id_ex_amo_op        (id_ex_amo_op),
        .id_ex_result_src    (id_ex_result_src),
        .id_ex_alu_control   (id_ex_alu_control),
        .id_ex_csr_en        (id_ex_csr_en),
        .id_ex_csr_addr      (id_ex_csr_addr),
        .id_ex_is_ecall      (id_ex_is_ecall),
        .id_ex_is_ebreak     (id_ex_is_ebreak),
        .id_ex_is_mret       (id_ex_is_mret),
        .id_ex_is_sret       (id_ex_is_sret),
        .id_ex_is_sfence_vma (id_ex_is_sfence_vma),
        .id_ex_illegal_instr (id_ex_illegal_instr),
        .id_ex_if_page_fault (id_ex_if_page_fault),
        .ex_pc_src           (ex_pc_src),
        .ex_pc_target        (ex_pc_target),
        .priv_mode           (priv_mode),
        .satp_out            (satp_out),
        .mstatus_out         (mstatus_out),
        .sfence_vma_out      (sfence_vma_out),
        .ex_mem_pc           (ex_mem_pc),
        .ex_mem_pc_plus4     (ex_mem_pc_plus4),
        .ex_mem_alu_result   (ex_mem_alu_result),
        .ex_mem_write_data   (ex_mem_write_data),
        .ex_mem_rd_addr      (ex_mem_rd_addr),
        .ex_mem_funct3       (ex_mem_funct3),
        .ex_mem_reg_write    (ex_mem_reg_write),
        .ex_mem_mem_read     (ex_mem_mem_read),
        .ex_mem_mem_write    (ex_mem_mem_write),
        .ex_mem_result_src   (ex_mem_result_src),
        .ex_mem_is_amo       (ex_mem_is_amo),
        .ex_mem_amo_op       (ex_mem_amo_op),
        .msip_in             (msip_in),
        .seip_in             (seip_in)
    );

    mem_stage u_mem (
        .clk               (clk),
        .rst_n             (rst_n),
        .stall_mem         (stall_mem),
        .stall_mmu         (stall_mmu),
        .flush_mem         (1'b0),
        .stall_amo         (stall_amo),
        .ex_mem_pc         (ex_mem_pc),
        .ex_mem_pc_plus4   (ex_mem_pc_plus4),
        .ex_mem_alu_result (ex_mem_alu_result),
        .ex_mem_write_data (ex_mem_write_data),
        .ex_mem_rd_addr    (ex_mem_rd_addr),
        .ex_mem_funct3     (ex_mem_funct3),
        .ex_mem_reg_write  (ex_mem_reg_write),
        .ex_mem_mem_read   (ex_mem_mem_read),
        .ex_mem_mem_write  (ex_mem_mem_write),
        .ex_mem_result_src (ex_mem_result_src),
        .ex_mem_is_amo     (ex_mem_is_amo),
        .ex_mem_amo_op     (ex_mem_amo_op),
        .dmem_re_raw       (dmem_re_raw),
        .dmem_we_raw       (dmem_we_raw),
        .dmem_vaddr        (dmem_vaddr),
        .dmem_paddr        (dmem_paddr[63:3]),
        .dmem_page_fault   (dmem_page_fault),
        .mem_trap_taken    (mem_trap_taken),
        .mem_trap_pc       (mem_trap_pc),
        .mem_trap_val      (mem_trap_val),
        .mem_trap_cause    (mem_trap_cause),
        .dmem_addr         (core_dmem_addr),
        .dmem_wdata        (core_dmem_wdata),
        .dmem_wstrb        (core_dmem_wstrb),
        .dmem_we           (core_dmem_we),
        .dmem_re           (core_dmem_re),
        .dmem_rdata        (dmem_rdata),
        .ex_mem_fwd_data   (ex_mem_fwd_data),
        .mem_wb_pc_plus4   (mem_wb_pc_plus4),
        .mem_wb_alu_result (mem_wb_alu_result),
        .mem_wb_read_data  (mem_wb_read_data),
        .mem_wb_rd_addr    (mem_wb_rd_addr),
        .mem_wb_reg_write  (mem_wb_reg_write),
        .mem_wb_result_src (mem_wb_result_src)
    );

    wb_stage u_wb (
        .mem_wb_pc_plus4   (mem_wb_pc_plus4),
        .mem_wb_alu_result (mem_wb_alu_result),
        .mem_wb_read_data  (mem_wb_read_data),
        .mem_wb_rd_addr    (mem_wb_rd_addr),
        .mem_wb_reg_write  (mem_wb_reg_write),
        .mem_wb_result_src (mem_wb_result_src),
        .wb_reg_write      (wb_reg_write),
        .wb_rd_addr        (wb_rd_addr),
        .wb_rd_data        (wb_rd_data)
    );

    hazard_unit u_hazard (
        .id_rs1_addr      (id_rs1_addr),
        .id_rs2_addr      (id_rs2_addr),
        .id_ex_rs1_addr   (id_ex_rs1_addr),
        .id_ex_rs2_addr   (id_ex_rs2_addr),
        .id_ex_rd_addr    (id_ex_rd_addr),
        .id_ex_mem_read   (id_ex_mem_read),
        .id_ex_result_src (id_ex_result_src),
        .ex_pc_src        (ex_pc_src),
        .ex_mem_rd_addr   (ex_mem_rd_addr),
        .ex_mem_reg_write (ex_mem_reg_write),
        .mem_trap_taken   (mem_trap_taken),
        .mem_wb_rd_addr   (mem_wb_rd_addr),
        .mem_wb_reg_write (mem_wb_reg_write),
        .stall_mmu        (stall_mmu),
        .stall_amo        (stall_amo),
        .stall_muldiv     (stall_muldiv),
        .forward_a        (forward_a),
        .forward_b        (forward_b),
        .stall_if         (stall_if),
        .stall_id         (stall_id),
        .stall_ex         (stall_ex),
        .stall_mem        (stall_mem),
        .flush_if         (flush_if),
        .flush_id         (flush_id),
        .flush_ex         (flush_ex)
    );

endmodule
