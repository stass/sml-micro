/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The image verifier.  This build offers none of it. */

#include <stddef.h>

#include "defs.h"
#include "smlmicro.h"

smlm_err
smlm_verify(const void *image SMLM_UNUSED, size_t bytes SMLM_UNUSED,
    void *scratch SMLM_UNUSED, size_t scratch_bytes SMLM_UNUSED)
{
	return (SMLM_ERR_UNSUPPORTED);
}
