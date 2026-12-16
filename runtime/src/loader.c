/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Admission of an app's image into an engine.  This build offers none. */

#include "defs.h"
#include "smlmicro.h"

smlm_err
smlm_load(smlm_engine_t *e SMLM_UNUSED, const smlm_image_t *image SMLM_UNUSED,
    const smlm_policy_t *policy SMLM_UNUSED, smlm_app_id *out SMLM_UNUSED)
{
	return (SMLM_ERR_UNSUPPORTED);
}
