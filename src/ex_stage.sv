`timescale 1ns/1ps

module ex_stage (
    input  logic        clk,
    input  logic        rst_n,

    // Pipeline control
    input  logic        stall_ex,
    input  logic        flush_ex,
    output logic        stall_muldiv,

    // Forwarding selects & data from downstream stages
    input  logic [1:0]  forward_a,      // 00: ID/EX, 01: MEM/WB, 10: EX/MEM
    input  logic [1:0]  forward_b,
    input  logic [63:0] ex_mem_fwd_data,
    input  logic [63:0] mem_wb_fwd_data,

    // External Timer Interrupt Input (from CLINT)
    input  logic        mtip_in,

    // Data Page Fault / Misaligned Trap Inputs from MEM stage
    input  logic        mem_trap_taken,
    input  logic [63:0] mem_trap_pc,
    input  logic [63:0] mem_trap_val,
    input  logic [63:0] mem_trap_cause,

    // Inputs from ID/EX pipeline register
    input  logic [63:0] id_ex_pc,
    input  logic [63:0] id_ex_pc_plus4,
    input  logic [63:0] id_ex_rs1_data,
    input  logic [63:0] id_ex_rs2_data,
    input  logic [63:0] id_ex_imm_ext,
    input  logic [4:0]  id_ex_rs1_addr,
    input  logic [4:0]  id_ex_rd_addr,
    input  logic [2:0]  id_ex_funct3,

    // Standard RV64I/M/A control inputs from ID/EX
    input  logic        id_ex_reg_write,
    input  logic        id_ex_mem_read,
    input  logic        id_ex_mem_write,
    input  logic        id_ex_branch,
    input  logic        id_ex_jump,
    input  logic        id_ex_jalr,
    input  logic        id_ex_alu_src_a,
    input  logic        id_ex_alu_src_b,
    input  logic        id_ex_is_word_op,
    input  logic        id_ex_is_muldiv,
    input  logic        id_ex_is_amo,
    input  logic [4:0]  id_ex_amo_op,
    input  logic [1:0]  id_ex_result_src,
    input  logic [3:0]  id_ex_alu_control,

    // Privileged, Zicsr & MMU control inputs from ID/EX
    input  logic        id_ex_csr_en,
    input  logic [11:0] id_ex_csr_addr,
    input  logic        id_ex_is_ecall,
    input  logic        id_ex_is_ebreak,
    input  logic        id_ex_is_mret,
    input  logic        id_ex_is_sret,
    input  logic        id_ex_is_sfence_vma,
    input  logic        id_ex_illegal_instr,
    input  logic        id_ex_if_page_fault,

    // Branch / Jump / Trap redirect outputs to IF stage & Hazard Unit
    output logic        ex_pc_src,
    output logic [63:0] ex_pc_target,

    // Architectural state outputs (for MMU / SoC / Debug)
    output logic [1:0]  priv_mode,
    output logic [63:0] satp_out,
    output logic [63:0] mstatus_out,
    output logic        sfence_vma_out,

    // Registered outputs to MEM stage (EX/MEM pipeline register)
    output logic [63:0] ex_mem_pc,
    output logic [63:0] ex_mem_pc_plus4,
    output logic [63:0] ex_mem_alu_result,
    output logic [63:0] ex_mem_write_data,
    output logic [4:0]  ex_mem_rd_addr,
    output logic [2:0]  ex_mem_funct3,
    output logic        ex_mem_reg_write,
    output logic        ex_mem_mem_read,
    output logic        ex_mem_mem_write,
    output logic [1:0]  ex_mem_result_src,
    output logic        ex_mem_is_amo,
    output logic [4:0]  ex_mem_amo_op,

    input logic         msip_in,
    input logic         seip_in
);
    // Privilege mode encodings
    localparam logic [1:0] PRIV_U = 2'b00;
    localparam logic [1:0] PRIV_S = 2'b01;
    localparam logic [1:0] PRIV_M = 2'b11;

    // RISC-V Exception Cause Codes
    localparam logic [63:0] CAUSE_ILLEGAL_INSTR  = 64'd2;
    localparam logic [63:0] CAUSE_BREAKPOINT     = 64'd3;
    localparam logic [63:0] CAUSE_ECALL_U        = 64'd8;
    localparam logic [63:0] CAUSE_ECALL_S        = 64'd9;
    localparam logic [63:0] CAUSE_ECALL_M        = 64'd11;
    localparam logic [63:0] CAUSE_INST_PAGEFAULT = 64'd12;

    logic [63:0] fwd_rs1, fwd_rs2;
    logic [63:0] alu_a, alu_b, alu_result, ex_result;

    /* verilator lint_off UNUSEDSIGNAL */
    logic [63:0] jalr_sum;
    /* verilator lint_on UNUSEDSIGNAL */

    logic        branch_taken;
    logic        branch_or_jump;
    logic [63:0] branch_target;

    // CSR & Trap signals
    logic [63:0] csr_wdata, csr_rdata;
    logic        csr_illegal;
    logic [63:0] trap_vector, epc_out;
    logic        irq_pending;

    logic        any_illegal;
    logic        sync_exc;
    logic        ex_trap_taken;
    logic        combined_trap_taken;
    logic [63:0] ex_trap_cause;
    logic [63:0] ex_trap_val;
    logic [63:0] active_trap_pc;
    logic [63:0] active_trap_cause;
    logic [63:0] active_trap_val;
    logic        mret_taken;
    logic        sret_taken;

    logic [63:0] muldiv_result;

    logic [63:0] irq_cause;

    // 1. Data Forwarding Multiplexers
    always_comb begin
        case (forward_a)
            2'b00:   fwd_rs1 = id_ex_rs1_data;
            2'b01:   fwd_rs1 = mem_wb_fwd_data;
            2'b10:   fwd_rs1 = ex_mem_fwd_data;
            default: fwd_rs1 = id_ex_rs1_data;
        endcase

        case (forward_b)
            2'b00:   fwd_rs2 = id_ex_rs2_data;
            2'b01:   fwd_rs2 = mem_wb_fwd_data;
            2'b10:   fwd_rs2 = ex_mem_fwd_data;
            default: fwd_rs2 = id_ex_rs2_data;
        endcase
    end

    // 2. ALU & Branch Comparator
    assign alu_a = id_ex_alu_src_a ? id_ex_pc      : fwd_rs1;
    assign alu_b = id_ex_is_amo    ? 64'd0         : id_ex_alu_src_b ? id_ex_imm_ext : fwd_rs2;
    alu main_alu (
        .a           (alu_a),
        .b           (alu_b),
        .alu_control (id_ex_alu_control),
        .is_word_op  (id_ex_is_word_op),
        .result      (alu_result)
    );

    branch_unit br_unit (
        .rs1          (fwd_rs1),
        .rs2          (fwd_rs2),
        .funct3       (id_ex_funct3),
        .branch_taken (branch_taken)
    );

    // 3. Zicsr, MMU & Trap Exception Evaluation
    wire sfence_illegal = id_ex_is_sfence_vma &&
                          ((priv_mode == PRIV_U) || (priv_mode == PRIV_S && mstatus_out[20]));
    wire mret_illegal   = id_ex_is_mret && (priv_mode != PRIV_M);
    wire sret_illegal   = id_ex_is_sret && ((priv_mode == PRIV_U) || (priv_mode == PRIV_S && mstatus_out[22]));

    assign sfence_vma_out = id_ex_is_sfence_vma && !sfence_illegal && !flush_ex && !stall_ex;

    assign csr_wdata   = id_ex_funct3[2] ? {59'd0, id_ex_rs1_addr} : fwd_rs1;
    assign any_illegal = id_ex_illegal_instr || csr_illegal || mret_illegal || sret_illegal || sfence_illegal;
    assign sync_exc    = id_ex_if_page_fault || any_illegal || id_ex_is_ecall || id_ex_is_ebreak;

    // Take interrupt only on valid non-bubble instructions (id_ex_pc != 0)
    assign ex_trap_taken = sync_exc || (irq_pending && (id_ex_pc != 64'd0));

    assign mret_taken    = id_ex_is_mret && !mret_illegal && !mem_trap_taken;
    assign sret_taken    = id_ex_is_sret && !sret_illegal && !mem_trap_taken;

    always_comb begin
        ex_trap_val = 64'd0;
        if (id_ex_if_page_fault) begin
            ex_trap_cause = CAUSE_INST_PAGEFAULT;
            ex_trap_val   = id_ex_pc;
        end else if (any_illegal) begin
            ex_trap_cause = CAUSE_ILLEGAL_INSTR;
        end else if (id_ex_is_ebreak) begin
            ex_trap_cause = CAUSE_BREAKPOINT;
            ex_trap_val   = id_ex_pc;
        end else if (id_ex_is_ecall) begin
            case (priv_mode)
                PRIV_U:  ex_trap_cause = CAUSE_ECALL_U;
                PRIV_S:  ex_trap_cause = CAUSE_ECALL_S;
                default: ex_trap_cause = CAUSE_ECALL_M;
            endcase
        end else begin
            ex_trap_cause = irq_cause;
        end
    end

    // MEM-stage data page faults / alignment faults belong to an older instruction
    assign combined_trap_taken = mem_trap_taken || (ex_trap_taken && !flush_ex && !stall_ex);
    assign active_trap_pc      = mem_trap_taken ? mem_trap_pc    : id_ex_pc;
    assign active_trap_cause   = mem_trap_taken ? mem_trap_cause : ex_trap_cause;
    assign active_trap_val     = mem_trap_taken ? mem_trap_val   : ex_trap_val;

    csr_file u_csr (
        .clk           (clk),
        .rst_n         (rst_n),
        .csr_en        (id_ex_csr_en),
        .csr_op        (id_ex_funct3[1:0]),
        .csr_addr      (id_ex_csr_addr),
        .csr_wdata     (csr_wdata),
        .rs1_uimm      (id_ex_rs1_addr),
        .csr_rdata     (csr_rdata),
        .csr_illegal   (csr_illegal),
        .mtip_in       (mtip_in),
        .msip_in       (msip_in),
        .seip_in       (seip_in),
        .trap_taken    (combined_trap_taken),
        .trap_pc       (active_trap_pc),
        .trap_cause    (active_trap_cause),
        .trap_val      (active_trap_val),
        .mret_taken    (mret_taken && !flush_ex && !stall_ex),
        .sret_taken    (sret_taken && !flush_ex && !stall_ex),
        .priv_mode     (priv_mode),
        .trap_vector   (trap_vector),
        .epc_out       (epc_out),
        .satp_out      (satp_out),
        .mstatus_out   (mstatus_out),
        .irq_pending   (irq_pending),
        .irq_cause     (irq_cause)
    );

    mul_div_unit u_muldiv (
        .clk          (clk),
        .rst_n        (rst_n),
        .start        (id_ex_is_muldiv && !mem_trap_taken && !ex_trap_taken),
        .funct3       (id_ex_funct3),
        .is_word_op   (id_ex_is_word_op),
        .op_a         (fwd_rs1),
        .op_b         (fwd_rs2),
        .stall_ex_req (stall_muldiv),
        .result       (muldiv_result)
    );

    // 4. Next-PC Redirection (Traps & xRET have highest priority)
    assign jalr_sum       = fwd_rs1 + id_ex_imm_ext;
    assign branch_target  = id_ex_jalr ? {jalr_sum[63:1], 1'b0}
                                       : (id_ex_pc + id_ex_imm_ext);
    assign branch_or_jump = id_ex_jump || (id_ex_branch && branch_taken);

    wire ex_trap_or_xret  = ex_trap_taken || mret_taken || sret_taken;

    assign ex_pc_src    = mem_trap_taken || ex_trap_or_xret || branch_or_jump;
    assign ex_pc_target = (mem_trap_taken || ex_trap_taken) ? trap_vector :
                          (mret_taken || sret_taken)        ? epc_out     :
                                                              branch_target;

    // 5. EX Result Selection
    assign ex_result = id_ex_csr_en                ? csr_rdata     :
                       id_ex_is_muldiv             ? muldiv_result :
                       (id_ex_result_src == 2'b11) ? id_ex_imm_ext :
                                                     alu_result;

    // 6. EX/MEM Pipeline Register (suppress side-effects if instruction trapped)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ex_mem_pc         <= 64'd0;
            ex_mem_pc_plus4   <= 64'd0;
            ex_mem_alu_result <= 64'd0;
            ex_mem_write_data <= 64'd0;
            ex_mem_rd_addr    <= 5'd0;
            ex_mem_funct3     <= 3'd0;
            ex_mem_reg_write  <= 1'b0;
            ex_mem_mem_read   <= 1'b0;
            ex_mem_mem_write  <= 1'b0;
            ex_mem_result_src <= 2'b00;
            ex_mem_is_amo     <= 1'b0;
            ex_mem_amo_op     <= 5'd0;
        end else if (!stall_ex) begin
            if (flush_ex) begin
                ex_mem_pc         <= 64'd0;
                ex_mem_pc_plus4   <= 64'd0;
                ex_mem_alu_result <= 64'd0;
                ex_mem_write_data <= 64'd0;
                ex_mem_rd_addr    <= 5'd0;
                ex_mem_funct3     <= 3'd0;
                ex_mem_reg_write  <= 1'b0;
                ex_mem_mem_read   <= 1'b0;
                ex_mem_mem_write  <= 1'b0;
                ex_mem_result_src <= 2'b00;
                ex_mem_is_amo     <= 1'b0;
                ex_mem_amo_op     <= 5'd0;
            end else begin
                ex_mem_pc         <= id_ex_pc;
                ex_mem_pc_plus4   <= id_ex_pc_plus4;
                ex_mem_alu_result <= ex_result;
                ex_mem_write_data <= fwd_rs2;
                ex_mem_rd_addr    <= id_ex_rd_addr;
                ex_mem_funct3     <= id_ex_funct3;
                ex_mem_reg_write  <= id_ex_reg_write && !ex_trap_or_xret;
                ex_mem_mem_read   <= id_ex_mem_read  && !ex_trap_or_xret;
                ex_mem_mem_write  <= id_ex_mem_write && !ex_trap_or_xret;
                ex_mem_result_src <= id_ex_result_src;
                ex_mem_is_amo     <= id_ex_is_amo    && !ex_trap_or_xret;
                ex_mem_amo_op     <= id_ex_amo_op;
            end
        end
    end

endmodule
