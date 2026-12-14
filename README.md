# RISC-V Core Implementation

A complete RISC-V processor implementation in SystemVerilog, supporting the RV64IMAC instruction set (with Zicsr and Zifencei extensions) and SV39 virtual memory.

## Project Structure

```
.
├── src/                 # Source files (SystemVerilog)
│   ├── riscv_core.sv    # Top-level processor module
│   ├── tb_riscv_core.sv # Top-level Verilator testbench
│   ├── if_stage.sv      # Instruction fetch stage
│   ├── id_stage.sv      # Instruction decode stage
│   ├── ex_stage.sv      # Execute stage
│   ├── mem_stage.sv     # Memory access stage
│   ├── wb_stage.sv      # Writeback stage
│   ├── control_unit.sv  # Control logic
│   ├── hazard_unit.sv   # Hazard detection and forwarding
│   ├── regfile.sv       # Register file
│   ├── alu.sv           # Arithmetic Logic Unit
│   ├── imm_gen.sv       # Immediate generator
│   ├── branch_unit.sv   # Branch prediction unit
│   ├── mul_div_unit.sv  # Multiplier and divider
│   ├── csr_file.sv      # Control and Status Registers
│   ├── rvc_decoder.sv   # RVC (compressed instruction) decoder
│   ├── sv39_mmu.sv      # SV39 Memory Management Unit
│   ├── clint_mmio.sv    # Core Local Interruptor MMIO
│   ├── uart_mmio.sv     # UART MMIO
│   └── ram.sv           # RAM memory model
├── sw/                  # Bare-metal software and linker scripts
│   ├── crt0.S           # C runtime startup code
│   ├── link.ld          # Linker script
│   └── main.c           # Example C program
├── build/               # Generated binaries, Verilator outputs, and waveforms
├── Makefile             # Root build, compilation, and simulation automation
└── README.md            # This file
```

## Features

- **RV64IMAC Instruction Set**: 64-bit base integer ISA with Multiply/Divide (`M`), Atomic (`A`), Compressed (`C`), `Zicsr`, and `Zifencei` extensions
- **Pipelined Architecture**: Five-stage pipeline (IF, ID, EX, MEM, WB)
- **Hazard Detection**: Forwarding unit and stall detection
- **Memory Management**: SV39 page table support
- **Interrupt Handling**: CLINT (Core Local Interruptor) support
- **Peripheral Interfaces**: UART MMIO support

## Pipeline Stages

1. **IF Stage** - Instruction Fetch
2. **ID Stage** - Instruction Decode and Register Read
3. **EX Stage** - Execute and Address Calculation
4. **MEM Stage** - Memory Access
5. **WB Stage** - Writeback to Register File

## Key Components

- **ALU**: Arithmetic and logic operations
- **Control Unit**: Decodes instructions and generates control signals
- **Hazard Unit**: Manages pipeline hazards through forwarding and stalling
- **Register File**: 32x64-bit registers
- **Instruction Cache**: Simulated instruction fetch mechanism
- **MMU**: Memory Management Unit for SV39 virtual memory support
- **CSR File**: Control and Status Registers

## Prerequisites

Ensure the following tools are installed and available in your `PATH`:

- **Verilator**: For SystemVerilog linting, compilation, and binary simulation
- **RISC-V GCC Toolchain**: `riscv64-unknown-elf-gcc` and `riscv64-unknown-elf-objcopy`
- **Standard Unix Utilities**: `make`, `hexdump`, and `truncate` (GNU coreutils)
- **GTKWave** *(optional)*: For viewing VCD waveform dumps

If your RISC-V toolchain uses a different prefix (e.g., `riscv64-linux-gnu-`), override `RISCV_PREFIX` when invoking `make`:

```bash
make RISCV_PREFIX=riscv64-linux-gnu-
```

## Building and Running

All software compilation, hardware elaboration, and simulation tasks are managed from the root `Makefile`.

### Quick Start

To compile the RISC-V software, build the Verilator testbench (`tb_riscv_core`), and run the simulation in one step:

```bash
make
# or
make sim
```

### Makefile Targets

| Target | Command | Description |
| :--- | :--- | :--- |
| `all` / `sim` | `make` or `make sim` | Compiles `sw/` firmware into `build/program.hex`, builds the Verilator binary, and runs `./obj_dir/Vtb_riscv_core +HEX=program.hex` inside `build/`. |
| `lint` | `make lint` | Runs `verilator --lint-only -Wall` across all SystemVerilog files in `src/`. |
| `wave` | `make wave` | Opens `build/wave.vcd` in GTKWave in the background. |
| `clean` | `make clean` | Removes the entire `build/` directory and all generated artifacts. |

### How the Build Flow Works

1. **Software Compilation (`build/program.hex`)**:
   - `sw/crt0.S` and `sw/main.c` are compiled freestanding (`-march=rv64imac_zicsr_zifencei -mabi=lp64 -mcmodel=medany -O2 -ffreestanding -nostdlib -nostartfiles`) using `sw/link.ld` to produce `build/kernel.elf`.
   - `objcopy` extracts a raw binary (`build/kernel.bin`), `truncate -s %8` pads it to an 8-byte boundary, and `hexdump` formats it into 64-bit hex words in `build/program.hex`.
2. **Hardware Build (`build/obj_dir/Vtb_riscv_core`)**:
   - Verilator compiles all `.sv` files in `src/` with `--binary --trace -Wall` using `tb_riscv_core` as the top module.
3. **Simulation & Waveforms**:
   - The simulator executes from `build/` with `+HEX=program.hex` to load the compiled firmware into memory and writes trace output to `build/wave.vcd`.

## License

This project is available under the MIT license.