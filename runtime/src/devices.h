/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The kinds of device and the devices that a host hands an engine: what an
 * engine asks of the two tables before it keeps them, the kind that an image
 * names by its identification, and the devices that a process holds.
 */

#ifndef SMLM_DEVICES_H
#define SMLM_DEVICES_H

#include <stdbool.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * Whether the tables of cfg are whole: no part is missing, each kind has an
 * identification of its own and at least one operation, each operation is
 * within the bounds of a call's words and of its price, and each device is of
 * an entry of the table of kinds.  A call on a device checks none of it again.
 */
bool		smlm_device_tables_whole(const smlm_config_t *cfg);

/*
 * The kind among the count at kinds with the identification in the
 * SMLM_KIND_IDENTIFICATION bytes at identification, or NULL.
 */
const smlm_kind_t *smlm_kind_identified(const smlm_kind_t kinds[],
    uint32_t count, const uint8_t *identification);

/*
 * The devices of the process of one slot, in the order of the words that name
 * them.  They stay with the slot, whichever process it has.
 */
typedef struct smlm_holding smlm_holding_t;

struct smlm_holding {
	uint32_t		 count;
	const smlm_device_t	*devices[];
};

#endif /* !SMLM_DEVICES_H */
