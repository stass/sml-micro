/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the reader of the runner's line: any bytes, as the
 * line's fixed length (cut, or padded with zeros).  It checks what the
 * reader promises of every reading: a line it accepts is of a kind the
 * runner sends and is byte for byte the line of that kind and value; a
 * line it refuses for its checksum differs from that line in the
 * checksum's digits alone; any other line is refused for its form.  A
 * broken promise aborts, which a fuzzing engine reports as a crash.
 */

#ifndef SMLM_FUZZ_RUN_LINE_H
#define SMLM_FUZZ_RUN_LINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "run_line.h"

/*
 * Writes the runner's line of kind with value, checksum included, built
 * from the run format's tables apart from the reader; false for a kind the
 * runner does not send or a value wider than its field.
 */
bool	smlm_fuzz_run_line_encode(smlm_run_line_kind_t kind, uint64_t value,
	    uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES]);

/* Reads data; aborts if the reader breaks a promise. */
void	smlm_fuzz_run_line(const uint8_t *data, size_t size);

#endif /* !SMLM_FUZZ_RUN_LINE_H */
