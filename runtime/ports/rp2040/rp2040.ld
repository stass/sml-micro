/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040 firmware's memory.  The image is stored in flash: the stage 2
 * in its first 256 bytes, then the vector table, where the stage 2 points
 * VTOR, then the startup code that runs from flash (startup.c, phases 1 and
 * 2), then the images and schedules and the code that runs once, at the start or
 * to load an image, used where they are through the flash's cache, then a copy
 * of everything else, which phase 2 copies to SRAM.
 *
 * SRAM, from its start: the main stack, growing down toward 0x20000000,
 * below which the MPU makes 16 MB inaccessible; the code, read-only and
 * initialized data copied from flash; the zero-initialized data; and the
 * engine's arena, which takes the rest.  The last
 * two 4 KB banks are not the firmware's: the boot ROM's USB loader keeps
 * its stack at the top of the last one, and the one below holds the
 * witness (rp2040.h), which no start clears.
 */

ENTRY(smlm_rp2040_reset)

/*
 * The stack's size, SMLM_RP2040_STACK_BYTES, is the link's argument
 * (--defsym); the stack bound (arm-m/stack_bound.rb) holds it to the deepest path.
 */

MEMORY {
	FLASH (rx) : ORIGIN = 0x10000000, LENGTH = 8M
	SLOT (r) : ORIGIN = 0x10100000, LENGTH = 4K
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

	/*
	 * The ready-made firmware's identity line, past the vector table and in
	 * the first erase unit; its link check holds the place to the slot's
	 * format.  No other firmware has one.
	 */
	.identity ORIGIN(FLASH) + 0x200 : {
		KEEP(*(.identity))
	} >FLASH

	.boot : {
		*(.boot .boot.*)
	} >FLASH

	.images : ALIGN(8) {
		*(.images)
		*app_images.c.*(.rodata .rodata.*)
		*test_float_steps.c.*(.rodata .rodata.*)
		*/programs.c.*(.rodata .rodata.*)
		. = ALIGN(4);
	} >FLASH

	/*
	 * What no engine and no interrupt reaches: the code that runs at the
	 * start, once an image, or between two runs of the engine.  The build
	 * derives the list from the call graph; it is empty in the link that it
	 * derives it from.
	 */
	.load : ALIGN(4) {
		INCLUDE once_code.ld
		. = ALIGN(4);
	} >FLASH

	/*
	 * The constants that only such code reads, or that the start hands to
	 * running code in a variable, and the text of reports: derived in the same
	 * way but for the text, and read through the cache as an image is.  The
	 * board's table is named, in every link: it is an object of the firmware's own,
	 * and grows with each name and each use of a pad.  An observation and a handler
	 * read nothing of it.
	 */
	.load_constants : ALIGN(8) {
		INCLUDE once_constants.ld
		*board_*.c.*(.rodata.smlm_board .rodata.devices .rodata.units
		    .rodata..compoundliteral*)
		*(.rodata.str*)
		. = ALIGN(4);
	} >FLASH

	.stack (NOLOAD) : ALIGN(8) {
		smlm_rp2040_stack_limit = .;
		. += SMLM_RP2040_STACK_BYTES;
		smlm_rp2040_stack_top = .;
		smlm_rp2040_sram_start = .;
	} >SRAM
	ASSERT(ADDR(.stack) == ORIGIN(SRAM),
	    "the stack must take the lowest addresses of SRAM")

	/*
	 * What phase 2 copies, in one piece: code, then constants, then
	 * initialized data, each as far from the first in flash as in SRAM.
	 */
	.text : ALIGN(8) {
		*(.text .text.* .time_critical .time_critical.*)
	} >SRAM AT>FLASH
	.rodata : AT(LOADADDR(.text) + ADDR(.rodata) - ADDR(.text)) ALIGN(8) {
		*(.rodata .rodata.*)
	} >SRAM
	.data : AT(LOADADDR(.text) + ADDR(.data) - ADDR(.text)) ALIGN(8) {
		*(.data .data.*)
		. = ALIGN(4);
		smlm_rp2040_sram_end = .;
	} >SRAM
	smlm_rp2040_sram_load = LOADADDR(.text);
	ASSERT(ADDR(.text) == smlm_rp2040_sram_start,
	    "the code must start where the stack ends")
	ASSERT(LOADADDR(.data) + SIZEOF(.data) <= ORIGIN(FLASH) + LENGTH(FLASH),
	    "the image ends past the flash")

	.bss (NOLOAD) : ALIGN(4) {
		smlm_rp2040_bss_start = .;
		*(.bss .bss.* COMMON)
		. = ALIGN(4);
		smlm_rp2040_bss_end = .;
	} >SRAM

	/*
	 * The engine's arena: what is left of the banks, at least the link's
	 * argument SMLM_RP2040_ARENA_BYTES.
	 */
	smlm_rp2040_arena_start = ALIGN(ADDR(.bss) + SIZEOF(.bss), 8);
	smlm_rp2040_arena_end = ORIGIN(SRAM) + LENGTH(SRAM);
	ASSERT(smlm_rp2040_arena_start + SMLM_RP2040_ARENA_BYTES <=
	    smlm_rp2040_arena_end,
	    "the stack, code and data leave the arena less than its floor")

	.witness (NOLOAD) : {
		KEEP(*(.witness))
	} >WITNESS
	ASSERT(smlm_rp2040_witness == ORIGIN(WITNESS),
	    "the witness must start the witness bank")

	/*
	 * The erase unit of the app slot's header, erased, in the ready-made
	 * firmware alone, so that whatever installs the firmware removes the
	 * program.  The link check holds its place and size to the slot's format,
	 * and the link refuses a firmware that reaches it.
	 */
	.slot_header : {
		KEEP(*(.slot_header))
		. = ALIGN(LENGTH(SLOT));
	} >SLOT =0xffffffff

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
	.stack_sizes 0 : { *(.stack_sizes) }
	.symtab 0 : { *(.symtab) }
	.shstrtab 0 : { *(.shstrtab) }
	.strtab 0 : { *(.strtab) }

	/DISCARD/ : {
		*(.ARM.exidx*)
	}
}
