/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The HP firmware's sections, in the memories alif_hp.ld gives.  ITCM
 * holds one contiguous load image from address 0: the vector table, where
 * the core reads it at every reset, the code, and the initial contents of
 * what startup copies to DTCM.  DTCM holds, from its start: read-only and
 * initialized data (one range, so one copy loads both), zeroed data, and
 * the main stack.  Code reads its constants in DTCM, so no data section
 * runs from ITCM.
 *
 * The link fails when a placement leaves its memory (the linker's region
 * check) or two share a byte (its overlap check).  Sections the script
 * does not name are refused by the linker (--orphan-handling=error).
 */

/* The main stack: a fixed size, its limit in MSPLIM (startup.c). */
SMLM_ALIF_HP_STACK_BYTES = 8K;

SECTIONS
{
	.vectors : {
		KEEP(*(.vectors))
	} > ITCM
	ASSERT(ADDR(.vectors) == 0, "the vector table is not at the base of ITCM")

	.text : {
		*(.text .text.*)
	} > ITCM

	/*
	 * The runtime keeps no mutable static state: its writable sections
	 * are gathered here and must be empty.
	 */
	.smlm_runtime_writable (NOLOAD) : {
		*libsmlmicro.a:*(.data .data.* .bss .bss.* COMMON .tdata .tdata.* .tbss .tbss.* .noinit .noinit.*)
	} > DTCM
	ASSERT(SIZEOF(.smlm_runtime_writable) == 0,
	    "the runtime archive holds writable static data")

	.data : ALIGN(4) {
		smlm_alif_hp_data_start = .;
		*(.rodata .rodata.*)
		*(.data .data.*)
		. = ALIGN(4);
		smlm_alif_hp_data_end = .;
	} > DTCM AT > ITCM
	smlm_alif_hp_data_load = LOADADDR(.data);

	.bss (NOLOAD) : ALIGN(4) {
		smlm_alif_hp_bss_start = .;
		*(.bss .bss.* COMMON)
		. = ALIGN(4);
		smlm_alif_hp_bss_end = .;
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
