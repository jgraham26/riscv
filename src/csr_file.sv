`timescale 1ns/1ps

module csr_file (
    input  logic        clk,
    input  logic        rst_n,

    // CSR Instruction Interface (from EX stage)
    input  logic        csr_en,
    input  logic [1:0]  csr_op,        // 01: RW, 10: RS, 11: RC
    input  logic [11:0] csr_addr,
    input  logic [63:0] csr_wdata,
    input  logic [4:0]  rs1_uimm,
    output logic [63:0] csr_rdata,
    output logic        csr_illegal,

    // Hardware Interrupt Inputs (CLINT / PLIC)
    input  logic        mtip_in,       // Machine Timer Interrupt Pending
    input  logic        msip_in,       // Machine Software Interrupt Pending
    input  logic        seip_in,       // Supervisor External Interrupt Pending (PLIC)

    // Synchronous / Asynchronous Trap Entry Interface
    input  logic        trap_taken,
    input  logic [63:0] trap_pc,
    input  logic [63:0] trap_cause,
    input  logic [63:0] trap_val,

    // Trap Return Interfaces
    input  logic        mret_taken,
    input  logic        sret_taken,

    // Architectural State & Trap Routing Outputs
    output logic [1:0]  priv_mode,
    output logic [63:0] trap_vector,
    output logic [63:0] epc_out,
    output logic [63:0] satp_out,
    output logic [63:0] mstatus_out,
    output logic        irq_pending,
    output logic [63:0] irq_cause
);
    localparam logic [1:0] PRIV_U = 2'b00;
    localparam logic [1:0] PRIV_S = 2'b01;
    localparam logic [1:0] PRIV_M = 2'b11;

    // Supervisor CSR Addresses
    localparam logic [11:0] CSR_SSTATUS    = 12'h100;
    localparam logic [11:0] CSR_SIE        = 12'h104;
    localparam logic [11:0] CSR_STVEC      = 12'h105;
    localparam logic [11:0] CSR_SCOUNTEREN = 12'h106;
    localparam logic [11:0] CSR_SSCRATCH   = 12'h140;
    localparam logic [11:0] CSR_SEPC       = 12'h141;
    localparam logic [11:0] CSR_SCAUSE     = 12'h142;
    localparam logic [11:0] CSR_STVAL      = 12'h143;
    localparam logic [11:0] CSR_SIP        = 12'h144;
    localparam logic [11:0] CSR_SATP       = 12'h180;

    // Machine CSR Addresses
    localparam logic [11:0] CSR_MSTATUS    = 12'h300;
    localparam logic [11:0] CSR_MISA       = 12'h301;
    localparam logic [11:0] CSR_MEDELEG    = 12'h302;
    localparam logic [11:0] CSR_MIDELEG    = 12'h303;
    localparam logic [11:0] CSR_MIE        = 12'h304;
    localparam logic [11:0] CSR_MTVEC      = 12'h305;
    localparam logic [11:0] CSR_MCOUNTEREN = 12'h306;
    localparam logic [11:0] CSR_MSCRATCH   = 12'h340;
    localparam logic [11:0] CSR_MEPC       = 12'h341;
    localparam logic [11:0] CSR_MCAUSE     = 12'h342;
    localparam logic [11:0] CSR_MTVAL      = 12'h343;
    localparam logic [11:0] CSR_MIP        = 12'h344;
    localparam logic [11:0] CSR_MCYCLE     = 12'hB00;
    localparam logic [11:0] CSR_MINSTRET   = 12'hB02;
    localparam logic [11:0] CSR_MVENDORID  = 12'hF11;
    localparam logic [11:0] CSR_MARCHID    = 12'hF12;
    localparam logic [11:0] CSR_MIMPID     = 12'hF13;
    localparam logic [11:0] CSR_MHARTID    = 12'hF14;

    // sstatus writable/visible mask: SIE(1), SPIE(5), UBE(6), SPP(8), SUM(18), MXR(19)
    localparam logic [63:0] SSTATUS_WMASK  = 64'h0000_0000_000C_0162;
    localparam logic [63:0] SSTATUS_RMASK  = 64'h0000_0003_000C_0162; // Includes UXL[33:32]
    // Delegatable S-mode interrupts: SSIP(1), STIP(5), SEIP(9)
    localparam logic [63:0] S_INT_MASK     = 64'h0000_0000_0000_0222;
    // M-mode software-writable mip bits: SSIP(1), STIP(5), SEIP(9)
    localparam logic [63:0] MIP_SW_MASK    = 64'h0000_0000_0000_0222;
    // Do not allow delegating M-mode ECALL (bit 11)
    localparam logic [63:0] MEDELEG_MASK   = 64'h0000_0000_0000_F7FF;

    // Architectural CSR Registers
    logic [63:0] mstatus, medeleg, mideleg, mie, mtvec, mcounteren;
    logic [63:0] mscratch, mepc, mcause, mtval, mip_sw;
    logic [63:0] stvec, scounteren, sscratch, sepc, scause, stval, satp;
    logic [63:0] mcycle;
    logic        trap_to_s;

    // Effective MIP combines hardware pins (MSIP=3, MTIP=7, external SEIP=9) + SW-injected bits
    wire [63:0] eff_mip = mip_sw |
                          {54'd0, seip_in, 1'b0, mtip_in, 3'd0, msip_in, 3'd0};

    assign satp_out    = satp;
    assign mstatus_out = mstatus;

    // Privilege & Read-Only Checks
    wire priv_ok   = (priv_mode >= csr_addr[9:8]);
    wire is_ro_csr = (csr_addr[11:10] == 2'b11);
    wire will_write = csr_en && ((csr_op == 2'b01) || (rs1_uimm != 5'd0));

    // Combinational CSR Read Mux
    logic csr_addr_valid;
    always_comb begin
        csr_rdata      = 64'd0;
        csr_addr_valid = 1'b1;

        case (csr_addr)
            // Supervisor CSRs
            CSR_SSTATUS:    csr_rdata = mstatus & SSTATUS_RMASK;
            CSR_SIE:        csr_rdata = mie & mideleg;
            CSR_STVEC:      csr_rdata = stvec;
            CSR_SCOUNTEREN: csr_rdata = scounteren;
            CSR_SSCRATCH:   csr_rdata = sscratch;
            CSR_SEPC:       csr_rdata = sepc;
            CSR_SCAUSE:     csr_rdata = scause;
            CSR_STVAL:      csr_rdata = stval;
            CSR_SIP:        csr_rdata = eff_mip & mideleg;
            CSR_SATP:       csr_rdata = satp;

            // Machine CSRs
            CSR_MSTATUS:    csr_rdata = mstatus;
            CSR_MISA:       csr_rdata = 64'h8000_0000_0014_1105; // RV64IMAC + S + U
            CSR_MEDELEG:    csr_rdata = medeleg;
            CSR_MIDELEG:    csr_rdata = mideleg;
            CSR_MIE:        csr_rdata = mie;
            CSR_MTVEC:      csr_rdata = mtvec;
            CSR_MCOUNTEREN: csr_rdata = mcounteren;
            CSR_MSCRATCH:   csr_rdata = mscratch;
            CSR_MEPC:       csr_rdata = mepc;
            CSR_MCAUSE:     csr_rdata = mcause;
            CSR_MTVAL:      csr_rdata = mtval;
            CSR_MIP:        csr_rdata = eff_mip;
            CSR_MCYCLE,
            CSR_MINSTRET:   csr_rdata = mcycle;
            CSR_MVENDORID,
            CSR_MARCHID,
            CSR_MIMPID,
            CSR_MHARTID:    csr_rdata = 64'd0;

            default:        csr_addr_valid = 1'b0;
        endcase
    end

    // TVM (mstatus[20]) traps S-mode accesses to satp
    wire tvm_trap = (priv_mode == PRIV_S) && mstatus[20] && (csr_addr == CSR_SATP);

    assign csr_illegal = csr_en && (!priv_ok || !csr_addr_valid || (is_ro_csr && will_write) || tvm_trap);

    // Compute CSR Write Value
    logic [63:0] new_csr_val;
    always_comb begin
        case (csr_op)
            2'b01:   new_csr_val = csr_wdata;
            2'b10:   new_csr_val = csr_rdata | csr_wdata;
            2'b11:   new_csr_val = csr_rdata & ~csr_wdata;
            default: new_csr_val = csr_rdata;
        endcase
    end

    // =========================================================================
    // Interrupt Priority & Delegation Evaluation (M-mode vs S-mode)
    // =========================================================================
    wire [63:0] enabled_irqs = eff_mip & mie;
    wire [63:0] m_irqs       = enabled_irqs & ~mideleg;
    wire [63:0] s_irqs       = enabled_irqs &  mideleg;

    // M-mode interrupts preempt U/S unconditionally, and M-mode when mstatus.MIE (bit 3) is 1
    wire m_irq_en = (priv_mode < PRIV_M) || mstatus[3];
    // S-mode interrupts preempt U unconditionally, and S-mode when mstatus.SIE (bit 1) is 1; never preempt M
    wire s_irq_en = (priv_mode == PRIV_U) || ((priv_mode == PRIV_S) && mstatus[1]);

    wire take_m_irq = m_irq_en && (m_irqs != 64'd0);
    wire take_s_irq = !take_m_irq && s_irq_en && (s_irqs != 64'd0);

    assign irq_pending = take_m_irq || take_s_irq;

    // Priority order per RISC-V Privileged Spec: MEI(11) > MSI(3) > MTI(7) > SEI(9) > SSI(1) > STI(5)
    always_comb begin
        if (take_m_irq) begin
            if (m_irqs[11])      irq_cause = 64'h8000_0000_0000_000B;
            else if (m_irqs[3])  irq_cause = 64'h8000_0000_0000_0003;
            else if (m_irqs[7])  irq_cause = 64'h8000_0000_0000_0007;
            else if (m_irqs[9])  irq_cause = 64'h8000_0000_0000_0009;
            else if (m_irqs[1])  irq_cause = 64'h8000_0000_0000_0001;
            else                 irq_cause = 64'h8000_0000_0000_0005;
        end else begin
            if (s_irqs[9])       irq_cause = 64'h8000_0000_0000_0009;
            else if (s_irqs[1])  irq_cause = 64'h8000_0000_0000_0001;
            else                 irq_cause = 64'h8000_0000_0000_0005;
        end
    end

    // Determine whether active trap routes to S-mode or M-mode
    wire trap_is_irq = trap_cause[63];
    assign trap_to_s = (priv_mode < PRIV_M) && (
        trap_is_irq ? mideleg[trap_cause[5:0]] : medeleg[trap_cause[5:0]]
    );

    // Target Trap Vector (supports Direct [1:0]==00 and Vectored [1:0]==01 modes)
    wire [63:0] active_tvec = trap_to_s ? stvec : mtvec;
    assign trap_vector = (active_tvec[1:0] == 2'b01 && trap_is_irq)
                         ? ({active_tvec[63:2], 2'b00} + {56'd0, trap_cause[5:0], 2'b00})
                         : {active_tvec[63:2], 2'b00};

    assign epc_out = sret_taken ? sepc : mepc;

    // Sequential CSR State Updates
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            priv_mode  <= PRIV_M;
            mstatus    <= 64'h0000_000A_0000_0000; // SXL=2 (64-bit), UXL=2 (64-bit)
            medeleg    <= 64'd0;
            mideleg    <= 64'd0;
            mie        <= 64'd0;
            mtvec      <= 64'd0;
            mcounteren <= 64'd0;
            mscratch   <= 64'd0;
            mepc       <= 64'd0;
            mcause     <= 64'd0;
            mtval      <= 64'd0;
            mip_sw     <= 64'd0;
            stvec      <= 64'd0;
            scounteren <= 64'd0;
            sscratch   <= 64'd0;
            sepc       <= 64'd0;
            scause     <= 64'd0;
            stval      <= 64'd0;
            satp       <= 64'd0;
            mcycle     <= 64'd0;
        end else begin
            mcycle <= mcycle + 64'd1;

            if (trap_taken) begin
                if (trap_to_s) begin
                    // Enter Supervisor Mode
                    priv_mode  <= PRIV_S;
                    sepc       <= trap_pc;
                    scause     <= trap_cause;
                    stval      <= trap_val;
                    mstatus[8] <= priv_mode[0]; // SPP <= previous priv (0=U, 1=S)
                    mstatus[5] <= mstatus[1];   // SPIE <= SIE
                    mstatus[1] <= 1'b0;         // SIE <= 0
                end else begin
                    // Enter Machine Mode
                    priv_mode     <= PRIV_M;
                    mepc          <= trap_pc;
                    mcause        <= trap_cause;
                    mtval         <= trap_val;
                    mstatus[12:11]<= priv_mode;  // MPP <= previous priv
                    mstatus[7]    <= mstatus[3]; // MPIE <= MIE
                    mstatus[3]    <= 1'b0;       // MIE <= 0
                end
            end else if (mret_taken) begin
                priv_mode     <= mstatus[12:11];
                mstatus[3]    <= mstatus[7];     // MIE <= MPIE
                mstatus[7]    <= 1'b1;           // MPIE <= 1
                mstatus[12:11]<= PRIV_U;         // MPP <= U
            end else if (sret_taken) begin
                priv_mode     <= {1'b0, mstatus[8]};
                mstatus[1]    <= mstatus[5];     // SIE <= SPIE
                mstatus[5]    <= 1'b1;           // SPIE <= 1
                mstatus[8]    <= 1'b0;           // SPP <= U
            end else if (will_write && !csr_illegal) begin
                case (csr_addr)
                    // Supervisor CSRs
                    CSR_SSTATUS:    mstatus    <= (mstatus & ~SSTATUS_WMASK) | (new_csr_val & SSTATUS_WMASK);
                    CSR_SIE:        mie        <= (mie & ~mideleg) | (new_csr_val & mideleg);
                    CSR_STVEC:      stvec      <= new_csr_val;
                    CSR_SCOUNTEREN: scounteren <= {32'd0, new_csr_val[31:0]};
                    CSR_SSCRATCH:   sscratch   <= new_csr_val;
                    CSR_SEPC:       sepc       <= {new_csr_val[63:1], 1'b0};
                    CSR_SCAUSE:     scause     <= new_csr_val;
                    CSR_STVAL:      stval      <= new_csr_val;
                    CSR_SIP:        mip_sw     <= (mip_sw & ~(mideleg & 64'h2)) | (new_csr_val & mideleg & 64'h2);
                    CSR_SATP:       satp       <= new_csr_val;

                    // Machine CSRs
                    CSR_MSTATUS:    mstatus    <= {28'd0, 4'b1010, new_csr_val[31:0]}; // Keep SXL=2, UXL=2
                    CSR_MEDELEG:    medeleg    <= new_csr_val & MEDELEG_MASK;
                    CSR_MIDELEG:    mideleg    <= new_csr_val & S_INT_MASK;
                    CSR_MIE:        mie        <= new_csr_val;
                    CSR_MTVEC:      mtvec      <= new_csr_val;
                    CSR_MCOUNTEREN: mcounteren <= {32'd0, new_csr_val[31:0]};
                    CSR_MSCRATCH:   mscratch   <= new_csr_val;
                    CSR_MEPC:       mepc       <= {new_csr_val[63:1], 1'b0};
                    CSR_MCAUSE:     mcause     <= new_csr_val;
                    CSR_MTVAL:      mtval      <= new_csr_val;
                    CSR_MIP:        mip_sw     <= new_csr_val & MIP_SW_MASK;
                    default: ;
                endcase
            end
        end
    end

endmodule
