/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040 firmware's memory.  The image is stored in flash: the stage 2
 * in its first 256 bytes, then the vector table, where the stage 2 points
 * VTOR, then the startup code that runs from flash (startup.c, phases 1 and
 * 2), then a copy of everything else, which phase 2 copies to SRAM.
 *
 * SRAM, from its start: the main stack, growing down toward 0x20000000,
 * below which the MPU makes 16 MB inaccessible; the code, read-only and
 * initialized data copied from flash; the zero-initialized data.  The last
 * two 4 KB banks are not the firmware's: the boot ROM's USB loader keeps
 * its stack at the top of the last one, and the one below holds the
 * witness (rp2040.h), which no start clears.
 */

ENTRY(smlm_rp2040_reset)

/*
 * The stack's size, SMLM_RP2040_STACK_BYTES, is the link's argument
 * (--defsym); the firmware's link check holds its static bound to it.
 */

MEMORY {
	FLASH (rx) : ORIGIN = 0x10000000, LENGTH = 8M
	SRAM (rwx) : ORIGIN = 0x20000000, LENGTH = 256K
	WITNESS (rw) : ORIGIN = 0x20040000, LENGTH = 4K
}

SECTIONS {
	.boot2 : {
		KEEP(*(.boot2))
	} >FLASH
	ASSERT(SIZEOF(.boot2) == 256, "the stage 2 must be 256 bytes")

	.vectors : {
		KEEP(*(.vectors))
	} >FLASH

	.boot : {
		*(.boot .boot.*)
	} >FLASH

	.stack (NOLOAD) : ALIGN(8) {
		. += SMLM_RP2040_STACK_BYTES;
		smlm_rp2040_stack_top = .;
	} >SRAM
	ASSERT(ADDR(.stack) == ORIGIN(SRAM),
	    "the stack must take the lowest addresses of SRAM")

	.sram : ALIGN(4) {
		smlm_rp2040_sram_start = .;
		*(.text .text.* .time_critical .time_critical.*)
		*(.rodata .rodata.*)
		*(.data .data.*)
		. = ALIGN(4);
		smlm_rp2040_sram_end = .;
	} >SRAM AT>FLASH
	smlm_rp2040_sram_load = LOADADDR(.sram);

	.bss (NOLOAD) : ALIGN(4) {
		smlm_rp2040_bss_start = .;
		*(.bss .bss.* COMMON)
		. = ALIGN(4);
		smlm_rp2040_bss_end = .;
	} >SRAM

	.witness (NOLOAD) : {
		KEEP(*(.witness))
	} >WITNESS
	ASSERT(smlm_rp2040_witness == ORIGIN(WITNESS),
	    "the witness must start the witness bank")

	/*
	 * What the loader does not load.  Every other section must have its
	 * place above: the link refuses one with none, which would otherwise
	 * land in flash, where nothing copies it to SRAM.
	 */
	.comment 0 : { *(.comment) }
	.ARM.attributes 0 : { *(.ARM.attributes) }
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
	.debug_str_offsets 0 : { *(.debug_str_offsets) }
	.symtab 0 : { *(.symtab) }
	.shstrtab 0 : { *(.shstrtab) }
	.strtab 0 : { *(.strtab) }

	/DISCARD/ : {
		*(.ARM.exidx*)
	}
}
