`timescale 1ns/1ps

module if_stage #(
    parameter logic [63:0] RESET_PC = 64'h0000_0000_8000_0000
) (
    input  logic        clk,
    input  logic        rst_n,

    // Pipeline control
    input  logic        stall_if,
    input  logic        flush_if,

    // Branch / Jump / Trap redirect from EX stage
    input  logic        pc_src,
    input  logic [63:0] pc_target,

    // MMU Interface
    output logic [63:0] if_vaddr,
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [63:0] if_paddr,
    /* verilator lint_on UNUSEDSIGNAL */
    input  logic        if_page_fault,

    // Physical Instruction Memory Interface
    output logic [63:0] imem_addr,
    input  logic [31:0] imem_rdata,

    // Registered outputs to ID stage (IF/ID pipeline register)
    output logic [63:0] if_id_pc,
    output logic [63:0] if_id_pc_plus4,   // Holds PC + 2 (RVC) or PC + 4 (RV32/64)
    output logic [31:0] if_id_instr,
    output logic        if_id_page_fault
);
    logic [63:0] pc;
    logic [63:0] pc_next;
    logic [63:0] pc_step;

    // Cross-word 32-bit instruction straddle state (when pc[1] == 1 and instr[1:0] == 2'b11)
    logic        straddle_active;
    logic [15:0] straddle_lo;

    // Select active fetch virtual address (second halfword at pc+2 during straddle)
    assign if_vaddr  = straddle_active ? (pc + 64'd2) : pc;
    assign imem_addr = {if_paddr[63:2], 2'b00};

    // Assemble raw instruction (either direct 32-bit, halfword-shifted 16-bit, or straddled)
    wire [15:0] first_half = pc[1] ? imem_rdata[31:16] : imem_rdata[15:0];
    wire        need_straddle = !straddle_active && !if_page_fault && pc[1] && (first_half[1:0] == 2'b11);

    logic [31:0] raw_instr;
    always_comb begin
        if (straddle_active) begin
            raw_instr = {imem_rdata[15:0], straddle_lo};
        end else if (pc[1]) begin
            raw_instr = {16'd0, imem_rdata[31:16]};
        end else begin
            raw_instr = imem_rdata;
        end
    end

    // RVC Combinational Decompressor
    logic [31:0] expanded_instr;
    logic        is_compressed;

    rvc_decoder u_rvc (
        .raw_instr      (raw_instr),
        .expanded_instr (expanded_instr),
        .is_compressed  (is_compressed)
    );

    assign pc_step = is_compressed ? (pc + 64'd2) : (pc + 64'd4);

    // Next PC logic
    always_comb begin
        if (pc_src) begin
            pc_next = pc_target;
        end else if (need_straddle) begin
            pc_next = pc; // Hold PC while straddle_active fetches pc+2 upper halfword
        end else begin
            pc_next = pc_step;
        end
    end

    // PC & Straddle State Register
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc              <= RESET_PC;
            straddle_active <= 1'b0;
            straddle_lo     <= 16'd0;
        end else if (pc_src) begin
            pc              <= pc_target;
            straddle_active <= 1'b0;
        end else if (!stall_if) begin
            pc <= pc_next;
            if (need_straddle) begin
                straddle_active <= 1'b1;
                straddle_lo     <= first_half;
            end else begin
                straddle_active <= 1'b0;
            end
        end
    end

    // IF/ID Pipeline Register
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            if_id_pc         <= 64'd0;
            if_id_pc_plus4   <= 64'd0;
            if_id_instr      <= 32'h0000_0013; // NOP
            if_id_page_fault <= 1'b0;
        end else if (flush_if) begin
            if_id_pc         <= 64'd0;
            if_id_pc_plus4   <= 64'd0;
            if_id_instr      <= 32'h0000_0013; // NOP
            if_id_page_fault <= 1'b0;
        end else if (!stall_if) begin
            if (need_straddle) begin
                // Inject 1-cycle NOP bubble while fetching upper halfword at pc+2
                if_id_pc         <= 64'd0;
                if_id_pc_plus4   <= 64'd0;
                if_id_instr      <= 32'h0000_0013;
                if_id_page_fault <= 1'b0;
            end else begin
                if_id_pc         <= pc;
                if_id_pc_plus4   <= pc_step;
                if_id_instr      <= if_page_fault ? 32'h0000_0013 : expanded_instr;
                if_id_page_fault <= if_page_fault;
            end
        end
    end

endmodule
