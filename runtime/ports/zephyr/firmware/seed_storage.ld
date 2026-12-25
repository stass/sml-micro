/* SPDX-License-Identifier: BSD-2-Clause */
#include <zephyr/devicetree.h>
.smlm_seed_storage DT_REG_ADDR(DT_NODELABEL(storage_partition)) :
{
	KEEP(*(.smlm_seed_storage))
} > ROMABLE_REGION
