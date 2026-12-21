/*
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The memory of QEMU's microbit machine, a Cortex-M0 with 256 KB of flash at
 * 0, where its vector table sits at reset, and 16 KB of RAM: where the
 * firmware that qualifies the port's floating-point helpers runs, placed by
 * the sections script it is linked with.
 */

MEMORY
{
	FLASH (rx) : ORIGIN = 0x00000000, LENGTH = 256K
	RAM (rw)   : ORIGIN = 0x20000000, LENGTH = 16K
}
