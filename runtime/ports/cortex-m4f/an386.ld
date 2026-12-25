/*
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The memory of QEMU's mps2-an386 machine, a Cortex-M4 that starts with its
 * vector table at 0: a part of the SSRAM there for code, and of the one at
 * 0x20000000 for the stack.  This is where the firmware that qualifies the
 * core's floating-point helpers runs, placed by the sections script it is
 * linked with.
 */

MEMORY
{
	FLASH (rx) : ORIGIN = 0x00000000, LENGTH = 256K
	RAM (rw)   : ORIGIN = 0x20000000, LENGTH = 32K
}
