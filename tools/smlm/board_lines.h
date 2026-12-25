/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of single lines of a board on a serial port: the lines that say
 * who the board is, and the answers of its loader.  Every byte is untrusted: a
 * program may print whole lines of a loader, the stream may begin in the middle
 * of a line, and bytes may be lost.  Whoever acts on a line compares its number
 * with the command's first.  A report as a whole is slot_report.h's to read.
 */

#ifndef SMLM_BOARD_LINES_H
#define SMLM_BOARD_LINES_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "slot_report.h"

/*
 * What a line said.  kind is that of a loader's line, or 0 for the identity
 * line, which carries no number; number is the line's, or 0.  names_board: the
 * line says who the board is, which is then identity.  by_watchdog is an opening
 * line's, offset that of what is expected next, and rule a refusal's.
 */
typedef struct board_said board_said_t;

struct board_said {
	smlm_slot_loader_line_t	kind;
	uint32_t		number;
	bool			names_board;
	smlm_slot_identity_t	identity;
	bool			by_watchdog;
	uint32_t		offset;
	smlm_slot_refusal_t	rule;
};

/*
 * A reader.  line holds the start of the line that is arriving; of one past its
 * room, and of the one that the stream began in, length says that it is none.
 */
typedef struct board_lines board_lines_t;

struct board_lines {
	size_t	length;
	uint8_t	line[SMLM_SLOT_ANSWER_LINE_BYTES];
};

/* Prepares a reader for a stream that may begin anywhere. */
void	board_lines_begin(board_lines_t *lines);

/* Takes the next byte.  True when it ended a line of a board, which *out has. */
bool	board_lines_take(board_lines_t *lines, uint8_t byte, board_said_t *out);

#endif /* !SMLM_BOARD_LINES_H */
