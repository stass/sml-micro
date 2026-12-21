/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The store check's seed: a store backend that writes a word and a double
 * into MRAM, through addresses the code builds as constants, the second
 * by an FPU store.  It is built twice, once with movw and movt and once
 * with the constants in literal pools; store_check.rb refuses both
 * functions in each library.
 */

#include <stdint.h>

void	smlm_alif_hp_seed_store(uint32_t word);
void	smlm_alif_hp_seed_store_double(double value);

void
smlm_alif_hp_seed_store(uint32_t word)
{
	*(volatile uint32_t *)0x80001000u = word;
}

void
smlm_alif_hp_seed_store_double(double value)
{
	*(volatile double *)0x80002000u = value;
}
