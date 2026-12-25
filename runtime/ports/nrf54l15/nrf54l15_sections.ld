/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15 firmware's sections, in the memory a script before this
 * one gives (nrf54l15.ld).  The core starts in Secure state with the SAU
 * off, so every address is secure.  The vector table is at address 0,
 * where the core reads it at reset; code, constants and the load image
 * of initialized data follow it in RRAM, which no firmware path
 * programs.  RAM holds, from its start: the interpreter's loop and the dma
 * arena, initialized data (both copied there at reset, so a soft reset
 * starts as power-on does; the arena is not),
 * zeroed data, what reset neither copies nor clears, the fault handler's
 * stack, the main stack, and the normal arena to RAM's end.  The fault
 * stack lies below the main stack, which the HardFault handler's switch
 * relies on.
 *
 * The link fails when a placement leaves its range: code and constants
 * outside RRAM; anything in RAM outside the linked extent or inside a
 * reserved range, the key management unit's push area or the
 * coprocessor's saved context; or two placements sharing a byte.
 * Sections the script does not name are refused by the linker
 * (--orphan-handling=error).
 */

/* RRAM's end, the key push area's end and the saved context's start. */
SMLM_NRF54L15_RRAM_END = 0x0017D000;
SMLM_NRF54L15_KEY_PUSH_END = 0x20000060;
SMLM_NRF54L15_CONTEXT_START = 0x2003FE00;
/* The saved context's start, for a test of the RAM above the link. */
smlm_nrf54l15_context_start = SMLM_NRF54L15_CONTEXT_START;

/*
 * The stacks: fixed sizes, the main stack's limit in MSPLIM (startup.c).
 * Each is the largest whole-program bound of the firmwares (the .stack
 * report beside each ELF) rounded up to 512 bytes; the build fails when a
 * firmware's bound exceeds its stack.
 */
SMLM_NRF54L15_STACK_BYTES = 3584;
SMLM_NRF54L15_FAULT_STACK_BYTES = 1K;

/* The most RAM that the interpreter's loop and its table may take. */
SMLM_NRF54L15_LOOP_BYTES = 10752;

/* A firmware without a device of its own takes its interrupt as a fault. */
PROVIDE(smlm_nrf54l15_device_irq = smlm_hard_fault);

ENTRY(smlm_nrf54l15_reset)

