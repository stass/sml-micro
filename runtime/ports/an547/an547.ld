/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The AN547 firmware's memory (README.md cites the map).  The core starts
 * secure with the SAU off, so every address is secure.  The vector table is
 * at address 0, the start of ITCM, where the core reads it at reset; code,
 * constants and the load image of initialized data follow it in ITCM.
 * DTCM holds initialized data, copied there at reset (startup.c) so a reset
 * that does not reload the ELF starts as power-on does, zeroed data, the
 * stack and the FAST arena.  The NORMAL arena is the SSE-300's internal
 * SRAM, which no memory protection controller guards.
 */

MEMORY
{
	ITCM (rx)  : ORIGIN = 0x00000000, LENGTH = 512K
	DTCM (rw)  : ORIGIN = 0x20000000, LENGTH = 512K
	SRAM (rw)  : ORIGIN = 0x21000000, LENGTH = 4M
}

/* The stack: a fixed size, its limit in MSPLIM (startup.c). */
SMLM_AN547_STACK_BYTES = 16K;

ENTRY(smlm_an547_reset)

SECTIONS
{
	.vectors : {
		KEEP(*(.vectors))
	} > ITCM

	.text : {
		*(.text .text.*)
	} > ITCM

	.rodata : {
		*(.rodata .rodata.*)
	} > ITCM

	/*
	 * The runtime keeps no mutable static state (docs/c-style.md): its
	 * writable sections are gathered here and must be empty.  The link
	 * check reads the archive's symbols; this reads its sections, which
	 * also covers data without a symbol.
	 */
	.smlm_runtime_writable (NOLOAD) : {
		*libsmlmicro.a:*(.data .data.* .bss .bss.* COMMON .tdata .tdata.* .tbss .tbss.* .noinit .noinit.*)
	} > ITCM
	ASSERT(SIZEOF(.smlm_runtime_writable) == 0,
	    "the runtime archive holds writable static data")

	.data : ALIGN(4) {
		smlm_an547_data_start = .;
		*(.data .data.*)
		. = ALIGN(4);
		smlm_an547_data_end = .;
	} > DTCM AT > ITCM
	smlm_an547_data_load = LOADADDR(.data);

	.bss (NOLOAD) : ALIGN(4) {
		smlm_an547_bss_start = .;
		*(.bss .bss.* COMMON)
		. = ALIGN(4);
		smlm_an547_bss_end = .;
	} > DTCM

	/*
	 * What reset neither copies nor clears, so it survives a reset that
	 * does not reload the ELF and holds garbage at power-on: a firmware
	 * marks what it keeps there.
	 */
	.noinit (NOLOAD) : ALIGN(4) {
		*(.noinit .noinit.*)
	} > DTCM

	.normal (NOLOAD) : ALIGN(8) {
		smlm_an547_normal_start = .;
		. = ORIGIN(SRAM) + LENGTH(SRAM);
		smlm_an547_normal_end = .;
	} > SRAM

	.stack (NOLOAD) : ALIGN(8) {
		smlm_an547_stack_limit = .;
		. += SMLM_AN547_STACK_BYTES;
		smlm_an547_stack_top = .;
	} > DTCM

	.fast (NOLOAD) : ALIGN(8) {
		smlm_an547_fast_start = .;
		. = ORIGIN(DTCM) + LENGTH(DTCM);
		smlm_an547_fast_end = .;
	} > DTCM

	/DISCARD/ : {
		*(.ARM.exidx .ARM.exidx.* .ARM.extab .ARM.extab.*)
	}
}
