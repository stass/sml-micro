/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The reader of a board's single lines (board_lines.h). */

#include <string.h>

#include "board_lines.h"
#include "loader_line.h"

/* The length of a line that is none, whatever still comes of it. */
#define	NO_LINE		SMLM_SLOT_ANSWER_LINE_BYTES

/* The text of a line, which the forms of its fields keep within the room. */
static void
copy_text(smlm_slot_text_t *to, smlm_loader_span_t from)
{
	const size_t count = from.count < sizeof(to->untrusted) ? from.count :
	    sizeof(to->untrusted) - 1;

	memcpy(to->untrusted, from.untrusted, count);
	to->untrusted[count] = '\0';
}

/* What the length bytes of the line and its newline say, if anything. */
static bool
read_line(uint8_t *line, size_t length, board_said_t *out)
{
	smlm_loader_line_t read;

	*out = (board_said_t){ .kind = 0 };
	if (smlm_slot_read_identity(line, length + 1, &out->identity)) {
		out->names_board = true;
		return (true);
	}
	if (!smlm_loader_line_read(line, length, SMLM_SLOT_SIDE_TO_HOST, &read))
		return (false);
	out->kind = read.kind;
	out->number = read.number;
	out->offset = read.offset;
	out->rule = read.rule;
	out->by_watchdog = read.brought_by == SMLM_SLOT_BROUGHT_BY_WATCHDOG;
	if (read.kind == SMLM_SLOT_LOADER_LINE_OPENING ||
	    read.kind == SMLM_SLOT_LOADER_LINE_RESULT) {
		out->names_board = true;
		out->identity.format = read.format;
		copy_text(&out->identity.version, read.version);
		copy_text(&out->identity.board, read.board);
	}
	return (true);
}

void
board_lines_begin(board_lines_t *lines)
{
	lines->length = NO_LINE;
}

bool
board_lines_take(board_lines_t *lines, uint8_t byte, board_said_t *out)
{
	const size_t length = lines->length;

	if (length < NO_LINE) {
		lines->line[length] = byte;
		lines->length++;
	}
	if (byte != '\n')
		return (false);
	lines->length = 0;
	return (length < NO_LINE && read_line(lines->line, length, out));
}
