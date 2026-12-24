/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The access functions of the runtime's shared words, which the compiler
 * calls on a core without exclusive access.  A handler never waits in them
 * for the code it interrupted: a load and a store are one access each, and
 * the exchange runs with interrupts masked and puts back the mask it found.
 *
 * Every context that shares a word runs on core 0: thread mode and maskable
 * handlers.  A core sees its own accesses in program order, so the order a
 * caller asks for takes no barrier instruction; the call and the volatile
 * access keep the compiler from moving anything across.  Core 1 runs no
 * code of ours: launching it would oblige the exchange to take a hardware
 * spinlock and all three to take barriers.
 */

#include <stdint.h>

#include "hardware/sync.h"

#include "rp2040.h"

uint32_t	__atomic_load_4(const volatile void *word, int order);
void		__atomic_store_4(volatile void *word, uint32_t value, int order);
uint32_t	__atomic_exchange_4(volatile void *word, uint32_t value,
		    int order);

uint32_t
__atomic_load_4(const volatile void *word, [[maybe_unused]] int order)
{
	return (*(const volatile uint32_t *)word);
}

void
__atomic_store_4(volatile void *word, uint32_t value,
    [[maybe_unused]] int order)
{
	*(volatile uint32_t *)word = value;
}

uint32_t
__atomic_exchange_4(volatile void *word, uint32_t value,
    [[maybe_unused]] int order)
{
	volatile uint32_t *shared = word;
#ifndef SMLM_RP2040_SEED_EXCHANGE_UNMASKED
	uint32_t mask = save_and_disable_interrupts();
#else
	uint32_t mask = 0;
#endif
	uint32_t old = *shared;

#if defined(SMLM_RP2040_SEED_EXCHANGE_PROBED) || \
    defined(SMLM_RP2040_SEED_EXCHANGE_UNMASKED)
	smlm_rp2040_in_exchange();
#endif
	*shared = value;
	restore_interrupts(mask);
	return (old);
}
