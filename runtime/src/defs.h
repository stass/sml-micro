/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Definitions private to the runtime's sources. */

#ifndef SMLM_DEFS_H
#define SMLM_DEFS_H

#include <stdint.h>

/* Marks a parameter or local that a function deliberately does not use. */
#define SMLM_UNUSED	__attribute__((unused))

/*
 * The shared words: the 32-bit atomics an interrupt handler shares with the
 * engine (a ring's indices, the stop flag and a device's ready flag), whose
 * accesses must never wait, since a handler that waited for the code it
 * interrupted would wait forever on one core.  Where the compiler makes a
 * 32-bit atomic lock-free, every access is an instruction of the core.  On a
 * core without exclusive access it is not, and the compiler calls
 * __atomic_load_4, __atomic_store_4 and __atomic_exchange_4 instead; such a
 * build defines SMLM_PORT_SHARED_WORDS, stating that its port supplies those
 * three, none of which waits, and its link check admits those three and no
 * other atomic function.  A build is one or the other, never both, so a
 * lock-free build cannot declare functions it never calls.
 */
#ifdef SMLM_PORT_SHARED_WORDS
#define SMLM_SHARED_WORDS_FROM_PORT	true
#else
#define SMLM_SHARED_WORDS_FROM_PORT	false
#endif
#define SMLM_SHARED_WORDS_NEVER_WAIT					\
	(__atomic_always_lock_free(sizeof(uint32_t), 0) !=		\
	    SMLM_SHARED_WORDS_FROM_PORT)

#endif
