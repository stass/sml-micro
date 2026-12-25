/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * How a firmware that is loaded over its serial port comes into the mode that
 * loads it and out of it: which mode a start takes, and the one line that the
 * other mode reads.  A mark in memory that a reset by software keeps carries a
 * command's number from one start to the next.  Freestanding, with no static
 * state.
 */

#ifndef SMLM_READYMADE_RESTART_H
#define SMLM_READYMADE_RESTART_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_slot.h"

/*
 * What a port gives for a restart.  mark is SMLM_SLOT_MARK_SIZE bytes that a
 * reset by software keeps and that nothing else writes.  reset resets the board
 * by software, with what its silicon needs before one, and does not return on a
 * board.
 */
typedef struct smlm_restart smlm_restart_t;

struct smlm_restart {
	uint8_t	*mark;
	void	(*reset)(void *context);
	void	*context;
};

/* Every reason that the chip records for its last reset. */
typedef struct smlm_reset_record smlm_reset_record_t;

struct smlm_reset_record {
	bool	power;		/* a loss of power */
	bool	pin;		/* the reset pin */
	bool	watchdog;
	bool	software;
	bool	other;
};

/* How a start goes on; number is 0 for a start that no command caused. */
typedef struct smlm_start_choice smlm_start_choice_t;

struct smlm_start_choice {
	smlm_slot_start_mode_t	mode;
	uint32_t		number;
};

/*
 * Decides the mode of this start and clears the mark, whatever it holds.  A
 * port calls it once in a start, before anything that can fail.
 */
smlm_start_choice_t	smlm_restart_choose(const smlm_restart_t *restart,
    smlm_reset_record_t record);

/*
 * Stores a mark of the kind for the command of this number and resets the board.
 * Only the reader of the request and the loader may call it: whoever does ends
 * the program.
 */
void	smlm_restart_with_mark(const smlm_restart_t *restart,
    smlm_slot_mark_kind_t kind, uint32_t number);

/*
 * The reader of the console in the normal mode, which takes the request and
 * nothing else.  number is the start's own.  line holds the start of the line
 * that is arriving; of one past its room it holds more than the request has,
 * which is therefore none.
 */
typedef struct smlm_request_reader smlm_request_reader_t;

struct smlm_request_reader {
	const smlm_restart_t	*restart;
	uint32_t		 number;
	bool			 left;		/* the reset was asked for */
	size_t			 length;
	uint8_t			 line[SMLM_SLOT_REQUEST_LINE_BYTES];
};

void	smlm_request_reader_begin(smlm_request_reader_t *reader,
    const smlm_restart_t *restart, uint32_t number);

/*
 * Takes the console's next bytes, in the handler that receives them.  A whole
 * request with its check and another number than the start's own stores the mark
 * for the load mode and resets the board; everything else is dropped.
 */
void	smlm_request_reader_take(smlm_request_reader_t *reader,
    const uint8_t *bytes, size_t count);

#endif /* !SMLM_READYMADE_RESTART_H */
