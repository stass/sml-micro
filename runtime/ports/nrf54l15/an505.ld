/*
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The memory of QEMU's mps2-an505 machine, a Cortex-M33 that starts in the
 * Secure state with its vector table at 0x10000000: the Secure alias of the
 * first SSRAM for code and of the IoT Kit's SRAM, one bank of 32 KB, for
 * the stack.  This is where the firmware that qualifies the port's
 * floating-point helpers runs, placed by the sections script it is linked
 * with.
 */

MEMORY
{
	FLASH (rx) : ORIGIN = 0x10000000, LENGTH = 256K
	RAM (rw)   : ORIGIN = 0x30000000, LENGTH = 32K
}
