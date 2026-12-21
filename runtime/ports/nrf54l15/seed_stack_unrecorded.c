/* SPDX-License-Identifier: BSD-2-Clause */

/*
 * The missing_stack_record seed's function, compiled with
 * -fno-stack-size-section, so the firmware holds no frame size for it.
 */

#include <stdint.h>

uint32_t	smlm_nrf54l15_seed_unrecorded(uint32_t);

uint32_t
smlm_nrf54l15_seed_unrecorded(uint32_t n)
{
	return (n * 3 + 1);
}
