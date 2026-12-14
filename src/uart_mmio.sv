`timescale 1ns/1ps

module uart_mmio (
    input  logic        clk,
    input  logic        sel,        // High when dmem_addr is in 0x1000_0000..0x1000_0007
    input  logic        we,
    input  logic        re,
    input  logic [7:0]  wdata_byte, // dmem_wdata[7:0]
    input  logic        wstrb_0,    // dmem_wstrb[0]
    output logic [63:0] rdata
);
    // In simulation, transmit any byte written to offset 0 (wstrb[0] == 1)
    always_ff @(posedge clk) begin
        if (sel && we && wstrb_0) begin
            $write("%c", wdata_byte);
            $fflush();
        end
    end

    // Return LSR (offset 5 -> bits [47:40]) with bit 5 (0x20 = TX Holding Register Empty) set
    always_comb begin
        if (sel && re) begin
            rdata = {16'd0, 8'h20, 40'd0};
        end else begin
            rdata = 64'd0;
        end
    end

endmodule
