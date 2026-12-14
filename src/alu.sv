`timescale 1ns/1ps

module alu (
    input logic [63:0] a,
    input logic [63:0] b,
    input logic [3:0] alu_control,
    input logic is_word_op,
    output logic [63:0] result
);
    localparam logic [3:0] ALU_ADD  = 4'b0000;
    localparam logic [3:0] ALU_SUB  = 4'b0001;
    localparam logic [3:0] ALU_SLL  = 4'b0010;
    localparam logic [3:0] ALU_SLT  = 4'b0011;
    localparam logic [3:0] ALU_SLTU = 4'b0100;
    localparam logic [3:0] ALU_XOR  = 4'b0101;
    localparam logic [3:0] ALU_SRL  = 4'b0110;
    localparam logic [3:0] ALU_SRA  = 4'b0111;
    localparam logic [3:0] ALU_OR   = 4'b1000;
    localparam logic [3:0] ALU_AND  = 4'b1001;

    logic [63:0] res_64;
    logic [31:0] res_32;

    always_comb begin
        case (alu_control)
        ALU_ADD: res_64 = a + b;
        ALU_SUB: res_64 = a - b;
        ALU_SLL: res_64 = a << b[5:0];
        ALU_SLT: res_64 = ($signed(a) < $signed(b)) ? 64'd1 : 64'd0;
        ALU_SLTU: res_64 = (a < b) ? 64'd1 : 64'd0;
        ALU_XOR: res_64 = a ^ b;
        ALU_SRL: res_64 = a >> b[5:0];
        ALU_SRA: res_64 = $unsigned($signed(a) >>> b[5:0]);
        ALU_OR: res_64 = a | b;
        ALU_AND: res_64 = a & b;
        default: res_64 = 64'd0;
        endcase 
    end

    always_comb begin
        case (alu_control)
            ALU_ADD: res_32 = a[31:0] + b[31:0];
            ALU_SUB: res_32 = a[31:0] - b[31:0];
            ALU_SLL: res_32 = a[31:0] << b[4:0];
            ALU_SRL: res_32 = a[31:0] >> b[4:0];
            ALU_SRA: res_32 = $unsigned($signed(a[31:0]) >>> b[4:0]);
            default: res_32 = 32'd0;
        endcase
    end

    assign result = is_word_op ? {{32{res_32[31]}}, res_32} : res_64;

endmodule
