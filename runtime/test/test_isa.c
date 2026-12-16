/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The build's wiring of the instruction table: smlm_isa.h, which the build
 * generates from spec/isa, looks an opcode number up, and finds none for the
 * WIDE prefix byte (design section 9).  tools/gen/test_gen.rb checks every
 * row of the table against the specification.
 */

#include <string.h>

#include "smlm_isa.h"
#include "unit.h"

static void
test_opcode_number_finds_opcode(smlm_unit_t *unit)
{
	smlm_isa_opcode_info_t info;

	SMLM_CHECK(unit, smlm_isa_opcode_lookup(SMLM_ISA_OPCODE_ADD, &info));
	SMLM_CHECK_EQ(unit, info.number, SMLM_ISA_OPCODE_ADD);
	SMLM_CHECK(unit, strcmp(info.mnemonic, "ADD") == 0);
	SMLM_CHECK_EQ(unit, info.form, SMLM_ISA_FORM_AB);
}

static void
test_wide_prefix_finds_no_opcode(smlm_unit_t *unit)
{
	smlm_isa_opcode_info_t info = { .mnemonic = "untouched" };

	SMLM_CHECK(unit, !smlm_isa_opcode_lookup(SMLM_ISA_WIDE_PREFIX, &info));
	SMLM_CHECK(unit, strcmp(info.mnemonic, "untouched") == 0);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_opcode_number_finds_opcode),
	SMLM_UNIT_CASE(test_wide_prefix_finds_no_opcode),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
