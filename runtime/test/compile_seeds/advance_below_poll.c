/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a configuration whose POLL
 * is one more than an entry of the advances holds (design section 9, "What
 * an entry holds").  An advance that is not kept could then fit a call
 * under the engine, so the build check in admission.h must refuse it.  The
 * macro expands where admission.h checks it, after admission.h has derived
 * the maximum from the entry's type, and adds in uintmax_t, so the seed
 * holds for any entry narrower than uintmax_t.
 */

#include <stdint.h>

#include "smlm_isa.h"

#undef SMLM_ISA_POLL
#define	SMLM_ISA_POLL	((uintmax_t)SMLM_ADVANCE_MAX + 1)

#include "admission.h"
