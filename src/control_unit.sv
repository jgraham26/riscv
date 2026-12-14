`timescale 1ns/1ps

module control_unit (
    input  logic [6:0]  opcode,
    input  logic [2:0]  funct3,
    input  logic [11:0] funct12,

    output logic        reg_write,
    output logic        mem_read,
    output logic        mem_write,
    output logic        branch,
    output logic        jump,
    output logic        jalr,
    output logic        alu_src_a,      // 0: rs1, 1: PC (for AUIPC)
    output logic        alu_src_b,      // 0: rs2, 1: imm_ext
    output logic        is_word_op,     // 1 for 32-bit *W instructions
    output logic        is_muldiv,      // 1 for RV64M multiply/divide instructions
    output logic        is_amo,         // 1 for RV64A atomic instructions
    output logic [4:0]  amo_op,         // funct5 = funct12[11:7]
    output logic [1:0]  result_src,     // 00: ALU/CSR/MulDiv, 01: Mem/AMO, 10: PC+4, 11: imm_ext (LUI)
    output logic [2:0]  imm_src,        // 000: I, 001: S, 010: B, 011: U, 100: J, 111: 0 (AMO)
    output logic [3:0]  alu_control,
    output logic        csr_en,
    output logic        is_ecall,
    output logic        is_ebreak,
    output logic        is_mret,
    output logic        is_sret,
    output logic        is_sfence_vma,
    output logic        illegal_instr
);
    localparam logic [6:0] OP_LOAD     = 7'b0000011;
    localparam logic [6:0] OP_MISC_MEM = 7'b0001111;
    localparam logic [6:0] OP_IMM      = 7'b0010011;
    localparam logic [6:0] OP_AUIPC    = 7'b0010111;
    localparam logic [6:0] OP_IMM_32   = 7'b0011011;
    localparam logic [6:0] OP_STORE    = 7'b0100011;
    localparam logic [6:0] OP_AMO      = 7'b0101111;
    localparam logic [6:0] OP_REG      = 7'b0110011;
    localparam logic [6:0] OP_LUI      = 7'b0110111;
    localparam logic [6:0] OP_REG_32   = 7'b0111011;
    localparam logic [6:0] OP_BRANCH   = 7'b1100011;
    localparam logic [6:0] OP_JALR     = 7'b1100111;
    localparam logic [6:0] OP_JAL      = 7'b1101111;
    localparam logic [6:0] OP_SYSTEM   = 7'b1110011;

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

    logic [1:0] alu_op;
    wire  [6:0] funct7 = funct12[11:5];

    always_comb begin
        reg_write     = 1'b0;
        mem_read      = 1'b0;
        mem_write     = 1'b0;
        branch        = 1'b0;
        jump          = 1'b0;
        jalr          = 1'b0;
        alu_src_a     = 1'b0;
        alu_src_b     = 1'b0;
        is_word_op    = 1'b0;
        is_muldiv     = 1'b0;
        is_amo        = 1'b0;
        amo_op        = funct12[11:7];
        result_src    = 2'b00;
        imm_src       = 3'b000;
        alu_op        = 2'b00;
        csr_en        = 1'b0;
        is_ecall      = 1'b0;
        is_ebreak     = 1'b0;
        is_mret       = 1'b0;
        is_sret       = 1'b0;
        is_sfence_vma = 1'b0;
        illegal_instr = 1'b0;

        case (opcode)
            OP_LOAD: begin
                reg_write  = 1'b1;
                mem_read   = 1'b1;
                alu_src_b  = 1'b1;
                result_src = 2'b01;
                imm_src    = 3'b000;
                alu_op     = 2'b00;
            end
            OP_STORE: begin
                mem_write  = 1'b1;
                alu_src_b  = 1'b1;
                imm_src    = 3'b001;
                alu_op     = 2'b00;
            end
            OP_AMO: begin
                imm_src = 3'b111; // Outputs 0 from imm_gen so address = rs1 + 0
                if (funct3 == 3'b010 || funct3 == 3'b011) begin
                    case (funct12[11:7])
                        5'b00010: begin // LR.W / LR.D (rs2 must be x0)
                            if (funct12[4:0] == 5'd0) begin
                                reg_write  = 1'b1;
                                mem_read   = 1'b1;
                                alu_src_b  = 1'b1;
                                is_amo     = 1'b1;
                                result_src = 2'b01;
                            end else begin
                                illegal_instr = 1'b1;
                            end
                        end
                        5'b00011, // SC.W / SC.D
                        5'b00001, // AMOSWAP
                        5'b00000, // AMOADD
                        5'b00100, // AMOXOR
                        5'b01100, // AMOAND
                        5'b01000, // AMOOR
                        5'b10000, // AMOMIN
                        5'b10100, // AMOMAX
                        5'b11000, // AMOMINU
                        5'b11100: begin // AMOMAXU
                            reg_write  = 1'b1;
                            mem_read   = (funct12[11:7] != 5'b00011);
                            mem_write  = 1'b1;
                            alu_src_b  = 1'b1;
                            is_amo     = 1'b1;
                            result_src = 2'b01;
                        end
                        default: illegal_instr = 1'b1;
                    endcase
                end else begin
                    illegal_instr = 1'b1;
                end
            end
            OP_IMM: begin
                reg_write  = 1'b1;
                alu_src_b  = 1'b1;
                result_src = 2'b00;
                imm_src    = 3'b000;
                alu_op     = 2'b11;
            end
            OP_IMM_32: begin
                reg_write  = 1'b1;
                alu_src_b  = 1'b1;
                is_word_op = 1'b1;
                result_src = 2'b00;
                imm_src    = 3'b000;
                alu_op     = 2'b11;
            end
            OP_REG: begin
                if (funct7 == 7'b0000001) begin
                    reg_write  = 1'b1;
                    is_muldiv  = 1'b1;
                    result_src = 2'b00;
                end else if ((funct7 == 7'b0000000) ||
                             (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101))) begin
                    reg_write  = 1'b1;
                    result_src = 2'b00;
                    alu_op     = 2'b10;
                end else begin
                    illegal_instr = 1'b1;
                end
            end
            OP_REG_32: begin
                if (funct7 == 7'b0000001 && (funct3 == 3'b000 || funct3[2] == 1'b1)) begin
                    reg_write  = 1'b1;
                    is_word_op = 1'b1;
                    is_muldiv  = 1'b1;
                    result_src = 2'b00;
                end else if ((funct7 == 7'b0000000) ||
                             (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101))) begin
                    reg_write  = 1'b1;
                    is_word_op = 1'b1;
                    result_src = 2'b00;
                    alu_op     = 2'b10;
                end else begin
                    illegal_instr = 1'b1;
                end
            end
            OP_LUI: begin
                reg_write  = 1'b1;
                result_src = 2'b11;
                imm_src    = 3'b011;
            end
            OP_AUIPC: begin
                reg_write  = 1'b1;
                alu_src_a  = 1'b1;
                alu_src_b  = 1'b1;
                result_src = 2'b00;
                imm_src    = 3'b011;
                alu_op     = 2'b00;
            end
            OP_BRANCH: begin
                branch     = 1'b1;
                imm_src    = 3'b010;
                alu_op     = 2'b01;
            end
            OP_JAL: begin
                reg_write  = 1'b1;
                jump       = 1'b1;
                result_src = 2'b10;
                imm_src    = 3'b100;
            end
            OP_JALR: begin
                reg_write  = 1'b1;
                jump       = 1'b1;
                jalr       = 1'b1;
                result_src = 2'b10;
                imm_src    = 3'b000;
            end
            OP_MISC_MEM: begin
                if (funct3 != 3'b000 && funct3 != 3'b001) begin
                    illegal_instr = 1'b1;
                end
            end
            OP_SYSTEM: begin
                if (funct3 == 3'b000) begin
                    if (funct7 == 7'b0001001) begin
                        is_sfence_vma = 1'b1;
                    end else begin
                        case (funct12)
                            12'h000: is_ecall  = 1'b1;
                            12'h001: is_ebreak = 1'b1;
                            12'h102: is_sret   = 1'b1;
                            12'h302: is_mret   = 1'b1;
                            default: illegal_instr = 1'b1;
                        endcase
                    end
                end else if (funct3 == 3'b100) begin
                    illegal_instr = 1'b1;
                end else begin
                    csr_en     = 1'b1;
                    reg_write  = 1'b1;
                    result_src = 2'b00;
                end
            end
            default: begin
                illegal_instr = 1'b1;
            end
        endcase
    end

    // ALU Control Decoder
    always_comb begin
        case (alu_op)
            2'b00: alu_control = ALU_ADD;
            2'b01: alu_control = ALU_SUB;
            2'b10: begin // R-type
                case (funct3)
                    3'b000:  alu_control = funct7[5] ? ALU_SUB : ALU_ADD;
                    3'b001:  alu_control = ALU_SLL;
                    3'b010:  alu_control = ALU_SLT;
                    3'b011:  alu_control = ALU_SLTU;
                    3'b100:  alu_control = ALU_XOR;
                    3'b101:  alu_control = funct7[5] ? ALU_SRA : ALU_SRL;
                    3'b110:  alu_control = ALU_OR;
                    3'b111:  alu_control = ALU_AND;
                    default: alu_control = ALU_ADD;
                endcase
            end
            2'b11: begin // I-type
                case (funct3)
                    3'b000:  alu_control = ALU_ADD;
                    3'b001:  alu_control = ALU_SLL;
                    3'b010:  alu_control = ALU_SLT;
                    3'b011:  alu_control = ALU_SLTU;
                    3'b100:  alu_control = ALU_XOR;
                    3'b101:  alu_control = funct7[5] ? ALU_SRA : ALU_SRL;
                    3'b110:  alu_control = ALU_OR;
                    3'b111:  alu_control = ALU_AND;
                    default: alu_control = ALU_ADD;
                endcase
            end
            default: alu_control = ALU_ADD;
        endcase
    end

endmodule
