`timescale 1ns/1ps

module hazard_unit (
    // Register addresses from ID stage (for load-use hazard check)
    input  logic [4:0] id_rs1_addr,
    input  logic [4:0] id_rs2_addr,

    // Register addresses & control from ID/EX register
    input  logic [4:0] id_ex_rs1_addr,
    input  logic [4:0] id_ex_rs2_addr,
    input  logic [4:0] id_ex_rd_addr,
    input  logic       id_ex_mem_read,
    input  logic [1:0] id_ex_result_src,

    // Branch / Jump / Trap taken in EX stage
    input  logic       ex_pc_src,

    // Register destination & write enable from EX/MEM register
    input  logic [4:0] ex_mem_rd_addr,
    input  logic       ex_mem_reg_write,

    // Trap taken in MEM stage (data page fault / misaligned access)
    input  logic       mem_trap_taken,

    // Register destination & write enable from MEM/WB register
    input  logic [4:0] mem_wb_rd_addr,
    input  logic       mem_wb_reg_write,

    // MMU, AMO & Multi-cycle EX stalls
    input  logic       stall_mmu,
    input  logic       stall_amo,
    input  logic       stall_muldiv,

    // Forwarding selects to EX stage
    output logic [1:0] forward_a,
    output logic [1:0] forward_b,

    // Pipeline stall and flush controls
    output logic       stall_if,
    output logic       stall_id,
    output logic       stall_ex,
    output logic       stall_mem,
    output logic       flush_if,
    output logic       flush_id,
    output logic       flush_ex
);
    // 1. Data Forwarding Logic (EX/MEM has priority over MEM/WB)
    always_comb begin
        if (ex_mem_reg_write && (ex_mem_rd_addr != 5'd0) && (ex_mem_rd_addr == id_ex_rs1_addr)) begin
            forward_a = 2'b10;
        end else if (mem_wb_reg_write && (mem_wb_rd_addr != 5'd0) && (mem_wb_rd_addr == id_ex_rs1_addr)) begin
            forward_a = 2'b01;
        end else begin
            forward_a = 2'b00;
        end

        if (ex_mem_reg_write && (ex_mem_rd_addr != 5'd0) && (ex_mem_rd_addr == id_ex_rs2_addr)) begin
            forward_b = 2'b10;
        end else if (mem_wb_reg_write && (mem_wb_rd_addr != 5'd0) && (mem_wb_rd_addr == id_ex_rs2_addr)) begin
            forward_b = 2'b01;
        end else begin
            forward_b = 2'b00;
        end
    end

    // 2. Load-Use Hazard Detection
    logic load_use_hazard;
    assign load_use_hazard = (id_ex_mem_read || (id_ex_result_src == 2'b01)) &&
                             (id_ex_rd_addr != 5'd0) &&
                             ((id_ex_rd_addr == id_rs1_addr) || (id_ex_rd_addr == id_rs2_addr));

    // 3. Pipeline Stall & Flush Control
    always_comb begin
        stall_if  = 1'b0;
        stall_id  = 1'b0;
        stall_ex  = 1'b0;
        stall_mem = 1'b0;
        flush_if  = 1'b0;
        flush_id  = 1'b0;
        flush_ex  = 1'b0;

        if (stall_mmu || stall_amo) begin
            // Freeze IF, ID, EX, and MEM during PTW walk or AMO read phase
            stall_if  = 1'b1;
            stall_id  = 1'b1;
            stall_ex  = 1'b1;
            stall_mem = 1'b1;
        end else if (mem_trap_taken) begin
            flush_if  = 1'b1;
            flush_id  = 1'b1;
            flush_ex  = 1'b1;
        end else if (ex_pc_src) begin
            flush_if  = 1'b1;
            flush_id  = 1'b1;
        end else if (stall_muldiv) begin
            // Freeze IF, ID, and EX while multi-cycle division runs; let MEM/WB drain
            stall_if  = 1'b1;
            stall_id  = 1'b1;
            stall_ex  = 1'b1;
        end else if (load_use_hazard) begin
            stall_if  = 1'b1;
            flush_id  = 1'b1;
        end
    end

endmodule
