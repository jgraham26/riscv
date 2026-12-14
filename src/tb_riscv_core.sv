`timescale 1ns/1ps

module tb_riscv_core;
    localparam logic [63:0] RAM_BASE   = 64'h0000_0000_8000_0000;
    localparam logic [63:0] UART_BASE  = 64'h0000_0000_1000_0000;
    localparam logic [63:0] CLINT_BASE = 64'h0000_0000_0200_0000;
    localparam logic [63:0] HALT_ADDR  = 64'h0000_0000_8000_FFF8;

    logic        clk;
    logic        rst_n;

    logic [63:0] imem_addr;
    logic [31:0] imem_rdata;

    logic [63:0] dmem_addr;
    logic [63:0] dmem_wdata;
    logic [7:0]  dmem_wstrb;
    logic        dmem_we;
    logic        dmem_re;
    logic [63:0] dmem_rdata;

    logic        uart_sel;
    logic        clint_sel;
    logic        ram_sel;
    logic [63:0] uart_rdata;
    logic [63:0] clint_rdata;
    logic [63:0] ram_rdata;
    logic        mtip;

    /* verilator lint_off UNUSEDSIGNAL */
    logic [1:0]  priv_mode;
    logic [63:0] satp_out;
    /* verilator lint_on UNUSEDSIGNAL */

    int cycle_count;

    always #5 clk = ~clk;

    // Address decoding
    assign uart_sel   = (dmem_addr[63:3]  == UART_BASE[63:3]);
    assign clint_sel  = (dmem_addr[63:16] == CLINT_BASE[63:16]);
    assign ram_sel    = (dmem_addr >= RAM_BASE) && (dmem_addr < (RAM_BASE + 64'h1_0000));
    assign dmem_rdata = uart_sel  ? uart_rdata  :
                        clint_sel ? clint_rdata : ram_rdata;

    riscv_core #(
        .RESET_PC(RAM_BASE)
    ) dut (
        .clk        (clk),
        .rst_n      (rst_n),
        .mtip_in    (mtip),
        .priv_mode  (priv_mode),
        .satp_out   (satp_out),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_addr  (dmem_addr),
        .dmem_wdata (dmem_wdata),
        .dmem_wstrb (dmem_wstrb),
        .dmem_we    (dmem_we),
        .dmem_re    (dmem_re),
        .dmem_rdata (dmem_rdata),
        .msip_in    (1'b0),
        .seip_in    (1'b0)
    );

    ram #(
        .DWORDS    (8192),
        .BASE_ADDR (RAM_BASE)
    ) u_ram (
        .clk        (clk),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_we    (dmem_we && ram_sel),
        .dmem_re    (dmem_re && ram_sel),
        .dmem_addr  (dmem_addr),
        .dmem_wdata (dmem_wdata),
        .dmem_wstrb (dmem_wstrb),
        .dmem_rdata (ram_rdata)
    );

    uart_mmio u_uart (
        .clk        (clk),
        .sel        (uart_sel),
        .we         (dmem_we),
        .re         (dmem_re),
        .wdata_byte (dmem_wdata[7:0]),
        .wstrb_0    (dmem_wstrb[0]),
        .rdata      (uart_rdata)
    );

    clint_mmio u_clint (
        .clk      (clk),
        .rst_n    (rst_n),
        .sel      (clint_sel),
        .we       (dmem_we),
        .re       (dmem_re),
        .addr_lo  (dmem_addr[15:0]),
        .wdata    (dmem_wdata),
        .wstrb    (dmem_wstrb),
        .rdata    (clint_rdata),
        .mtip_out (mtip)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cycle_count <= 0;
        end else begin
            cycle_count <= cycle_count + 1;

            if (dmem_we && (dmem_addr == HALT_ADDR)) begin
                if (dmem_wdata == 64'd1) begin
                    $display("\n=== TEST PASSED in %0d cycles ===", cycle_count);
                end else begin
                    $display("\n=== TEST FAILED (code %0d) in %0d cycles ===", dmem_wdata, cycle_count);
                end
                $finish;
            end
        end

        if (cycle_count >= 199990) begin
            $display("cyc=%0d priv=%b pc=%h instr=%h mcause=%h mepc=%h",
                     cycle_count, dut.priv_mode, dut.u_ex.id_ex_pc,
                     dut.u_id.if_id_instr, dut.u_ex.u_csr.mcause,
                     dut.u_ex.u_csr.mepc);
        end
    end

    initial begin
        $dumpfile("wave.vcd");
        $dumpvars(0, tb_riscv_core);

        clk   = 0;
        rst_n = 0;
        #22 rst_n = 1;

        #2000000;
        $display("\n=== TIMEOUT: Simulation exceeded 200000 cycles ===");
        $finish;
    end

endmodule
