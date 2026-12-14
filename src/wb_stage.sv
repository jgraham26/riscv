`timescale 1ns/1ps

module wb_stage (
    // Inputs from MEM/WB pipeline register
    input  logic [63:0] mem_wb_pc_plus4,
    input  logic [63:0] mem_wb_alu_result,
    input  logic [63:0] mem_wb_read_data,
    input  logic [4:0]  mem_wb_rd_addr,
    input  logic        mem_wb_reg_write,
    input  logic [1:0]  mem_wb_result_src,

    // Outputs back to ID stage (Register File) & EX stage (Forwarding)
    output logic        wb_reg_write,
    output logic [4:0]  wb_rd_addr,
    output logic [63:0] wb_rd_data
);

    assign wb_reg_write = mem_wb_reg_write;
    assign wb_rd_addr   = mem_wb_rd_addr;

    always_comb begin
        case (mem_wb_result_src)
            2'b00:   wb_rd_data = mem_wb_alu_result; // ALU operations
            2'b01:   wb_rd_data = mem_wb_read_data;  // Load instructions
            2'b10:   wb_rd_data = mem_wb_pc_plus4;   // JAL / JALR return address
            2'b11:   wb_rd_data = mem_wb_alu_result; // LUI (passed via alu_result in EX)
            default: wb_rd_data = 64'd0;
        endcase
    end

endmodule
