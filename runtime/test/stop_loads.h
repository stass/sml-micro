/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The loads of the stop flag, counted by an engine whose source is compiled
 * with this header ahead of its own: engine.c loads no other atomic object,
 * so the macros below count that load wherever one of them makes it, apart
 * from the calls of the reader and of the port's poll().  Not counted are the
 * exchange with which a run consumes the flag, and a read of the member with
 * no macro, which the source check of the flag's name refuses.
 */

#ifndef SMLM_STOP_LOADS_H
#define SMLM_STOP_LOADS_H

#include <stdatomic.h>
#include <stdint.h>

/* Defined by the test, which clears it before what it counts. */
extern uint32_t	smlm_stop_loads;

/* The load of the count from which the flag reads as set; UINT32_MAX: none. */
extern uint32_t	smlm_stop_set_from;

#undef atomic_load_explicit
#define atomic_load_explicit(object, order)				\
	(++smlm_stop_loads >= smlm_stop_set_from ? 1 :			\
	    __c11_atomic_load((object), (order)))
#undef atomic_load
#define atomic_load(object)						\
	atomic_load_explicit((object), memory_order_seq_cst)

#endif
