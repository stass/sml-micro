/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The names under which the Arm run-time ABI has a compiler call the memory
 * functions, each of them the C library's own function that Zephyr links: the
 * runtime's archive calls them, and Zephyr's minimal library has none.  The
 * ABI's set and clear take the count before the byte.
 */

#include <stddef.h>
#include <string.h>

/* Gives name for any alignment, for four bytes' and for eight's. */
#define	SMLM_ZEPHYR_ABI(name, parameters, body)	\
	void name parameters;	\
	void name##4 parameters __attribute__((alias(#name)));	\
	void name##8 parameters __attribute__((alias(#name)));	\
	void	\
	name parameters	\
	{	\
		body;	\
	}

SMLM_ZEPHYR_ABI(__aeabi_memcpy, (void *to, const void *from, size_t count),
    memcpy(to, from, count))
SMLM_ZEPHYR_ABI(__aeabi_memmove, (void *to, const void *from, size_t count),
    memmove(to, from, count))
SMLM_ZEPHYR_ABI(__aeabi_memset, (void *at, size_t count, int byte),
    memset(at, byte, count))
SMLM_ZEPHYR_ABI(__aeabi_memclr, (void *at, size_t count),
    memset(at, 0, count))
