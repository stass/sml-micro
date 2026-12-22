/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP firmware's sections, in the memories alif_hp.ld gives.  ITCM holds
 * one contiguous load image from address 0: the vector table, where the core
 * reads it at every reset, the code, and the initial contents of what startup
 * copies to DTCM.  DTCM holds, from its start: read-only and initialized data
 * (one range, so one copy loads both), zeroed data, data startup leaves alone,
 * the fault handler's stack and the main stack.  No data section is placed in ITCM but as the load image
 * startup copies.
 *
 * The link fails when a placement leaves its memory (the linker's region
 * check) or two share a byte (its overlap check).  Sections the script
 * does not name are refused by the linker (--orphan-handling=error).
 */

/* The main stack: a fixed size, its limit in MSPLIM (startup.c). */
SMLM_ALIF_HP_STACK_BYTES = 8K;
/* The stack the fault record is written on. */
SMLM_ALIF_HP_FAULT_STACK_BYTES = 1K;

/* The image's one table: the firmware's, or else the port library's. */
EXTERN(smlm_alif_hp_vectors)

SECTIONS
{
	.vectors : {
		KEEP(*(.vectors))
	} > ITCM
	ASSERT(ADDR(.vectors) == 0 && smlm_alif_hp_vectors == 0,
	    "smlm_alif_hp_vectors is not at the base of ITCM")

	/*
	 * The start's test: its sled, which runs into its entry, at the same
	 * address in each of its images.
	 */
	.text : {
		KEEP(*(.text.start.sled))
		*(.text.start.entry)
		*(.text .text.*)
	} > ITCM

	/*
	 * Read-only and initialized data, apart so that the ELF says which is
	 * constant, and side by side in both memories so that one copy loads
	 * them.
	 */
	.rodata : ALIGN(8) {
		smlm_alif_hp_data_start = .;
		*(.rodata .rodata.*)
		. = ALIGN(8);
	} > DTCM AT > ITCM
	.data : ALIGN(8) {
		*(.data .data.*)
		. = ALIGN(4);
		smlm_alif_hp_data_end = .;
	} > DTCM AT > ITCM
	smlm_alif_hp_data_load = LOADADDR(.rodata);
	ASSERT(LOADADDR(.data) - LOADADDR(.rodata) == ADDR(.data) - ADDR(.rodata),
	    "read-only and initialized data lie apart in the load image")

	.bss (NOLOAD) : ALIGN(4) {
		smlm_alif_hp_bss_start = .;
		*(.bss .bss.* COMMON)
		. = ALIGN(4);
		smlm_alif_hp_bss_end = .;
	} > DTCM

	/* What startup leaves alone, so it outlives a re-entry of its path. */
	.noinit (NOLOAD) : ALIGN(8) {
		*(.noinit .noinit.*)
	} > DTCM

	.fault_stack (NOLOAD) : ALIGN(8) {
		smlm_alif_hp_fault_stack_limit = .;
		. += SMLM_ALIF_HP_FAULT_STACK_BYTES;
		smlm_alif_hp_fault_stack_top = .;
	} > DTCM

	.stack (NOLOAD) : ALIGN(8) {
		smlm_alif_hp_stack_limit = .;
		. += SMLM_ALIF_HP_STACK_BYTES;
		smlm_alif_hp_stack_top = .;
	} > DTCM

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
