`timescale 1ns/1ps

module branch_unit (
    input logic [63:0] rs1,
    input logic [63:0] rs2,
    input logic [2:0] funct3,
    output logic branch_taken
);

    localparam logic [2:0] BR_BEQ  = 3'b000;
    localparam logic [2:0] BR_BNE  = 3'b001;
    localparam logic [2:0] BR_BLT  = 3'b100;
    localparam logic [2:0] BR_BGE  = 3'b101;
    localparam logic [2:0] BR_BLTU = 3'b110;
    localparam logic [2:0] BR_BGEU = 3'b111;

    always_comb begin
        case (funct3)
        BR_BEQ: branch_taken = (rs1 == rs2);
        BR_BNE: branch_taken = (rs1 != rs2);
        BR_BLT: branch_taken = ($signed(rs1) < $signed(rs2));
        BR_BGE: branch_taken = ($signed(rs1) >= $signed(rs2));
        BR_BLTU: branch_taken = (rs1 < rs2);
        BR_BGEU: branch_taken = (rs1 >= rs2);
        default: branch_taken = 1'b0;
        endcase
    end

endmodule
