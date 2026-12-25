/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A board on the host for the loader over a serial port: a port whose memory
 * holds the slot, records what is done to it and refuses what the slot's rules
 * do not allow; whose console is two buffers; and whose reset is a count.  The
 * figures are those of the chip that is loaded this way.
 */

#ifndef SMLM_LOADER_BOARD_H
#define SMLM_LOADER_BOARD_H

#include "loader.h"

enum {
	BOARD_UNIT = SMLM_SLOT_NRF54L15_ERASE_BYTES,
	BOARD_BLOCK = SMLM_SLOT_NRF54L15_WRITE_BYTES,
	BOARD_CAPACITY = SMLM_SLOT_NRF54L15_CAPACITY,
	BOARD_SLOT = BOARD_UNIT + BOARD_CAPACITY,
};

#define BOARD_IDENTITY	"smlmicro 00000001 0.1.0 Some board, rev 2\n"

/*
 * broken is the first rule of the slot that an operation broke, or null: a
 * write that is not of whole blocks or outside the slot, one over bytes not
 * erased on a memory that needs that, a header over an image that has not come
 * whole since the header's erase, an image's write under a header, a read
 * outside the header's unit, or anything after the reset.  covered counts the image's bytes written in order since that
 * erase.  The operation numbered fail_at, counted from 1, fails as fails says,
 * those after it as well with keeps_failing, and failed says that a failure had its effect.  room is how many bytes the console takes at once.
 */
/* How an operation fails. */
typedef enum {
	BOARD_HALF,		/* it says so and leaves half of its work */
	BOARD_NOTHING,		/* it says so and leaves what was there */
	BOARD_UNSAID,		/* the header's erase alone: it says it worked */
	BOARD_READ,		/* the reads after it, which say so */
} board_failure_t;

typedef struct loader_board loader_board_t;

struct loader_board {
	smlm_loader_port_t	 port;
	uint8_t			 mark[SMLM_SLOT_MARK_SIZE];
	uint8_t			*slot;
	const char		*broken;
	uint32_t		 covered;
	uint32_t		 operations;
	uint32_t		 headers;
	uint32_t		 fail_at;
	bool			 keeps_failing;
	board_failure_t		 fails;
	bool			 failed;
	uint32_t		 resets;
	const uint8_t		*in;
	size_t			 in_count;
	uint8_t			 out[1024];
	size_t			 out_count;
	size_t			 room;
	uint64_t		 now;
};

/* A board whose slot is erased; board_end releases it. */
void	board_begin(loader_board_t *board, bool erase_first);
void	board_end(loader_board_t *board);

/*
 * Gives the loader the bytes, and passes until they are taken, what is due is
 * said or the console has no room, or the board was reset.
 */
void	board_give(loader_board_t *board, smlm_loader_t *loader,
	    const uint8_t *bytes, size_t count);

#endif /* !SMLM_LOADER_BOARD_H */
