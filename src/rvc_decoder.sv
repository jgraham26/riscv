`timescale 1ns/1ps

module rvc_decoder (
    input  logic [31:0] raw_instr,
    output logic [31:0] expanded_instr,
    output logic        is_compressed
);
    wire [15:0] c = raw_instr[15:0];
    assign is_compressed = (c[1:0] != 2'b11);

    // Compressed register mapping: 3-bit [2:0] -> x8..x15
    wire [4:0] rs1_p = {2'b01, c[9:7]};
    wire [4:0] rs2_p = {2'b01, c[4:2]};
    wire [4:0] rd_p  = {2'b01, c[4:2]};

    // Full 5-bit register fields
    wire [4:0] rd_full  = c[11:7];
    wire [4:0] rs1_full = c[11:7];
    wire [4:0] rs2_full = c[6:2];

    // Standard RV64I Opcodes
    localparam logic [6:0] OP_LOAD   = 7'b0000011;
    localparam logic [6:0] OP_IMM    = 7'b0010011;
    localparam logic [6:0] OP_IMM_32 = 7'b0011011;
    localparam logic [6:0] OP_STORE  = 7'b0100011;
    localparam logic [6:0] OP_REG    = 7'b0110011;
    localparam logic [6:0] OP_LUI    = 7'b0110111;
    localparam logic [6:0] OP_REG_32 = 7'b0111011;
    localparam logic [6:0] OP_BRANCH = 7'b1100011;
    localparam logic [6:0] OP_JALR   = 7'b1100111;
    localparam logic [6:0] OP_JAL    = 7'b1101111;
    localparam logic [31:0] ILLEGAL  = 32'h0000_007F; // Non-zero invalid opcode triggers illegal_instr

    // Helper Immediates
    // CI / CB / CJ immediates
    wire [11:0] ci_imm6      = {{7{c[12]}}, c[6:2]};
    wire [5:0]  ci_shamt6    = {c[12], c[6:2]};
    wire [11:0] addi4spn_imm = {2'b00, c[10:7], c[12:11], c[5], c[6], 2'b00};
    wire [11:0] lw_sw_imm    = {5'd0, c[5], c[12:10], c[6], 2'b00};
    wire [11:0] ld_sd_imm    = {4'd0, c[6:5], c[12:10], 3'b000};
    wire [11:0] lwsp_imm     = {4'd0, c[3:2], c[12], c[6:4], 2'b00};
    wire [11:0] ldsp_imm     = {3'd0, c[4:2], c[12], c[6:5], 3'b000};
    wire [11:0] swsp_imm     = {4'd0, c[8:7], c[12:9], 2'b00};
    wire [11:0] sdsp_imm     = {3'd0, c[9:7], c[12:10], 3'b000};
    wire [11:0] addi16sp_imm = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'd0};
    wire [19:0] lui_imm20    = {{15{c[12]}}, c[6:2]};

    // CB branch offset[12:1]: imm[8|4:3|7:6|2:1|5]
    wire [12:1] cb_off = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3]};
    // CJ jump offset[20:1]: imm[11|4|9:8|10|6|7|3:1|5]
    wire [20:1] cj_off = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11], c[5:3]};

    always_comb begin
        if (!is_compressed) begin
            expanded_instr = raw_instr;
        end else begin
            expanded_instr = ILLEGAL;
            case (c[1:0])
                // =============================================================
                // QUADRANT 0 (00)
                // =============================================================
                2'b00: begin
                    case (c[15:13])
                        3'b000: begin // C.ADDI4SPN -> addi rd', x2, nzuimm
                            if (addi4spn_imm != 12'd0)
                                expanded_instr = {addi4spn_imm, 5'd2, 3'b000, rd_p, OP_IMM};
                        end
                        3'b010: // C.LW -> lw rd', offset(rs1')
                            expanded_instr = {lw_sw_imm, rs1_p, 3'b010, rd_p, OP_LOAD};
                        3'b011: // C.LD -> ld rd', offset(rs1')
                            expanded_instr = {ld_sd_imm, rs1_p, 3'b011, rd_p, OP_LOAD};
                        3'b110: // C.SW -> sw rs2', offset(rs1')
                            expanded_instr = {lw_sw_imm[11:5], rs2_p, rs1_p, 3'b010, lw_sw_imm[4:0], OP_STORE};
                        3'b111: // C.SD -> sd rs2', offset(rs1')
                            expanded_instr = {ld_sd_imm[11:5], rs2_p, rs1_p, 3'b011, ld_sd_imm[4:0], OP_STORE};
                        default: expanded_instr = ILLEGAL;
                    endcase
                end

                // =============================================================
                // QUADRANT 1 (01)
                // =============================================================
                2'b01: begin
                    case (c[15:13])
                        3'b000: // C.NOP / C.ADDI -> addi rd, rd, nzimm
                            expanded_instr = {ci_imm6, rd_full, 3'b000, rd_full, OP_IMM};
                        3'b001: begin // C.ADDIW -> addiw rd, rd, imm (rd != 0)
                            if (rd_full != 5'd0)
                                expanded_instr = {ci_imm6, rd_full, 3'b000, rd_full, OP_IMM_32};
                        end
                        3'b010: // C.LI -> addi rd, x0, imm
                            expanded_instr = {ci_imm6, 5'd0, 3'b000, rd_full, OP_IMM};
                        3'b011: begin
                            if (rd_full == 5'd2) begin // C.ADDI16SP -> addi x2, x2, nzimm
                                if (addi16sp_imm != 12'd0)
                                    expanded_instr = {addi16sp_imm, 5'd2, 3'b000, 5'd2, OP_IMM};
                            end else if (rd_full != 5'd0) begin // C.LUI -> lui rd, nzimm
                                if (lui_imm20 != 20'd0)
                                    expanded_instr = {lui_imm20, rd_full, OP_LUI};
                            end
                        end
                        3'b100: begin
                            case (c[11:10])
                                2'b00: // C.SRLI -> srli rd', rd', shamt
                                    expanded_instr = {6'b000000, ci_shamt6, rs1_p, 3'b101, rs1_p, OP_IMM};
                                2'b01: // C.SRAI -> srai rd', rd', shamt
                                    expanded_instr = {6'b010000, ci_shamt6, rs1_p, 3'b101, rs1_p, OP_IMM};
                                2'b10: // C.ANDI -> andi rd', rd', imm
                                    expanded_instr = {ci_imm6, rs1_p, 3'b111, rs1_p, OP_IMM};
                                2'b11: begin
                                    if (!c[12]) begin
                                        case (c[6:5])
                                            2'b00: expanded_instr = {7'b0100000, rs2_p, rs1_p, 3'b000, rs1_p, OP_REG}; // C.SUB
                                            2'b01: expanded_instr = {7'b0000000, rs2_p, rs1_p, 3'b100, rs1_p, OP_REG}; // C.XOR
                                            2'b10: expanded_instr = {7'b0000000, rs2_p, rs1_p, 3'b110, rs1_p, OP_REG}; // C.OR
                                            2'b11: expanded_instr = {7'b0000000, rs2_p, rs1_p, 3'b111, rs1_p, OP_REG}; // C.AND
                                        endcase
                                    end else begin
                                        case (c[6:5])
                                            2'b00: expanded_instr = {7'b0100000, rs2_p, rs1_p, 3'b000, rs1_p, OP_REG_32}; // C.SUBW
                                            2'b01: expanded_instr = {7'b0000000, rs2_p, rs1_p, 3'b000, rs1_p, OP_REG_32}; // C.ADDW
                                            default: expanded_instr = ILLEGAL;
                                        endcase
                                    end
                                end
                            endcase
                        end
                        3'b101: // C.J -> jal x0, offset
                            expanded_instr = {cj_off[20], cj_off[10:1], cj_off[11], cj_off[19:12], 5'd0, OP_JAL};
                        3'b110: // C.BEQZ -> beq rs1', x0, offset
                            expanded_instr = {cb_off[12], cb_off[10:5], 5'd0, rs1_p, 3'b000, cb_off[4:1], cb_off[11], OP_BRANCH};
                        3'b111: // C.BNEZ -> bne rs1', x0, offset
                            expanded_instr = {cb_off[12], cb_off[10:5], 5'd0, rs1_p, 3'b001, cb_off[4:1], cb_off[11], OP_BRANCH};
                        default: expanded_instr = ILLEGAL;
                    endcase
                end

                // =============================================================
                // QUADRANT 2 (10)
                // =============================================================
                2'b10: begin
                    case (c[15:13])
                        3'b000: // C.SLLI -> slli rd, rd, shamt
                            expanded_instr = {6'b000000, ci_shamt6, rd_full, 3'b001, rd_full, OP_IMM};
                        3'b010: begin // C.LWSP -> lw rd, offset(x2) (rd != 0)
                            if (rd_full != 5'd0)
                                expanded_instr = {lwsp_imm, 5'd2, 3'b010, rd_full, OP_LOAD};
                        end
                        3'b011: begin // C.LDSP -> ld rd, offset(x2) (rd != 0)
                            if (rd_full != 5'd0)
                                expanded_instr = {ldsp_imm, 5'd2, 3'b011, rd_full, OP_LOAD};
                        end
                        3'b100: begin
                            if (!c[12]) begin
                                if (rs2_full == 5'd0) begin // C.JR -> jalr x0, 0(rs1) (rs1 != 0)
                                    if (rs1_full != 5'd0)
                                        expanded_instr = {12'd0, rs1_full, 3'b000, 5'd0, OP_JALR};
                                end else begin // C.MV -> add rd, x0, rs2
                                    expanded_instr = {7'b0000000, rs2_full, 5'd0, 3'b000, rd_full, OP_REG};
                                end
                            end else begin
                                if (rs1_full == 5'd0 && rs2_full == 5'd0) begin // C.EBREAK
                                    expanded_instr = 32'h0010_0073;
                                end else if (rs2_full == 5'd0) begin // C.JALR -> jalr x1, 0(rs1)
                                    expanded_instr = {12'd0, rs1_full, 3'b000, 5'd1, OP_JALR};
                                end else begin // C.ADD -> add rd, rd, rs2
                                    expanded_instr = {7'b0000000, rs2_full, rd_full, 3'b000, rd_full, OP_REG};
                                end
                            end
                        end
                        3'b110: // C.SWSP -> sw rs2, offset(x2)
                            expanded_instr = {swsp_imm[11:5], rs2_full, 5'd2, 3'b010, swsp_imm[4:0], OP_STORE};
                        3'b111: // C.SDSP -> sd rs2, offset(x2)
                            expanded_instr = {sdsp_imm[11:5], rs2_full, 5'd2, 3'b011, sdsp_imm[4:0], OP_STORE};
                        default: expanded_instr = ILLEGAL;
                    endcase
                end

                default: expanded_instr = raw_instr;
            endcase
        end
    end

endmodule
