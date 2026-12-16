/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a configuration whose POLL
 * is one more than an entry of the advances holds (design section 9, "What
 * an entry holds").  An advance that is not kept could then fit a call
 * under the engine, so the build check in admission.h must refuse it.
 */

#include <stdint.h>

#include "smlm_isa.h"

#undef SMLM_ISA_POLL
#define	SMLM_ISA_POLL	(UINT8_MAX + 1)

#include "admission.h"
