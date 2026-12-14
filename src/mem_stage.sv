`timescale 1ns/1ps

module mem_stage (
    input  logic        clk,
    input  logic        rst_n,

    // Pipeline control
    input  logic        stall_mem,
    input  logic        stall_mmu,
    input  logic        flush_mem,
    output logic        stall_amo,

    // Inputs from EX/MEM pipeline register
    input  logic [63:0] ex_mem_pc,
    input  logic [63:0] ex_mem_pc_plus4,
    input  logic [63:0] ex_mem_alu_result,
    input  logic [63:0] ex_mem_write_data,
    input  logic [4:0]  ex_mem_rd_addr,
    input  logic [2:0]  ex_mem_funct3,
    input  logic        ex_mem_reg_write,
    input  logic        ex_mem_mem_read,
    input  logic        ex_mem_mem_write,
    input  logic [1:0]  ex_mem_result_src,
    input  logic        ex_mem_is_amo,
    input  logic [4:0]  ex_mem_amo_op,

    // Sv39 MMU Data Translation Interface
    output logic        dmem_re_raw,
    output logic        dmem_we_raw,
    output logic [63:0] dmem_vaddr,
    input  logic [63:3] dmem_paddr,
    input  logic        dmem_page_fault,

    // Synchronous Memory Trap Output (routed to EX/CSR & Hazard Unit)
    output logic        mem_trap_taken,
    output logic [63:0] mem_trap_pc,
    output logic [63:0] mem_trap_val,
    output logic [63:0] mem_trap_cause,

    // Physical Data Memory / SoC Bus Interface
    output logic [63:0] dmem_addr,
    output logic [63:0] dmem_wdata,
    output logic [7:0]  dmem_wstrb,
    output logic        dmem_we,
    output logic        dmem_re,
    input  logic [63:0] dmem_rdata,

    // Forwarding output back to EX stage
    output logic [63:0] ex_mem_fwd_data,

    // Registered outputs to WB stage (MEM/WB pipeline register)
    output logic [63:0] mem_wb_pc_plus4,
    output logic [63:0] mem_wb_alu_result,
    output logic [63:0] mem_wb_read_data,
    output logic [4:0]  mem_wb_rd_addr,
    output logic        mem_wb_reg_write,
    output logic [1:0]  mem_wb_result_src
);
    localparam logic [63:0] CAUSE_LOAD_MISALIGNED  = 64'd4;
    localparam logic [63:0] CAUSE_STORE_MISALIGNED = 64'd6;
    localparam logic [63:0] CAUSE_LOAD_PAGEFAULT   = 64'd13;
    localparam logic [63:0] CAUSE_STORE_PAGEFAULT  = 64'd15;

    localparam logic [4:0] AMO_LR      = 5'b00010;
    localparam logic [4:0] AMO_SC      = 5'b00011;
    localparam logic [4:0] AMO_SWAP    = 5'b00001;
    localparam logic [4:0] AMO_ADD     = 5'b00000;
    localparam logic [4:0] AMO_XOR     = 5'b00100;
    localparam logic [4:0] AMO_AND     = 5'b01100;
    localparam logic [4:0] AMO_OR      = 5'b01000;
    localparam logic [4:0] AMO_MIN     = 5'b10000;
    localparam logic [4:0] AMO_MAX     = 5'b10100;
    localparam logic [4:0] AMO_MINU    = 5'b11000;
    localparam logic [4:0] AMO_MAXU    = 5'b11100;

    wire is_lr    = ex_mem_is_amo && (ex_mem_amo_op == AMO_LR);
    wire is_sc    = ex_mem_is_amo && (ex_mem_amo_op == AMO_SC);
    wire is_rmw   = ex_mem_is_amo && !is_lr && !is_sc;
    wire is_amo_w = (ex_mem_funct3 == 3'b010);

    // Raw virtual access request to MMU
    assign dmem_re_raw = ex_mem_mem_read;
    assign dmem_we_raw = ex_mem_mem_write;
    assign dmem_vaddr  = ex_mem_alu_result;

    // Alignment check for RV64A (.W requires 4B alignment, .D requires 8B alignment)
    wire amo_misaligned = ex_mem_is_amo && (
        ( is_amo_w && (ex_mem_alu_result[1:0] != 2'b00)) ||
        (!is_amo_w && (ex_mem_alu_result[2:0] != 3'b000))
    );

    // Synchronous Memory Trap (Misaligned or Page Fault)
    assign mem_trap_taken = (ex_mem_mem_read || ex_mem_mem_write) &&
                            (amo_misaligned || dmem_page_fault) && !flush_mem;
    assign mem_trap_pc    = ex_mem_pc;
    assign mem_trap_val   = ex_mem_alu_result;
    assign mem_trap_cause = amo_misaligned
                            ? (is_lr ? CAUSE_LOAD_MISALIGNED : CAUSE_STORE_MISALIGNED)
                            : (ex_mem_mem_write ? CAUSE_STORE_PAGEFAULT : CAUSE_LOAD_PAGEFAULT);

    // Reservation State & 2-Cycle AMO RMW FSM
    logic        res_valid;
    logic [63:0] res_paddr;
    logic        amo_phase;     // 0: Read phase, 1: Write phase
    logic [63:0] amo_old_reg;
    logic [63:0] amo_new_reg;

    wire [63:0] full_paddr = {dmem_paddr, ex_mem_alu_result[2:0]};
    wire        sc_success = is_sc && res_valid && (res_paddr == full_paddr) && !mem_trap_taken;

    // Stall pipeline during Cycle 0 (Read phase) of an AMO read-modify-write
    assign stall_amo = is_rmw && !amo_phase && !mem_trap_taken && !flush_mem;

    // Physical Memory Bus Control
    logic [2:0]  byte_offset;
    logic [5:0]  bit_shift;
    logic [63:0] shifted_rdata;
    logic [63:0] formatted_rdata;

    assign byte_offset   = ex_mem_alu_result[2:0];
    assign bit_shift     = {byte_offset, 3'b000};
    assign shifted_rdata = dmem_rdata >> bit_shift;

    // Extract & sign-extend old memory value for AMO RMW
    wire [31:0] old_w32 = shifted_rdata[31:0];
    wire [63:0] old_ext = is_amo_w ? {{32{old_w32[31]}}, old_w32} : dmem_rdata;
    wire [63:0] rs2_ext = is_amo_w ? {{32{ex_mem_write_data[31]}}, ex_mem_write_data[31:0]}
                                   : ex_mem_write_data;

    // Combinational AMO ALU
    logic [63:0] amo_computed;
    always_comb begin
        case (ex_mem_amo_op)
            AMO_SWAP: amo_computed = rs2_ext;
            AMO_ADD:  amo_computed = old_ext + rs2_ext;
            AMO_XOR:  amo_computed = old_ext ^ rs2_ext;
            AMO_AND:  amo_computed = old_ext & rs2_ext;
            AMO_OR:   amo_computed = old_ext | rs2_ext;
            AMO_MIN:  amo_computed = ($signed(old_ext) < $signed(rs2_ext)) ? old_ext : rs2_ext;
            AMO_MAX:  amo_computed = ($signed(old_ext) > $signed(rs2_ext)) ? old_ext : rs2_ext;
            AMO_MINU: amo_computed = (old_ext < rs2_ext) ? old_ext : rs2_ext;
            AMO_MAXU: amo_computed = (old_ext > rs2_ext) ? old_ext : rs2_ext;
            default:  amo_computed = rs2_ext;
        endcase
    end

    wire [63:0] active_wdata_raw = (is_rmw && amo_phase) ? amo_new_reg : ex_mem_write_data;

    assign dmem_addr  = {dmem_paddr, 3'b000};
    assign dmem_re    = is_rmw ? (!amo_phase && !mem_trap_taken && !flush_mem)
                               : (ex_mem_mem_read && !mem_trap_taken && !flush_mem);
    assign dmem_we    = is_rmw ? (amo_phase && !mem_trap_taken && !stall_mmu && !flush_mem)
                      : is_sc  ? (sc_success && !stall_mem && !flush_mem)
                               : (ex_mem_mem_write && !mem_trap_taken && !stall_mem && !flush_mem);
    assign dmem_wdata = active_wdata_raw << bit_shift;

    // Write Byte-Enable Strobe Generation
    always_comb begin
        if (!dmem_we) begin
            dmem_wstrb = 8'b0000_0000;
        end else begin
            case (ex_mem_funct3[1:0])
                2'b00:   dmem_wstrb = 8'b0000_0001 << byte_offset; // SB
                2'b01:   dmem_wstrb = 8'b0000_0011 << byte_offset; // SH
                2'b10:   dmem_wstrb = 8'b0000_1111 << byte_offset; // SW / SC.W / AMO*.W
                2'b11:   dmem_wstrb = 8'b1111_1111;                // SD / SC.D / AMO*.D
                default: dmem_wstrb = 8'b0000_0000;
            endcase
        end
    end

    // Read Data Sign/Zero Extension (plus SC status and AMO old value)
    always_comb begin
        if (is_sc) begin
            formatted_rdata = sc_success ? 64'd0 : 64'd1;
        end else if (is_rmw) begin
            formatted_rdata = amo_old_reg;
        end else begin
            case (ex_mem_funct3)
                3'b000:  formatted_rdata = {{56{shifted_rdata[7]}},  shifted_rdata[7:0]};   // LB
                3'b001:  formatted_rdata = {{48{shifted_rdata[15]}}, shifted_rdata[15:0]};  // LH
                3'b010:  formatted_rdata = {{32{shifted_rdata[31]}}, shifted_rdata[31:0]};  // LW / LR.W
                3'b011:  formatted_rdata = shifted_rdata;                                   // LD / LR.D
                3'b100:  formatted_rdata = {56'd0, shifted_rdata[7:0]};                     // LBU
                3'b101:  formatted_rdata = {48'd0, shifted_rdata[15:0]};                    // LHU
                3'b110:  formatted_rdata = {32'd0, shifted_rdata[31:0]};                    // LWU
                default: formatted_rdata = shifted_rdata;
            endcase
        end
    end

    // Reservation Register & AMO Phase State Machine
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            res_valid   <= 1'b0;
            res_paddr   <= 64'd0;
            amo_phase   <= 1'b0;
            amo_old_reg <= 64'd0;
            amo_new_reg <= 64'd0;
        end else if (mem_trap_taken || flush_mem) begin
            res_valid <= 1'b0;
            amo_phase <= 1'b0;
        end else if (!stall_mmu) begin
            if (is_rmw) begin
                if (!amo_phase) begin
                    amo_phase   <= 1'b1;
                    amo_old_reg <= old_ext;
                    amo_new_reg <= amo_computed;
                end else begin
                    amo_phase <= 1'b0;
                    res_valid <= 1'b0;
                end
            end else begin
                amo_phase <= 1'b0;
                if (is_lr && ex_mem_mem_read) begin
                    res_valid <= 1'b1;
                    res_paddr <= full_paddr;
                end else if (ex_mem_mem_write) begin
                    res_valid <= 1'b0;
                end
            end
        end
    end

    // Forward ALU result (or PC+4 for JAL/JALR) back to EX stage
    assign ex_mem_fwd_data = (ex_mem_result_src == 2'b10) ? ex_mem_pc_plus4 : ex_mem_alu_result;

    // MEM/WB Pipeline Register (suppress writeback if MEM trapped)
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_wb_pc_plus4   <= 64'd0;
            mem_wb_alu_result <= 64'd0;
            mem_wb_read_data  <= 64'd0;
            mem_wb_rd_addr    <= 5'd0;
            mem_wb_reg_write  <= 1'b0;
            mem_wb_result_src <= 2'b00;
        end else if (!stall_mem) begin
            if (flush_mem || mem_trap_taken) begin
                mem_wb_pc_plus4   <= 64'd0;
                mem_wb_alu_result <= 64'd0;
                mem_wb_read_data  <= 64'd0;
                mem_wb_rd_addr    <= 5'd0;
                mem_wb_reg_write  <= 1'b0;
                mem_wb_result_src <= 2'b00;
            end else begin
                mem_wb_pc_plus4   <= ex_mem_pc_plus4;
                mem_wb_alu_result <= ex_mem_alu_result;
                mem_wb_read_data  <= formatted_rdata;
                mem_wb_rd_addr    <= ex_mem_rd_addr;
                mem_wb_reg_write  <= ex_mem_reg_write;
                mem_wb_result_src <= ex_mem_result_src;
            end
        end
    end

endmodule
