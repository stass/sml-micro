/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The table of kinds of a board: pin_output.h. */

#include "pin_output.h"

static const smlm_operation_t pin_operations[SMLM_PIN_OPERATIONS] = {
	[SMLM_PIN_SET] = { .arguments = 1, .results = 0, .units = 1 },
};

const smlm_kind_t smlm_board_kinds[SMLM_BOARD_KINDS] = {
	[SMLM_BOARD_KIND_PIN_OUTPUT] = { .operations = pin_operations,
	    .operation_count = SMLM_PIN_OPERATIONS,
	    .end_count = SMLM_PIN_ENDS,
	    .identification = SMLM_PIN_OUTPUT_IDENTIFICATION },
};
