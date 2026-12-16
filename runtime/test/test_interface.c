/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The interface as this build offers it: every call that can report an error
 * reports SMLM_ERR_UNSUPPORTED rather than pretending to succeed.  No engine
 * can be created, so the calls that take one get NULL.
 */

#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"
#include "unit.h"

static void
test_init_is_unsupported(smlm_unit_t *unit)
{
	_Alignas(max_align_t) uint8_t ram[256];
	smlm_arena_t arenas[] = {
		{ .base = ram, .bytes = sizeof(ram),
		    .memory_class = SMLM_MEMORY_NORMAL },
	};
	smlm_engine_t *engine = NULL;

	SMLM_CHECK_EQ(unit, smlm_init(&engine, arenas, 1, NULL, NULL),
	    SMLM_ERR_UNSUPPORTED);
}

static void
test_verify_is_unsupported(smlm_unit_t *unit)
{
	uint8_t image[16] = { 0 };
	uint8_t scratch[64];

	SMLM_CHECK_EQ(unit, smlm_verify(image, sizeof(image), scratch,
	    sizeof(scratch)), SMLM_ERR_UNSUPPORTED);
}

static void
test_load_is_unsupported(smlm_unit_t *unit)
{
	SMLM_CHECK_EQ(unit, smlm_load(NULL, NULL, NULL, NULL),
	    SMLM_ERR_UNSUPPORTED);
}

static void
test_start_is_unsupported(smlm_unit_t *unit)
{
	SMLM_CHECK_EQ(unit, smlm_start(NULL), SMLM_ERR_UNSUPPORTED);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_init_is_unsupported),
	SMLM_UNIT_CASE(test_verify_is_unsupported),
	SMLM_UNIT_CASE(test_load_is_unsupported),
	SMLM_UNIT_CASE(test_start_is_unsupported),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
