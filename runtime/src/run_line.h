/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The board firmware's side of the run format that is the same on every
 * board: the CRC-32 the format's checksums use, the reader of the one
 * line a boot takes from its runner (a reset line or a start line), and
 * the writer of the lines the firmware sends.
 *
 * The runner's line arrives from the serial peer and is untrusted input.
 * It is always exactly SMLM_RUN_RUNNER_LINE_BYTES bytes, the length of
 * every line the runner sends, because the firmware receives it by one
 * transfer of that length; the reader reads those bytes and no others.
 * Which kinds the runner sends, their tags, their fields and the forms of
 * those fields come from the run format's generated tables, so nothing here
 * restates them.  The reader allocates nothing, calls nothing and has no
 * static state.
 */

#ifndef SMLM_RUN_LINE_H
#define SMLM_RUN_LINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_run.h"

/*
 * A CRC-32 being computed: smlm_run_crc_begin, then smlm_run_crc_add over
 * the bytes in order, then smlm_run_crc_end for the value.
 */
typedef struct smlm_run_crc {
	uint32_t	state;
} smlm_run_crc_t;

smlm_run_crc_t	smlm_run_crc_begin(void);
smlm_run_crc_t	smlm_run_crc_add(smlm_run_crc_t crc, const uint8_t *bytes,
		    size_t length);
uint32_t	smlm_run_crc_end(smlm_run_crc_t crc);

/*
 * What the reader took from a runner's line.  accepted: kind is the line's
 * kind (one the runner sends) and value its one value, the reset value or
 * the execution identifier.  Else why names the refusal: form, for bytes
 * that are no line of a kind the runner sends; checksum, for a line of the
 * right form whose CRC-32 is not that of its bytes, with kind and value as
 * the line states them, which nothing may act on.
 */
typedef struct smlm_run_taken {
	bool			accepted;
	smlm_run_refusal_t	why;
	smlm_run_line_kind_t	kind;
	uint64_t		value;
} smlm_run_taken_t;

/* Reads the SMLM_RUN_RUNNER_LINE_BYTES bytes at line. */
smlm_run_taken_t	smlm_run_take(
			    const uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES]);

/*
 * A line the firmware sends: its bytes, the newline last, and their count,
 * which is 0 for a line the writer refused to make.
 */
typedef struct smlm_run_text {
	char	bytes[SMLM_RUN_LINE_BYTES];
	size_t	length;
} smlm_run_text_t;

/*
 * The writer: each function makes one kind's line into *text and returns
 * true, or false, with text empty, when a value is not of its field's form
 * (a refusal or result the tables lack, a status given with a result that
 * has none, text that is empty or not printable, an empty trace record, or
 * a line past the format's length).  smlm_run_make_end's block is the
 * CRC-32 so far of the block's bytes sent before this line; the line's
 * checksum adds its own bytes.
 */
bool	smlm_run_make_ready(smlm_run_text_t *text, uint32_t build,
	    uint32_t reasons, bool watchdog, uint64_t token);
bool	smlm_run_make_ack(smlm_run_text_t *text, uint64_t reset_value);
bool	smlm_run_make_refused(smlm_run_text_t *text, smlm_run_refusal_t why);
bool	smlm_run_make_begin(smlm_run_text_t *text, uint32_t build,
	    uint64_t execution, uint32_t reasons);
bool	smlm_run_make_out(smlm_run_text_t *text, const char *message);
bool	smlm_run_make_trace(smlm_run_text_t *text, const uint8_t *record,
	    size_t count);
bool	smlm_run_make_end(smlm_run_text_t *text, uint64_t execution,
	    smlm_run_result_t result, uint32_t status, smlm_run_crc_t block);

#endif /* !SMLM_RUN_LINE_H */
