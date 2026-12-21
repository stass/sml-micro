/*
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The memory of QEMU's microbit machine, a Cortex-M0 with 256 KB of flash at
 * 0 and 16 KB of RAM, for the firmware that qualifies the port's
 * floating-point helpers.  The firmware keeps no writable static data, so
 * RAM holds the stack alone and reset copies and clears nothing; the
 * writable sections must be empty.
 */

MEMORY
{
	FLASH (rx) : ORIGIN = 0x00000000, LENGTH = 256K
	RAM (rw)   : ORIGIN = 0x20000000, LENGTH = 16K
}

ENTRY(smlm_m0_reset)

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

	smlm_m0_stack_top = ORIGIN(RAM) + LENGTH(RAM);
}
