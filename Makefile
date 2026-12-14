# --- Tool Configuration ---
VERILATOR    ?= verilator
GTKWAVE      ?= gtkwave
RISCV_PREFIX ?= riscv64-unknown-elf-
GCC          := $(RISCV_PREFIX)gcc
OBJCOPY      := $(RISCV_PREFIX)objcopy
HEXDUMP      := hexdump

# --- Directories & Files ---
SRC_DIR      := src
SW_DIR       := sw
BUILD_DIR    := build
OBJ_DIR      := $(BUILD_DIR)/obj_dir

TOP_MODULE   := tb_riscv_core
SV_SRCS      := $(wildcard $(SRC_DIR)/*.sv)
SIM_BIN      := $(OBJ_DIR)/V$(TOP_MODULE)

C_SRCS       := $(SW_DIR)/crt0.S $(SW_DIR)/main.c
ELF_OUT      := $(BUILD_DIR)/kernel.elf
RAW_BIN      := $(BUILD_DIR)/kernel.bin
HEX_FILE     := $(BUILD_DIR)/program.hex
WAVE_FILE    := $(BUILD_DIR)/wave.vcd

CFLAGS		 := -march=rv64imac_zicsr_zifencei -mabi=lp64 -mcmodel=medany -O2 -ffreestanding -nostdlib -nostartfiles -Wall
LDFLAGS      := -T $(SW_DIR)/link.ld -lgcc
VFLAGS       := --binary --trace -j 0 -Wall --Mdir $(OBJ_DIR) --top $(TOP_MODULE)

.PHONY: all sim lint wave clean

all: sim

lint:
	$(VERILATOR) --lint-only -Wall $(SV_SRCS)

$(HEX_FILE): $(C_SRCS) $(SW_DIR)/link.ld | $(BUILD_DIR)
	$(GCC) $(CFLAGS) $(C_SRCS) $(LDFLAGS) -o $(ELF_OUT)
	$(OBJCOPY) -O binary $(ELF_OUT) $(RAW_BIN)
	# Pad binary to an 8-byte boundary so hexdump outputs complete 64-bit words
	truncate -s %8 $(RAW_BIN)
	$(HEXDUMP) -v -e '1/8 "%016x\n"' $(RAW_BIN) > $@

$(SIM_BIN): $(SV_SRCS) | $(BUILD_DIR)
	$(VERILATOR) $(VFLAGS) $(SV_SRCS)

sim: $(SIM_BIN) $(HEX_FILE)
	cd $(BUILD_DIR) && ./obj_dir/V$(TOP_MODULE) +HEX=program.hex

wave: $(WAVE_FILE)
	$(GTKWAVE) $(WAVE_FILE) &

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

clean:
	rm -rf $(BUILD_DIR)