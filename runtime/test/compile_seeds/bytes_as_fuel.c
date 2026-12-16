/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a count of bytes, the size
 * of a test byte object, given to the interpreter as its quantum, which
 * would run a process on as much fuel as the object has bytes.  This must
 * not compile.
 */

#include "interp.h"
#include "units.h"

smlm_call_t	smlm_seed_run(smlm_process_t *process,
    const smlm_test_object_t *object);

smlm_call_t
smlm_seed_run(smlm_process_t *process, const smlm_test_object_t *object)
{
	return (smlm_interpret(process, object->count));
}
