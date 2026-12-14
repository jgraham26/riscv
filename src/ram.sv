`timescale 1ns/1ps

module ram #(
    parameter int          DWORDS    = 8192, // 8192 x 8 bytes = 64 KB
    parameter logic [63:0] BASE_ADDR = 64'h0000_0000_8000_0000
) (
    input  logic        clk,

    // Port A: Instruction Fetch (32-bit read-only)
    input  logic [63:0] imem_addr,
    output logic [31:0] imem_rdata,

    // Port B: Data Memory (64-bit byte-strobed read/write)
    input  logic        dmem_we,
    input  logic        dmem_re,
    input  logic [63:0] dmem_addr,
    input  logic [63:0] dmem_wdata,
    input  logic [7:0]  dmem_wstrb,
    output logic [63:0] dmem_rdata
);
    localparam int IDX_WIDTH = $clog2(DWORDS);

    // 64-bit doubleword storage array
    logic [63:0] mem [0:DWORDS-1];

    /* verilator lint_off UNUSEDSIGNAL */
    logic [63:0] i_offset;
    logic [63:0] d_offset;
    /* verilator lint_on UNUSEDSIGNAL */

    logic [IDX_WIDTH-1:0] i_dword_idx;
    logic [IDX_WIDTH-1:0] d_dword_idx;
    string hex_path;

    initial begin
        for (int i = 0; i < DWORDS; i++) begin
            mem[i] = 64'd0;
        end
        if (!$value$plusargs("HEX=%s", hex_path)) begin
            hex_path = "program.hex";
        end
        $readmemh(hex_path, mem);
    end

    // Instruction Fetch: select lower [31:0] or upper [63:32] 32-bit word via addr[2]
    assign i_offset    = imem_addr - BASE_ADDR;
    assign i_dword_idx = i_offset[IDX_WIDTH+2 : 3];
    assign imem_rdata  = imem_addr[2] ? mem[i_dword_idx][63:32] : mem[i_dword_idx][31:0];

    // Data Access: 8-byte doubleword index
    assign d_offset    = dmem_addr - BASE_ADDR;
    assign d_dword_idx = d_offset[IDX_WIDTH+2 : 3];

    always_ff @(posedge clk) begin
        if (dmem_we) begin
            for (int b = 0; b < 8; b++) begin
                if (dmem_wstrb[b]) begin
                    mem[d_dword_idx][b*8 +: 8] <= dmem_wdata[b*8 +: 8];
                end
            end
        end
    end

    always_comb begin
        if (dmem_re) begin
            dmem_rdata = mem[d_dword_idx];
        end else begin
            dmem_rdata = 64'd0;
        end
    end

endmodule
