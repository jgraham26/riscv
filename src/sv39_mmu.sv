`timescale 1ns/1ps

module sv39_mmu #(
    parameter int TLB_ENTRIES = 16
) (
    input  logic        clk,
    input  logic        rst_n,

    // Architectural CSR state
    input  logic [1:0]  priv_mode,
    input  logic [63:0] satp,
    input  logic [63:0] mstatus,       // Checks SUM (18), MXR (19), MPRV (17), MPP (12:11)
    input  logic        sfence_vma,    // Flush TLBs when SFENCE.VMA executes in EX

    // Instruction Fetch Virtual -> Physical interface
    input  logic [63:0] if_vaddr,
    output logic [63:0] if_paddr,
    output logic        if_page_fault,

    // Data Memory Virtual -> Physical interface (from MEM stage)
    input  logic        dmem_re_in,
    input  logic        dmem_we_in,
    input  logic [63:0] dmem_vaddr,
    output logic [63:0] dmem_paddr,
    output logic        dmem_page_fault,

    // Pipeline stall output during PTW walk
    output logic        stall_mmu,

    // Physical Memory Read Port for Page Table Walker (muxed onto RAM Port B)
    output logic        ptw_mem_re,
    output logic [63:0] ptw_mem_addr,
    input  logic [63:0] ptw_mem_rdata
);
    localparam logic [1:0] PRIV_U = 2'b00;
    localparam logic [1:0] PRIV_S = 2'b01;
    localparam logic [1:0] PRIV_M = 2'b11;

    localparam int IDX_BITS = $clog2(TLB_ENTRIES);

    /* verilator lint_off UNUSEDSIGNAL */
    logic [63:0] satp_unused;
    logic [63:0] mstatus_unused;
    logic [63:0] ptw_rdata_unused;
    assign satp_unused      = satp;
    assign mstatus_unused   = mstatus;
    assign ptw_rdata_unused = ptw_mem_rdata;
    /* verilator lint_on UNUSEDSIGNAL */

    // Effective privilege modes (MPRV=1 uses MPP for data accesses)
    logic [1:0] if_eff_priv;
    logic [1:0] d_eff_priv;
    logic       sv39_enabled;
    logic       if_xlate_en;
    logic       d_xlate_en;

    assign sv39_enabled = (satp[63:60] == 4'd8);
    assign if_eff_priv  = priv_mode;
    assign d_eff_priv   = (priv_mode == PRIV_M && mstatus[17]) ? mstatus[12:11] : priv_mode;

    assign if_xlate_en  = sv39_enabled && (if_eff_priv != PRIV_M);
    assign d_xlate_en   = sv39_enabled && (d_eff_priv  != PRIV_M) && (dmem_re_in || dmem_we_in);

    // Split Instruction TLB (itlb) and Data TLB (dtlb)
    typedef struct packed {
        logic        valid;
        logic [26:0] vpn;       // {VPN[2], VPN[1], VPN[0]}
        logic [43:0] ppn;       // {PPN[2], PPN[1], PPN[0]}
        logic [1:0]  level;     // 2: 1GB, 1: 2MB, 0: 4KB
        logic        u;
        logic        x;
        logic        w;
        logic        r;
        logic        a;
        logic        d;
    } tlb_entry_t;

    tlb_entry_t itlb [0:TLB_ENTRIES-1];
    tlb_entry_t dtlb [0:TLB_ENTRIES-1];

    // Canonical VA check: bits [63:39] must all equal bit [38]
    function automatic logic is_canonical(input logic [63:38] va_hi);
        return (va_hi[63:39] == {25{va_hi[38]}});
    endfunction

    // Permission check helper
    function automatic logic check_perms(
        input logic       u_bit,
        input logic       x_bit,
        input logic       w_bit,
        input logic       r_bit,
        input logic       a_bit,
        input logic       d_bit,
        input logic [1:0] eff_priv,
        input logic       is_exec,
        input logic       is_write
    );
        logic sum_bit, mxr_bit, readable;
        sum_bit  = mstatus[18];
        mxr_bit  = mstatus[19];
        readable = r_bit || (mxr_bit && x_bit);

        if (eff_priv == PRIV_U && !u_bit) return 1'b0;
        if (eff_priv == PRIV_S && u_bit && !sum_bit) return 1'b0;

        if (!a_bit) return 1'b0;
        if (is_exec)  return x_bit;
        if (is_write) return w_bit && d_bit;
        return readable;
    endfunction

    // Compose physical address from TLB entry (handles 4KB, 2MB, 1GB superpages)
    function automatic logic [63:0] make_paddr(
        input logic [43:0] ppn,
        input logic [1:0]  level,
        input logic [29:0] va_lo
    );
        case (level)
            2'd2:    return {8'd0, ppn[43:18], va_lo[29:0]};           // 1 GB gigapage
            2'd1:    return {8'd0, ppn[43:9],  va_lo[20:0]};           // 2 MB megapage
            default: return {8'd0, ppn,        va_lo[11:0]};           // 4 KB page
        endcase
    endfunction

    // Independent ITLB and DTLB Lookups
    logic [IDX_BITS-1:0] if_idx, d_idx;
    tlb_entry_t          if_entry, d_entry;
    logic                if_hit, d_hit;
    logic                if_canon_ok, d_canon_ok;

    assign if_idx      = if_vaddr[12 + IDX_BITS - 1 : 12];
    assign d_idx       = dmem_vaddr[12 + IDX_BITS - 1 : 12];
    assign if_entry    = itlb[if_idx];
    assign d_entry     = dtlb[d_idx];

    assign if_canon_ok = is_canonical(if_vaddr[63:38]);
    assign d_canon_ok  = is_canonical(dmem_vaddr[63:38]);

    assign if_hit = if_entry.valid && (if_entry.vpn == if_vaddr[38:12]);
    assign d_hit  = d_entry.valid  && (d_entry.vpn  == dmem_vaddr[38:12]);

    // Page Table Walker FSM
    typedef enum logic [1:0] {
        PTW_IDLE  = 2'b00,
        PTW_WALK  = 2'b01,
        PTW_DONE  = 2'b10,
        PTW_FAULT = 2'b11
    } ptw_state_t;

    ptw_state_t  ptw_state;
    logic        ptw_is_data;     // 0 = ITLB miss, 1 = DTLB miss
    logic [38:12] ptw_vpn;        // 27-bit VPN being walked
    logic [1:0]  ptw_level;       // Starts at 2, counts down to 0
    logic [43:0] ptw_table_ppn;
    logic        fault_is_data;

    wire need_d_walk  = d_xlate_en  && d_canon_ok  && !d_hit;
    wire need_if_walk = if_xlate_en && if_canon_ok && !if_hit;

    // Extract current 9-bit VPN slice for active PTW level
    logic [8:0] cur_vpn;
    always_comb begin
        case (ptw_level)
            2'd2:    cur_vpn = ptw_vpn[38:30];
            2'd1:    cur_vpn = ptw_vpn[29:21];
            default: cur_vpn = ptw_vpn[20:12];
        endcase
    end

    // PTE fields from ptw_mem_rdata
    wire        pte_v = ptw_mem_rdata[0];
    wire        pte_r = ptw_mem_rdata[1];
    wire        pte_w = ptw_mem_rdata[2];
    wire        pte_x = ptw_mem_rdata[3];
    wire        pte_u = ptw_mem_rdata[4];
    wire        pte_a = ptw_mem_rdata[6];
    wire        pte_d = ptw_mem_rdata[7];
    wire [43:0] pte_ppn = ptw_mem_rdata[53:10];

    wire pte_is_leaf    = pte_r || pte_x;
    wire pte_invalid    = !pte_v || (!pte_r && pte_w);
    wire superpage_misaligned = (ptw_level == 2'd2 && pte_ppn[17:0] != 18'd0) ||
                                (ptw_level == 2'd1 && pte_ppn[8:0]  != 9'd0);

    assign ptw_mem_re   = (ptw_state == PTW_WALK);
    assign ptw_mem_addr = {8'd0, ptw_table_ppn, 12'd0} + {52'd0, cur_vpn, 3'b000};

    // Stall pipeline whenever a TLB miss starts, walks, or settles for 1 cycle
    assign stall_mmu = (ptw_state == PTW_WALK) ||
                       (ptw_state == PTW_DONE) ||
                       ((ptw_state == PTW_IDLE) && (need_d_walk || need_if_walk));

    tlb_entry_t new_tlb_entry;
    assign new_tlb_entry = '{
        valid: 1'b1,
        vpn:   ptw_vpn,
        ppn:   pte_ppn,
        level: ptw_level,
        u:     pte_u,
        x:     pte_x,
        w:     pte_w,
        r:     pte_r,
        a:     pte_a,
        d:     pte_d
    };

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ptw_state     <= PTW_IDLE;
            ptw_is_data   <= 1'b0;
            ptw_vpn       <= 27'd0;
            ptw_level     <= 2'd2;
            ptw_table_ppn <= 44'd0;
            fault_is_data <= 1'b0;
            for (int i = 0; i < TLB_ENTRIES; i++) begin
                itlb[i] <= '0;
                dtlb[i] <= '0;
            end
        end else if (sfence_vma) begin
            ptw_state <= PTW_IDLE;
            for (int i = 0; i < TLB_ENTRIES; i++) begin
                itlb[i].valid <= 1'b0;
                dtlb[i].valid <= 1'b0;
            end
        end else begin
            case (ptw_state)
                PTW_IDLE: begin
                    if (need_d_walk) begin
                        ptw_state     <= PTW_WALK;
                        ptw_is_data   <= 1'b1;
                        ptw_vpn       <= dmem_vaddr[38:12];
                        ptw_level     <= 2'd2;
                        ptw_table_ppn <= satp[43:0];
                    end else if (need_if_walk) begin
                        ptw_state     <= PTW_WALK;
                        ptw_is_data   <= 1'b0;
                        ptw_vpn       <= if_vaddr[38:12];
                        ptw_level     <= 2'd2;
                        ptw_table_ppn <= satp[43:0];
                    end
                end

                PTW_WALK: begin
                    if (pte_invalid) begin
                        ptw_state     <= PTW_FAULT;
                        fault_is_data <= ptw_is_data;
                    end else if (pte_is_leaf) begin
                        if (superpage_misaligned) begin
                            ptw_state     <= PTW_FAULT;
                            fault_is_data <= ptw_is_data;
                        end else begin
                            if (ptw_is_data) begin
                                dtlb[ptw_vpn[12 + IDX_BITS - 1 : 12]] <= new_tlb_entry;
                            end else begin
                                itlb[ptw_vpn[12 + IDX_BITS - 1 : 12]] <= new_tlb_entry;
                            end
                            ptw_state <= PTW_DONE;
                        end
                    end else begin
                        if (ptw_level == 2'd0) begin
                            ptw_state     <= PTW_FAULT;
                            fault_is_data <= ptw_is_data;
                        end else begin
                            ptw_level     <= ptw_level - 2'd1;
                            ptw_table_ppn <= pte_ppn;
                        end
                    end
                end

                PTW_DONE: begin
                    ptw_state <= PTW_IDLE;
                end

                PTW_FAULT: begin
                    ptw_state <= PTW_IDLE;
                end

                default: ptw_state <= PTW_IDLE;
            endcase
        end
    end

    // Output Translated Physical Addresses & Page Fault Signals
    always_comb begin
        if_paddr        = if_vaddr;
        if_page_fault   = 1'b0;
        dmem_paddr      = dmem_vaddr;
        dmem_page_fault = 1'b0;

        if (ptw_state == PTW_FAULT) begin
            if (fault_is_data) dmem_page_fault = 1'b1;
            else               if_page_fault   = 1'b1;
        end else begin
            if (if_xlate_en) begin
                if (!if_canon_ok) begin
                    if_page_fault = 1'b1;
                end else if (if_hit) begin
                    if_paddr      = make_paddr(if_entry.ppn, if_entry.level, if_vaddr[29:0]);
                    if_page_fault = !check_perms(
                        if_entry.u, if_entry.x, if_entry.w, if_entry.r, if_entry.a, if_entry.d,
                        if_eff_priv, 1'b1, 1'b0
                    );
                end
            end

            if (d_xlate_en) begin
                if (!d_canon_ok) begin
                    dmem_page_fault = 1'b1;
                end else if (d_hit) begin
                    dmem_paddr      = make_paddr(d_entry.ppn, d_entry.level, dmem_vaddr[29:0]);
                    dmem_page_fault = !check_perms(
                        d_entry.u, d_entry.x, d_entry.w, d_entry.r, d_entry.a, d_entry.d,
                        d_eff_priv, 1'b0, dmem_we_in
                    );
                end
            end
        end
    end

endmodule
