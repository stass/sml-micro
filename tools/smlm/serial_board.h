/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A command of board.h on a board that its own firmware loads over the serial
 * port of its console.
 *
 *  1. Every port of a known bridge is opened and listened to, and nothing is
 *     written; a port on which SMLMicro says who the board is has a board.
 *  2. The command draws a number, which every line that it sends carries, and
 *     acts on no line of a loader and no report without it.
 *  3. The request brings the board into its loader, whose opening line answers.
 *  4. A clear, or begin, the image's frames in turn and end, each sent once the
 *     one before is answered; the board then restarts by itself.
 *  5. A report with the number says the result.
 *
 * A frame that is refused or not answered in time starts the command over with
 * the request, a few times.  The port stays open, so everything goes to the
 * board that was heard.
 */

#ifndef SMLM_SERIAL_BOARD_H
#define SMLM_SERIAL_BOARD_H

#include "board_work.h"

/*
 * Looks for the command's board on the serial ports, others being how many
 * RP2040s are attached.  True with b->serial for the one board heard, or without
 * it when none was heard and there are others; otherwise the command is over.
 */
bool	serial_board_find(board_t *b, size_t others);

/*
 * Puts the program into the slot of the board that was found, or removes the
 * one there.  True when a report said that it runs, or that there is none.
 */
bool	serial_board_write(board_t *b);

/* Whether the bridge is there still, or one alone of its kind in its place. */
bool	serial_board_attached(board_t *b);

/* Opens the board's port, unless it is open, to listen. */
bool	serial_board_open(board_t *b);

/* Closes the board's port, if it is open. */
void	serial_board_close(board_t *b);

#endif /* !SMLM_SERIAL_BOARD_H */
