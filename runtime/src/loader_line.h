/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The lines that load a board over its serial port, read and written for both
 * of its ends: the request and the frames to the board, and the loader's lines
 * and the opening line of a result's report to the computer.  Kinds, tags,
 * fields and forms are those of the format's tables.  Every byte of a line that
 * is read is untrusted input.  Freestanding, with no static state.
 */

#ifndef SMLM_LOADER_LINE_H
#define SMLM_LOADER_LINE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_slot.h"

/*
 * Bytes that a line carries, inside that line: they last as long as it does.
 * Text of a line that was read is printable ASCII, and nothing else is known of
 * it: it goes to a terminal only escaped.
 */
typedef struct smlm_loader_span smlm_loader_span_t;

struct smlm_loader_span {
	const uint8_t	*untrusted;
	size_t		 count;
};

/*
 * What a line states.  Its kind has some of these fields; the others are zero.
 * bytes are the image's, no longer in base64.
 */
typedef struct smlm_loader_line smlm_loader_line_t;

struct smlm_loader_line {
	smlm_slot_loader_line_t	kind;
	uint32_t		number;
	uint32_t		length;
	uint8_t			digest[SMLM_SLOT_HEADER_DIGEST_SIZE];
	uint32_t		offset;
	smlm_loader_span_t	bytes;
	smlm_slot_refusal_t	rule;
	smlm_slot_brought_by_t	brought_by;
	uint32_t		format;
	smlm_loader_span_t	version;
	smlm_loader_span_t	board;
};

/*
 * Reads the count bytes at line, whose newline is left out, as a line of that
 * side.  False, with *out unchanged, for bytes that are none: another kind, a
 * check that is not the line's, or a field not of its form.  No field is read
 * before the check has passed.  The bytes of a data frame are put
 * in place of the line, from its start on.
 */
bool	smlm_loader_line_read(uint8_t *line, size_t count,
    smlm_slot_side_t side, smlm_loader_line_t *out);

/*
 * Writes the line and its newline to the room bytes at out, and gives its
 * length, or 0 where it does not fit.  The caller's values have the forms of
 * their fields.
 */
size_t	smlm_loader_line_write(const smlm_loader_line_t *line, uint8_t *out,
    size_t room);

/*
 * Fills the fields that say who the board is, format, version and board, from
 * an identity line, a string.  False, with *out unchanged, for a string that is
 * none.
 */
bool	smlm_loader_line_name_board(smlm_loader_line_t *out,
    const char *identity);

#endif /* !SMLM_LOADER_LINE_H */
