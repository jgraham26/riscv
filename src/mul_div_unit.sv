`timescale 1ns/1ps

module mul_div_unit (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        start,        // High when valid RV64M instruction is in EX (and not flushed)
    input  logic [2:0]  funct3,       // 000..011 = MUL*, 100..111 = DIV*/REM*
    input  logic        is_word_op,   // 1 for MULW, DIVW, DIVUW, REMW, REMUW
    input  logic [63:0] op_a,
    input  logic [63:0] op_b,

    output logic        stall_ex_req, // Freezes IF/ID/EX while iterative division runs
    output logic [63:0] result
);
    localparam logic [2:0] M_MUL    = 3'b000;
    localparam logic [2:0] M_MULH   = 3'b001;
    localparam logic [2:0] M_MULHSU = 3'b010;
    localparam logic [2:0] M_DIV    = 3'b100;
    localparam logic [2:0] M_REM    = 3'b110;
    localparam logic [2:0] M_REMU   = 3'b111;

    wire is_div_op = funct3[2];

    // =========================================================================
    // 1. Single-Cycle Combinational Multiplier (65x65 signed -> 130-bit)
    // =========================================================================
    logic signed [64:0] mul_a_ext;
    logic signed [64:0] mul_b_ext;
    /* verilator lint_off UNUSEDSIGNAL */
    logic signed [129:0] mul_prod;
    /* verilator lint_on UNUSEDSIGNAL */
    logic [63:0] mul_res;

    always_comb begin
        case (funct3)
            M_MUL,
            M_MULH: begin
                mul_a_ext = {op_a[63], op_a};
                mul_b_ext = {op_b[63], op_b};
            end
            M_MULHSU: begin
                mul_a_ext = {op_a[63], op_a};
                mul_b_ext = {1'b0, op_b};
            end
            default: begin // M_MULHU
                mul_a_ext = {1'b0, op_a};
                mul_b_ext = {1'b0, op_b};
            end
        endcase

        mul_prod = 130'(mul_a_ext) * 130'(mul_b_ext);

        if (is_word_op) begin
            mul_res = {{32{mul_prod[31]}}, mul_prod[31:0]};
        end else if (funct3 == M_MUL) begin
            mul_res = mul_prod[63:0];
        end else begin
            mul_res = mul_prod[127:64];
        end
    end

    // =========================================================================
    // 2. Multi-Cycle Restoring Divider (64-bit / 32-bit)
    // =========================================================================
    typedef enum logic [1:0] {
        DIV_IDLE = 2'b00,
        DIV_RUN  = 2'b01,
        DIV_DONE = 2'b10
    } div_state_t;

    div_state_t  div_state;
    logic [6:0]  bit_cnt;
    logic [63:0] dividend_mag;
    logic [63:0] divisor_mag;
    logic [63:0] quotient_reg;
    logic [63:0] rem_reg;
    logic        quot_neg;
    logic        rem_neg;
    logic        special_case;
    logic [63:0] special_res;

    wire is_signed_div = (funct3 == M_DIV) || (funct3 == M_REM);
    wire is_rem_op     = (funct3 == M_REM) || (funct3 == M_REMU);

    // Normalize 32-bit vs 64-bit inputs for division
    logic [63:0] norm_a, norm_b;
    always_comb begin
        if (is_word_op) begin
            norm_a = is_signed_div ? {{32{op_a[31]}}, op_a[31:0]} : {32'd0, op_a[31:0]};
            norm_b = is_signed_div ? {{32{op_b[31]}}, op_b[31:0]} : {32'd0, op_b[31:0]};
        end else begin
            norm_a = op_a;
            norm_b = op_b;
        end
    end

    wire div_by_zero = (norm_b == 64'd0);
    wire div_overflow = is_signed_div && (
        (!is_word_op && (op_a == 64'h8000_0000_0000_0000) && (op_b == 64'hFFFF_FFFF_FFFF_FFFF)) ||
        ( is_word_op && (op_a[31:0] == 32'h8000_0000)      && (op_b[31:0] == 32'hFFFF_FFFF))
    );

    // Restoring division step combinational signals
    wire [64:0] rem_shifted = {rem_reg, dividend_mag[63]};
    wire [64:0] rem_sub     = rem_shifted - {1'b0, divisor_mag};

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_state    <= DIV_IDLE;
            bit_cnt      <= 7'd0;
            dividend_mag <= 64'd0;
            divisor_mag  <= 64'd0;
            quotient_reg <= 64'd0;
            rem_reg      <= 64'd0;
            quot_neg     <= 1'b0;
            rem_neg      <= 1'b0;
            special_case <= 1'b0;
            special_res  <= 64'd0;
        end else begin
            case (div_state)
                DIV_IDLE: begin
                    if (start && is_div_op) begin
                        if (div_by_zero) begin
                            special_case <= 1'b1;
                            special_res  <= is_rem_op ? (is_word_op ? {{32{op_a[31]}}, op_a[31:0]} : op_a)
                                                      : 64'hFFFF_FFFF_FFFF_FFFF;
                            div_state    <= DIV_DONE;
                        end else if (div_overflow) begin
                            special_case <= 1'b1;
                            special_res  <= is_rem_op ? 64'd0
                                                      : (is_word_op ? 64'hFFFF_FFFF_8000_0000
                                                                    : 64'h8000_0000_0000_0000);
                            div_state    <= DIV_DONE;
                        end else begin
                            special_case <= 1'b0;
                            quot_neg     <= is_signed_div && (norm_a[63] ^ norm_b[63]);
                            rem_neg      <= is_signed_div && norm_a[63];

                            // Pre-shift 32-bit word dividends to MSB so loop runs 32 cycles
                            if (is_word_op) begin
                                dividend_mag <= (is_signed_div && norm_a[63]) ? ((-norm_a) << 32) : (norm_a << 32);
                                bit_cnt      <= 7'd32;
                            end else begin
                                dividend_mag <= (is_signed_div && norm_a[63]) ? (-norm_a) : norm_a;
                                bit_cnt      <= 7'd64;
                            end

                            divisor_mag  <= (is_signed_div && norm_b[63]) ? (-norm_b) : norm_b;
                            quotient_reg <= 64'd0;
                            rem_reg      <= 64'd0;
                            div_state    <= DIV_RUN;
                        end
                    end
                end

                DIV_RUN: begin
                    dividend_mag <= {dividend_mag[62:0], 1'b0};
                    if (!rem_sub[64]) begin
                        rem_reg      <= rem_sub[63:0];
                        quotient_reg <= {quotient_reg[62:0], 1'b1};
                    end else begin
                        rem_reg      <= rem_shifted[63:0];
                        quotient_reg <= {quotient_reg[62:0], 1'b0};
                    end

                    if (bit_cnt == 7'd1) begin
                        div_state <= DIV_DONE;
                    end else begin
                        bit_cnt <= bit_cnt - 7'd1;
                    end
                end

                DIV_DONE: begin
                    div_state <= DIV_IDLE;
                end

                default: div_state <= DIV_IDLE;
            endcase
        end
    end

    // Format final divider output
    logic [63:0] raw_div_val, signed_div_val, div_res;
    always_comb begin
        raw_div_val    = 64'd0;
        signed_div_val = 64'd0;
        if (special_case) begin
            div_res = special_res;
        end else begin
            raw_div_val    = is_rem_op ? rem_reg : quotient_reg;
            signed_div_val = (is_rem_op ? rem_neg : quot_neg) ? (-raw_div_val) : raw_div_val;
            div_res        = is_word_op ? {{32{signed_div_val[31]}}, signed_div_val[31:0]}
                                        : signed_div_val;
        end
    end

    // Stall pipeline whenever a DIV/REM starts or is actively computing
    assign stall_ex_req = start && is_div_op && (div_state != DIV_DONE);
    assign result       = is_div_op ? div_res : mul_res;

endmodule
