/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A command of board.h under way, for the sources that do its work and for no
 * other: board.c and serial_board.c.
 */

#ifndef SMLM_BOARD_WORK_H
#define SMLM_BOARD_WORK_H

#include "board.h"
#include "sha256.h"

#define	FILE_PATH	1024

/*
 * device is the one RP2040, as last taken from the list; ran says that a
 * firmware ran on it when the command began.  serial: the board is the one heard
 * on the serial port where instead, open as port, or -1 while it is not.
 */
typedef struct board {
	const board_host_t	*host;
	const uint8_t		*image;
	size_t			 size;
	board_outcome_t		*out;
	usb_device_t		 device;
	bool			 ran;
	bool			 serial;
	serial_port_t		 where;
	int			 port;
	uint8_t			 digest[SMLM_SHA256_BYTES];
	char			 image_path[FILE_PATH];
	char			 header_path[FILE_PATH];
} board_t;

/* The one way a step fails: it says how the command ended. */
static inline bool
board_fail(board_t *b, board_end_t end)
{
	b->out->end = end;
	return (false);
}

static inline int64_t
board_now(const board_t *b)
{
	return (b->host->now_ms(b->host->context));
}

/*
 * What a whole report says of the command.  BOARD_NOT_STARTED is of an app that
 * may still start: a later report can say more.
 */
board_end_t	board_judge(const board_t *b, const smlm_slot_report_t *report);

#endif /* !SMLM_BOARD_WORK_H */
