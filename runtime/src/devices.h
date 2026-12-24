/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The kinds of device and the board's table that a host hands an engine: what an
 * engine asks of the two before it keeps them, the kind that an image names by
 * its identification, what an entry admits, and the devices that a process
 * holds.
 */

#ifndef SMLM_DEVICES_H
#define SMLM_DEVICES_H

#include <stdbool.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * Whether the tables of cfg are whole: no part is missing, each kind has an
 * identification of its own and at least one operation, each operation is
 * within the bounds of a call's words and of its price, and of the board's
 * table everything holds that smlmicro.h says of an entry, a unit and a pin.
 * Nothing checks any of it again.
 */
bool		smlm_device_tables_whole(const smlm_config_t *cfg);

/*
 * The kind among the count at kinds with the identification in the
 * SMLM_KIND_IDENTIFICATION bytes at identification, or NULL.
 */
const smlm_kind_t *smlm_kind_identified(const smlm_kind_t kinds[],
    uint32_t count, const uint8_t *identification);

/* The bytes of a printed name before its zero byte, or more than a name has. */
uint32_t	smlm_name_bytes(const char *name);

/*
 * Whether the entry device admits what binding states: a value for each
 * parameter of its kind, each in the entry's range, and one of its end policies.
 */
bool		smlm_device_admits(const smlm_device_t *device,
    const smlm_binding_t *binding);

/* What a device is configured with, once, when the apps start. */
typedef struct smlm_configuration {
	const int64_t	*parameters;	/* the binding's, until then */
	uint32_t	 end;
} smlm_configuration_t;

/*
 * The devices of the process of one slot, in the order of the words that name
 * them.  They stay with the slot, whichever process it has.
 */
typedef struct smlm_holding smlm_holding_t;

struct smlm_holding {
	uint32_t			 count;
	const smlm_configuration_t	*configurations;	/* one for each */
	const smlm_device_t		*devices[];
};

#endif /* !SMLM_DEVICES_H */
