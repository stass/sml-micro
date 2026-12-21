/*
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The sections of the firmware that qualifies a port's floating-point
 * helpers, for the QEMU machine whose memory the port's own script names
 * (MEMORY regions FLASH, where the core reads its vector table at reset,
 * and RAM), linked before this one.  The firmware keeps no writable static
 * data, so RAM holds the stack alone and reset copies and clears nothing;
 * the writable sections must be empty.
 */

ENTRY(smlm_qualify_reset)

SECTIONS
{
	.vectors : {
		KEEP(*(.vectors))
	} > FLASH

	.text : {
		*(.text .text.*)
	} > FLASH

	.rodata : {
		*(.rodata .rodata.*)
	} > FLASH

	.writable (NOLOAD) : {
		*(.data .data.* .bss .bss.* COMMON .tdata .tdata.* .tbss .tbss.*
		    .noinit .noinit.*)
	} > RAM
	ASSERT(SIZEOF(.writable) == 0,
	    "the qualification firmware holds writable static data")

	smlm_qualify_stack_top = ORIGIN(RAM) + LENGTH(RAM);
}
