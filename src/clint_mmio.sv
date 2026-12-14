`timescale 1ns/1ps

module clint_mmio (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        sel,        // High when dmem_addr is in 0x0200_0000..0x0200_FFFF
    input  logic        we,
    input  logic        re,
    input  logic [15:0] addr_lo,    // dmem_addr[15:0]
    input  logic [63:0] wdata,
    input  logic [7:0]  wstrb,
    output logic [63:0] rdata,

    output logic        mtip_out
);
    localparam logic [15:0] MTIMECMP_OFF = 16'h4000;
    localparam logic [15:0] MTIME_OFF    = 16'hBFF8;

    logic [63:0] mtime;
    logic [63:0] mtimecmp;

    assign mtip_out = (mtime >= mtimecmp);

    // Increment mtime every clock cycle and handle byte-strobed writes
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mtime    <= 64'd0;
            mtimecmp <= 64'hFFFF_FFFF_FFFF_FFFF; // Prevent immediate spurious IRQ at reset
        end else begin
            mtime <= mtime + 64'd1;

            if (sel && we) begin
                if (addr_lo == MTIMECMP_OFF) begin
                    for (int b = 0; b < 8; b++) begin
                        if (wstrb[b]) mtimecmp[b*8 +: 8] <= wdata[b*8 +: 8];
                    end
                end else if (addr_lo == MTIME_OFF) begin
                    for (int b = 0; b < 8; b++) begin
                        if (wstrb[b]) mtime[b*8 +: 8] <= wdata[b*8 +: 8];
                    end
                end
            end
        end
    end

    always_comb begin
        if (sel && re) begin
            case (addr_lo)
                MTIMECMP_OFF: rdata = mtimecmp;
                MTIME_OFF:    rdata = mtime;
                default:      rdata = 64'd0;
            endcase
        end else begin
            rdata = 64'd0;
        end
    end

endmodule
