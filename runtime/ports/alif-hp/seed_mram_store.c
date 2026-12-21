/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The store check's seed: a store backend that writes a word into MRAM,
 * through an address the code builds as a constant.  store_check.rb
 * refuses the library that holds it.
 */

#include <stdint.h>

void	smlm_alif_hp_seed_store(uint32_t word);

void
smlm_alif_hp_seed_store(uint32_t word)
{
	*(volatile uint32_t *)0x80001000u = word;
}
