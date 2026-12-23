# Copyright (c) 2026 HsiangTW1031
# SPDX-License-Identifier: MIT
#
# Firmware of croc_pcie_soc: tests/*.c linked with Croc's start-up code
# (crt0.S), linker script (link.ld: 4 KB at 0x1000_0000, the lower two SRAM
# banks; BAR0 uses the upper two) and its peripheral library.
#
#   make            build every test into bin/<test>.{elf,dump,hex}
#   make clean
# Run inside the tool image: scripts/eda.sh make -C fw

CROC_SW ?= ../rtl/soc_platform/croc/sw

RISCV_PREFIX  ?= riscv64-unknown-elf-
CC      := $(RISCV_PREFIX)gcc
OBJDUMP := $(RISCV_PREFIX)objdump
OBJCOPY := $(RISCV_PREFIX)objcopy

ARCH    := -march=rv32i_zicsr -mabi=ilp32 -mcmodel=medany
CFLAGS  := $(ARCH) -static -std=gnu99 -Os -nostdlib -fno-builtin -ffreestanding \
           -Wall -Wextra -Wno-unused-parameter \
           -Iinclude -I$(CROC_SW)/lib/inc -I$(CROC_SW)
LDFLAGS := $(ARCH) -static -nostartfiles -nostdlib -T$(CROC_SW)/link.ld

BIN   := bin
BUILD := build

LIB_SRC := $(CROC_SW)/lib/src/uart.c $(CROC_SW)/lib/src/print.c lib/pcie_ep.c
TESTS   := $(basename $(notdir $(wildcard tests/*.c)))

all: $(TESTS:%=$(BIN)/%.hex) $(TESTS:%=$(BIN)/%.dump)

$(BIN)/%.elf: tests/%.c $(LIB_SRC) $(CROC_SW)/crt0.S include/*.h | $(BIN)
	$(CC) $(CFLAGS) $(LDFLAGS) -o $@ $(CROC_SW)/crt0.S $< $(LIB_SRC) -lgcc
	@$(RISCV_PREFIX)size $@

$(BIN)/%.dump: $(BIN)/%.elf
	$(OBJDUMP) -D -s $< > $@

# Same format as Croc's sw/Makefile (croc_vip jtag_load_hex reads it)
$(BIN)/%.hex: $(BIN)/%.elf
	$(OBJCOPY) -O verilog $< $@

$(BIN):
	mkdir -p $@

clean:
	rm -f $(BIN)/*.elf $(BIN)/*.dump $(BIN)/*.hex

.PHONY: all clean
.SECONDARY:
