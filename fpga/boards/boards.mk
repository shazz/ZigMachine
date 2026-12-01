# BOARD=kestrel|peregrine (repo reorg Part B1, prototypes/repo_reorg/PLAN.md). Included by the Makefile.
# soc/boards.py is the same table for Python (tests/test_boards.py keeps the two in step); an unknown
# board stops here, never a silent default. Default: kestrel, so every older command builds what it did.
BOARD ?= kestrel
BOARD_DIR_kestrel   := boards/microphase_z7_7010
BOARD_DIR_peregrine := boards/microphase_z7_7020
BOARD_DIR := $(BOARD_DIR_$(BOARD))
ifeq ($(BOARD_DIR),)
$(error BOARD=$(BOARD) is not a board: kestrel or peregrine (fpga/boards/boards.mk))
endif
include $(BOARD_DIR)/board.mk
BOARD_XDC := $(BOARD_DIR)/board.xdc
# ZM-X v2 (min8u/max8u/key8/perm8) is in the board's release core when its netlist says Zmx2
# (vexgen `zmx2`): then the board's cart images turn their imports into instructions (cycles/split.mk
# ZM_ZMX2). KESTREL's core has none, so its images call the ROM's twins as before.
BOARD_ZMX2 := $(if $(findstring Zmx2,$(BOARD_CPU_CORE)),1)
# ZM-X v3 (RGB565: add565s/sub565s/avg565/scale565) the same way: a core named ...Zmx23E carries v2 AND
# v3 (vexgen `zmx3` implies `zmx2`), so both findstrings hold.
BOARD_ZMX3 := $(if $(findstring Zmx23,$(BOARD_CPU_CORE)),1)
# What the board's builds write: the SoC (soc_z7) and the release bitstream (release/).
BOARD_BUILD := build/$(BOARD)
SOC_OUT     := $(BOARD_BUILD)/soc_z7
# Every tool the Makefile runs (soc.*, tools/openxc7.sh, tools/vivado_*.sh) builds for this board.
export ZM_BOARD := $(BOARD)
export ZM_PART := $(BOARD_PART)
export ZM_DBPART := $(BOARD_DBPART)
export ZM_CHIP := $(BOARD_CHIP)
