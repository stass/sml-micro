/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a process made outside the
 * interpreter, in a state no start and no step produced.  A process has no
 * complete type outside interp.c, so this must not compile.
 */

#include "interp.h"

smlm_process_t	*smlm_seed_process(void);

smlm_process_t *
smlm_seed_process(void)
{
	static smlm_process_t process;

	return (&process);
}
