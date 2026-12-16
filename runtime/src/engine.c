/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine's life cycle.  This build offers none of it: each call that can
 * report an error reports SMLM_ERR_UNSUPPORTED, so no engine ever exists and
 * no call that takes one can be reached.
 */

#include <stddef.h>

#include "defs.h"
#include "smlmicro.h"

smlm_err
smlm_init(smlm_engine_t **out SMLM_UNUSED,
    const smlm_arena_t arenas[] SMLM_UNUSED, size_t count SMLM_UNUSED,
    const smlm_config_t *cfg SMLM_UNUSED, const smlm_port_t *port SMLM_UNUSED)
{
	return (SMLM_ERR_UNSUPPORTED);
}

smlm_err
smlm_start(smlm_engine_t *e SMLM_UNUSED)
{
	return (SMLM_ERR_UNSUPPORTED);
}
