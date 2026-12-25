/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * What each function of the archives takes of the stack, as their compiler
 * wrote it: kept beside the firmware, for a tool, and loaded nowhere.
 */
.stack_sizes 0 : { KEEP(*(.stack_sizes)) }