SECTIONS
{
	.vectors : {
		KEEP(*(.vectors))
	} > RRAM
	ASSERT(ADDR(.vectors) == 0, "the vector table is not at address 0")

	.text : {
		*(.text .text.*)
	} > RRAM

	.rodata : {
		*(.rodata .rodata.*)
	} > RRAM

	/*
	 * The loop of the interpreter and its table, which run from RAM so
	 * that the code cache is left to everything else, side by side in both
	 * memories so that one copy loads them.  They fill whole regions of
	 * the memory protection unit, 32 bytes each, and lie below the dma
	 * arena, since a transfer that overruns its buffer goes upward.
	 */
	.loop : ALIGN(32) {
		*(.smlm_loop)
		. = ALIGN(4);
	} > RAM AT > RRAM
	.loop_table : ALIGN(4) {
		*(.smlm_loop_table)
		. = ALIGN(32);
		smlm_nrf54l15_loop_end = .;
	} > RAM AT > RRAM
	/* A place to copy to, not code whose address is taken. */
	smlm_nrf54l15_loop_start = ABSOLUTE(ADDR(.loop));
	smlm_nrf54l15_loop_load = LOADADDR(.loop);
	ASSERT(LOADADDR(.loop_table) - LOADADDR(.loop) ==
	    ADDR(.loop_table) - ADDR(.loop),
	    "the interpreter's loop and its table lie apart in the load image")
	ASSERT(smlm_nrf54l15_loop_end - smlm_nrf54l15_loop_start <=
	    SMLM_NRF54L15_LOOP_BYTES,
	    "the interpreter's loop takes more RAM than the port gives it")

	/*
	 * The runtime keeps no mutable static state: its writable sections
	 * are gathered here and must be empty.
	 */
	.smlm_runtime_writable (NOLOAD) : {
		*libsmlmicro*.a:*(.data .data.* .bss .bss.* COMMON .tdata .tdata.* .tbss .tbss.* .noinit .noinit.*)
	} > RAM
	ASSERT(SIZEOF(.smlm_runtime_writable) == 0,
	    "the runtime archive holds writable static data")

	.dma (NOLOAD) : ALIGN(8) {
		/* The RAM that a device's transfer may reach starts here. */
		smlm_nrf54l15_ram_start = .;
		smlm_nrf54l15_dma_start = .;
		. += DEFINED(SMLM_NRF54L15_DMA_BYTES) ? SMLM_NRF54L15_DMA_BYTES : 0;
		smlm_nrf54l15_dma_end = .;
	} > RAM

	.data : ALIGN(4) {
		smlm_nrf54l15_data_start = .;
		*(.data .data.*)
		. = ALIGN(4);
		smlm_nrf54l15_data_end = .;
	} > RAM AT > RRAM
	smlm_nrf54l15_data_load = LOADADDR(.data);

	.bss (NOLOAD) : ALIGN(4) {
		smlm_nrf54l15_bss_start = .;
		*(.bss .bss.* COMMON)
		. = ALIGN(4);
		smlm_nrf54l15_bss_end = .;
	} > RAM

	/*
	 * What reset neither copies nor clears: it survives a soft reset and
	 * holds garbage at power-on, so a firmware marks what it keeps there.
	 */
	.noinit (NOLOAD) : ALIGN(4) {
		*(.noinit .noinit.*)
	} > RAM

	.fault_stack (NOLOAD) : ALIGN(8) {
		smlm_nrf54l15_fault_stack_limit = .;
		. += SMLM_NRF54L15_FAULT_STACK_BYTES;
		smlm_nrf54l15_fault_stack_top = .;
	} > RAM

	.stack (NOLOAD) : ALIGN(8) {
		smlm_nrf54l15_stack_limit = .;
		. += SMLM_NRF54L15_STACK_BYTES;
		smlm_nrf54l15_stack_top = .;
	} > RAM

	.normal (NOLOAD) : ALIGN(8) {
		smlm_nrf54l15_normal_start = .;
		. = ORIGIN(RAM) + LENGTH(RAM);
		smlm_nrf54l15_normal_end = .;
		smlm_nrf54l15_ram_end = .;
	} > RAM

	/DISCARD/ : {
		*(.ARM.exidx .ARM.exidx.* .ARM.extab .ARM.extab.*)
	}

	/* What is never loaded: the build's attributes, symbols and debug data. */
	.ARM.attributes 0 : { *(.ARM.attributes) }
	.comment 0 : { *(.comment) }
	.stack_sizes 0 : { *(.stack_sizes) }
	.debug_abbrev 0 : { *(.debug_abbrev) }
	.debug_addr 0 : { *(.debug_addr) }
	.debug_aranges 0 : { *(.debug_aranges) }
	.debug_frame 0 : { *(.debug_frame) }
	.debug_info 0 : { *(.debug_info) }
	.debug_line 0 : { *(.debug_line) }
	.debug_line_str 0 : { *(.debug_line_str) }
	.debug_loclists 0 : { *(.debug_loclists) }
	.debug_rnglists 0 : { *(.debug_rnglists) }
	.debug_str 0 : { *(.debug_str) }
	.symtab 0 : { *(.symtab) }
	.strtab 0 : { *(.strtab) }
	.shstrtab 0 : { *(.shstrtab) }
	.debug_str_offsets 0 : { *(.debug_str_offsets) }
}

/* Code and constants, and the load image of data, end within RRAM. */
ASSERT(LOADADDR(.data) + SIZEOF(.data) <= SMLM_NRF54L15_RRAM_END,
    "code, constants or initialized data end past RRAM")

/* RAM's placements, in order, lie past the key push area ... */
ASSERT(smlm_nrf54l15_loop_start >= SMLM_NRF54L15_KEY_PUSH_END,
    "a RAM placement lies in the key management unit's push area")
/* ... and short of the coprocessor's saved context. */
ASSERT(smlm_nrf54l15_ram_end <= SMLM_NRF54L15_CONTEXT_START,
    "a RAM placement lies in the coprocessor's saved context")
/* No two share a byte. */
ASSERT(smlm_nrf54l15_loop_end <= smlm_nrf54l15_ram_start &&
    smlm_nrf54l15_ram_start <= smlm_nrf54l15_dma_start &&
    smlm_nrf54l15_dma_end <= smlm_nrf54l15_data_start &&
    smlm_nrf54l15_data_end <= smlm_nrf54l15_bss_start &&
    smlm_nrf54l15_bss_end <= ADDR(.noinit) &&
    ADDR(.noinit) + SIZEOF(.noinit) <= smlm_nrf54l15_fault_stack_limit &&
    smlm_nrf54l15_fault_stack_top <= smlm_nrf54l15_stack_limit &&
    smlm_nrf54l15_stack_top <= smlm_nrf54l15_normal_start &&
    smlm_nrf54l15_normal_start <= smlm_nrf54l15_normal_end,
    "two RAM placements share a byte")
