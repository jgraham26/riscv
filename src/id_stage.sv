`timescale 1ns/1ps

module id_stage (
    input  logic        clk,
    input  logic        rst_n,

    // Pipeline control
    input  logic        stall_id,
    input  logic        flush_id,

    // Inputs from IF/ID pipeline register
    input  logic [63:0] if_id_pc,
    input  logic [63:0] if_id_pc_plus4,
    input  logic [31:0] if_id_instr,
    input  logic        if_id_page_fault,

    // Writeback port from WB stage
    input  logic        wb_reg_write,
    input  logic [4:0]  wb_rd_addr,
    input  logic [63:0] wb_rd_data,

    // Combinational register addresses out to Hazard Unit
    output logic [4:0]  id_rs1_addr,
    output logic [4:0]  id_rs2_addr,

    // Registered outputs to EX stage (ID/EX pipeline register)
    output logic [63:0] id_ex_pc,
    output logic [63:0] id_ex_pc_plus4,
    output logic [63:0] id_ex_rs1_data,
    output logic [63:0] id_ex_rs2_data,
    output logic [63:0] id_ex_imm_ext,
    output logic [4:0]  id_ex_rs1_addr,
    output logic [4:0]  id_ex_rs2_addr,
    output logic [4:0]  id_ex_rd_addr,
    output logic [2:0]  id_ex_funct3,

    // Standard RV64I/M/A control outputs
    output logic        id_ex_reg_write,
    output logic        id_ex_mem_read,
    output logic        id_ex_mem_write,
    output logic        id_ex_branch,
    output logic        id_ex_jump,
    output logic        id_ex_jalr,
    output logic        id_ex_alu_src_a,
    output logic        id_ex_alu_src_b,
    output logic        id_ex_is_word_op,
    output logic        id_ex_is_muldiv,
    output logic        id_ex_is_amo,
    output logic [4:0]  id_ex_amo_op,
    output logic [1:0]  id_ex_result_src,
    output logic [3:0]  id_ex_alu_control,

    // Privileged, Zicsr & MMU control outputs
    output logic        id_ex_csr_en,
    output logic [11:0] id_ex_csr_addr,
    output logic        id_ex_is_ecall,
    output logic        id_ex_is_ebreak,
    output logic        id_ex_is_mret,
    output logic        id_ex_is_sret,
    output logic        id_ex_is_sfence_vma,
    output logic        id_ex_illegal_instr,
    output logic        id_ex_if_page_fault
);
    /* verilator lint_off UNUSEDSIGNAL */
    logic [6:0]  opcode;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [4:0]  rd_addr;
    logic [2:0]  funct3;
    logic [11:0] funct12;

    assign opcode      = if_id_instr[6:0];
    assign rd_addr     = if_id_instr[11:7];
    assign funct3      = if_id_instr[14:12];
    assign id_rs1_addr = if_id_instr[19:15];
    assign id_rs2_addr = if_id_instr[24:20];
    assign funct12     = if_id_instr[31:20];

    // Control signals
    logic        reg_write, mem_read, mem_write, branch, jump, jalr;
    logic        alu_src_a, alu_src_b, is_word_op, is_muldiv, is_amo;
    logic [4:0]  amo_op;
    logic [1:0]  result_src;
    logic [2:0]  imm_src;
    logic [3:0]  alu_control;
    logic        csr_en, is_ecall, is_ebreak, is_mret, is_sret, is_sfence_vma, illegal_instr;

    control_unit cu (
        .opcode        (opcode),
        .funct3        (funct3),
        .funct12       (funct12),
        .reg_write     (reg_write),
        .mem_read      (mem_read),
        .mem_write     (mem_write),
        .branch        (branch),
        .jump          (jump),
        .jalr          (jalr),
        .alu_src_a     (alu_src_a),
        .alu_src_b     (alu_src_b),
        .is_word_op    (is_word_op),
        .is_muldiv     (is_muldiv),
        .is_amo        (is_amo),
        .amo_op        (amo_op),
        .result_src    (result_src),
        .imm_src       (imm_src),
        .alu_control   (alu_control),
        .csr_en        (csr_en),
        .is_ecall      (is_ecall),
        .is_ebreak     (is_ebreak),
        .is_mret       (is_mret),
        .is_sret       (is_sret),
        .is_sfence_vma (is_sfence_vma),
        .illegal_instr (illegal_instr)
    );

    // Register File (with internal WB-to-ID bypass)
    logic [63:0] rs1_data_raw, rs2_data_raw;

    regfile rf (
        .clk          (clk),
        .rst_n        (rst_n),
        .rs1_addr     (id_rs1_addr),
        .rs2_addr     (id_rs2_addr),
        .rs1_data     (rs1_data_raw),
        .rs2_data     (rs2_data_raw),
        .wb_reg_write (wb_reg_write),
        .wb_rd_addr   (wb_rd_addr),
        .wb_rd_data   (wb_rd_data)
    );

    // Immediate Generator (takes instr[31:7])
    logic [63:0] imm_ext;

    imm_gen immgen (
        .instr   (if_id_instr[31:7]),
        .imm_src (imm_src),
        .imm_ext (imm_ext)
    );

    // ID/EX Pipeline Register
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            id_ex_pc            <= 64'd0;
            id_ex_pc_plus4      <= 64'd0;
            id_ex_rs1_data      <= 64'd0;
            id_ex_rs2_data      <= 64'd0;
            id_ex_imm_ext       <= 64'd0;
            id_ex_rs1_addr      <= 5'd0;
            id_ex_rs2_addr      <= 5'd0;
            id_ex_rd_addr       <= 5'd0;
            id_ex_funct3        <= 3'd0;
            id_ex_reg_write     <= 1'b0;
            id_ex_mem_read      <= 1'b0;
            id_ex_mem_write     <= 1'b0;
            id_ex_branch        <= 1'b0;
            id_ex_jump          <= 1'b0;
            id_ex_jalr          <= 1'b0;
            id_ex_alu_src_a     <= 1'b0;
            id_ex_alu_src_b     <= 1'b0;
            id_ex_is_word_op    <= 1'b0;
            id_ex_is_muldiv     <= 1'b0;
            id_ex_is_amo        <= 1'b0;
            id_ex_amo_op        <= 5'd0;
            id_ex_result_src    <= 2'b00;
            id_ex_alu_control   <= 4'd0;
            id_ex_csr_en        <= 1'b0;
            id_ex_csr_addr      <= 12'd0;
            id_ex_is_ecall      <= 1'b0;
            id_ex_is_ebreak     <= 1'b0;
            id_ex_is_mret       <= 1'b0;
            id_ex_is_sret       <= 1'b0;
            id_ex_is_sfence_vma <= 1'b0;
            id_ex_illegal_instr <= 1'b0;
            id_ex_if_page_fault <= 1'b0;
        end else if (!stall_id) begin
            if (flush_id) begin
                id_ex_pc            <= 64'd0;
                id_ex_pc_plus4      <= 64'd0;
                id_ex_rs1_data      <= 64'd0;
                id_ex_rs2_data      <= 64'd0;
                id_ex_imm_ext       <= 64'd0;
                id_ex_rs1_addr      <= 5'd0;
                id_ex_rs2_addr      <= 5'd0;
                id_ex_rd_addr       <= 5'd0;
                id_ex_funct3        <= 3'd0;
                id_ex_reg_write     <= 1'b0;
                id_ex_mem_read      <= 1'b0;
                id_ex_mem_write     <= 1'b0;
                id_ex_branch        <= 1'b0;
                id_ex_jump          <= 1'b0;
                id_ex_jalr          <= 1'b0;
                id_ex_alu_src_a     <= 1'b0;
                id_ex_alu_src_b     <= 1'b0;
                id_ex_is_word_op    <= 1'b0;
                id_ex_is_muldiv     <= 1'b0;
                id_ex_is_amo        <= 1'b0;
                id_ex_amo_op        <= 5'd0;
                id_ex_result_src    <= 2'b00;
                id_ex_alu_control   <= 4'd0;
                id_ex_csr_en        <= 1'b0;
                id_ex_csr_addr      <= 12'd0;
                id_ex_is_ecall      <= 1'b0;
                id_ex_is_ebreak     <= 1'b0;
                id_ex_is_mret       <= 1'b0;
                id_ex_is_sret       <= 1'b0;
                id_ex_is_sfence_vma <= 1'b0;
                id_ex_illegal_instr <= 1'b0;
                id_ex_if_page_fault <= 1'b0;
            end else begin
                id_ex_pc            <= if_id_pc;
                id_ex_pc_plus4      <= if_id_pc_plus4;
                id_ex_rs1_data      <= rs1_data_raw;
                id_ex_rs2_data      <= rs2_data_raw;
                id_ex_imm_ext       <= imm_ext;
                id_ex_rs1_addr      <= id_rs1_addr;
                id_ex_rs2_addr      <= id_rs2_addr;
                id_ex_rd_addr       <= rd_addr;
                id_ex_funct3        <= funct3;
                id_ex_reg_write     <= reg_write     && !if_id_page_fault;
                id_ex_mem_read      <= mem_read      && !if_id_page_fault;
                id_ex_mem_write     <= mem_write     && !if_id_page_fault;
                id_ex_branch        <= branch        && !if_id_page_fault;
                id_ex_jump          <= jump          && !if_id_page_fault;
                id_ex_jalr          <= jalr          && !if_id_page_fault;
                id_ex_alu_src_a     <= alu_src_a;
                id_ex_alu_src_b     <= alu_src_b;
                id_ex_is_word_op    <= is_word_op;
                id_ex_is_muldiv     <= is_muldiv     && !if_id_page_fault;
                id_ex_is_amo        <= is_amo        && !if_id_page_fault;
                id_ex_amo_op        <= amo_op;
                id_ex_result_src    <= result_src;
                id_ex_alu_control   <= alu_control;
                id_ex_csr_en        <= csr_en        && !if_id_page_fault;
                id_ex_csr_addr      <= funct12;
                id_ex_is_ecall      <= is_ecall      && !if_id_page_fault;
                id_ex_is_ebreak     <= is_ebreak     && !if_id_page_fault;
                id_ex_is_mret       <= is_mret       && !if_id_page_fault;
                id_ex_is_sret       <= is_sret       && !if_id_page_fault;
                id_ex_is_sfence_vma <= is_sfence_vma && !if_id_page_fault;
                id_ex_illegal_instr <= illegal_instr && !if_id_page_fault;
                id_ex_if_page_fault <= if_id_page_fault;
            end
        end
    end

endmodule
