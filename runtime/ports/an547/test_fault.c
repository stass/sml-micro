/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fault path: the firmware executes a permanently undefined
 * instruction, and passes when the port's fault handler reports it and ends
 * the run with SMLM_AN547_EXIT_FAULT (startup.c), never with the status of
 * a run that went on.
 */

#include "an547.h"

int
smlm_an547_main(void)
{
	smlm_an547_puts("fault: executing an undefined instruction\n");
	__builtin_trap();
}
