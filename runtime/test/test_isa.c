/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A lookup of the generated instruction table (smlm_isa.h) that finds no
 * row leaves its output as it was: the WIDE prefix byte is no opcode
 * (design section 9).  tools/gen/test_gen.rb checks every row of the table,
 * and the keys without one, against the specification.
 */

#include <string.h>

#include "smlm_isa.h"
#include "unit.h"

static void
test_wide_prefix_finds_no_opcode(smlm_unit_t *unit)
{
	smlm_isa_opcode_info_t info = { .mnemonic = "untouched" };

	SMLM_CHECK(unit, !smlm_isa_opcode_lookup(SMLM_ISA_WIDE_PREFIX, &info));
	SMLM_CHECK(unit, strcmp(info.mnemonic, "untouched") == 0);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_wide_prefix_finds_no_opcode),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
