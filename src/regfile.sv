`timescale 1ns/1ps

module regfile (
    input logic clk,
    input logic rst_n,

    input logic [4:0] rs1_addr,
    input logic [4:0] rs2_addr,
    output logic [63:0] rs1_data,
    output logic [63:0] rs2_data,

    input logic wb_reg_write,
    input logic [4:0] wb_rd_addr,
    input logic [63:0] wb_rd_data
);
    logic [63:0] regs [1:31]; // 31 general-purpose registers (x1-x31), x0 is hardwired to 0

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (int i = 1; i < 32; i++) begin
                regs[i] <= 64'd0;
            end
        end else if (wb_reg_write && (wb_rd_addr != 5'd0)) begin
            regs[wb_rd_addr] <= wb_rd_data;
        end
    end

    always_comb begin
        if (rs1_addr == 5'd0) begin
            rs1_data = 64'd0;
        end else if (wb_reg_write && (wb_rd_addr == rs1_addr)) begin
            rs1_data = wb_rd_data;
        end else begin
            rs1_data = regs[rs1_addr];
        end

        if (rs2_addr == 5'd0) begin
            rs2_data = 64'd0;
        end else if (wb_reg_write && (wb_rd_addr == rs2_addr)) begin
            rs2_data = wb_rd_data;
        end else begin
            rs2_data = regs[rs2_addr];
        end
    end

endmodule
