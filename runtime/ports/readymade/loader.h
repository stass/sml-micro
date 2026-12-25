/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The load mode of a firmware that is loaded over its serial port, for any
 * board: it reads frames from the console and writes the app slot, the header
 * last.  It runs in a start that has no engine and no other writer of flash.
 * Every byte of the console is untrusted input: a line is bounded before it is
 * stored and its check compared before anything in it is used, and no frame can
 * make the loader write outside the slot.  Freestanding, with no static state.
 */

#ifndef SMLM_READYMADE_LOADER_H
#define SMLM_READYMADE_LOADER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "restart.h"
#include "smlm_slot.h"

/*
 * What a port hands the loader.
 *
 * The slot's memory: offsets count from the slot's start, whose first unit is
 * the header's; the image, of up to capacity bytes, starts at the second.  erase
 * erases the unit at offset; write writes whole blocks at a block's offset; read
 * reads.  An erase or a write that returned true has taken hold, whatever
 * buffer the memory keeps; false is a failure, after which the memory may hold
 * anything there.  erase_first says that a unit takes a write only once it is
 * erased.
 *
 * The console: receive gives the next byte that has come, or false for none;
 * send takes up to count bytes and gives how many it took.  Neither waits.
 *
 * now is the time in milliseconds, from any start.  identity is the firmware's
 * identity line, a string.  context is what each function is called with.
 */
typedef struct smlm_loader_port smlm_loader_port_t;

struct smlm_loader_port {
	smlm_restart_t	 restart;
	const char	*identity;
	uint32_t	 unit_bytes;
	uint32_t	 block_bytes;
	uint32_t	 capacity;
	bool		 erase_first;
	bool		(*erase)(void *context, uint32_t offset);
	bool		(*write)(void *context, uint32_t offset,
			    const uint8_t *bytes, uint32_t count);
	bool		(*read)(void *context, uint32_t offset, uint8_t *bytes,
			    uint32_t count);
	bool		(*receive)(void *context, uint8_t *byte);
	size_t		(*send)(void *context, const uint8_t *bytes,
			    size_t count);
	uint64_t	(*now)(void *context);
	void		*context;
};

/*
 * The image that is arriving: open from a begin that took hold until an
 * operation fails; have is how many of its length bytes are written.
 */
typedef struct smlm_loader_transfer smlm_loader_transfer_t;

struct smlm_loader_transfer {
	bool		open;
	uint32_t	length;
	uint32_t	have;
	uint8_t		digest[SMLM_SLOT_HEADER_DIGEST_SIZE];
};

/* A line of the loader's to say: its kind, or 0 for none, and its field. */
typedef struct smlm_loader_answer smlm_loader_answer_t;

struct smlm_loader_answer {
	smlm_slot_loader_line_t	kind;
	uint32_t		offset;
	smlm_slot_refusal_t	rule;
};

/*
 * The load mode of one start.  number is its command's, or 0 after the
 * watchdog's reset.  due is what waits to be said behind the line saying, of
 * which the console took the first said of said_length bytes.  line holds the
 * start of the line that is arriving; of one past its room it holds more than
 * any frame has, which is therefore none.
 */
typedef struct smlm_loader smlm_loader_t;

struct smlm_loader {
	const smlm_loader_port_t	*port;
	uint32_t			 number;
	uint64_t			 deadline;	/* or SMLM_NEVER */
	uint64_t			 opening_at;	/* the next one unasked */
	bool				 left;		/* the reset was asked for */
	smlm_loader_transfer_t		 transfer;
	smlm_loader_answer_t		 due;
	smlm_slot_loader_line_t		 saying;
	size_t				 said;
	size_t				 said_length;
	uint8_t				 out[SMLM_SLOT_ANSWER_LINE_BYTES];
	size_t				 length;
	alignas(8) uint8_t		 line[SMLM_SLOT_FRAME_LINE_BYTES];
};

/*
 * Prepares the load mode of the start that goes on so, whose life and first
 * opening line begin now.  False for a choice of the normal mode, and for a port
 * whose units the loader cannot write in or whose identity line is none: each is
 * a fault of the firmware.
 */
bool	smlm_loader_begin(smlm_loader_t *loader, const smlm_loader_port_t *port,
    smlm_start_choice_t choice);

/*
 * One pass of the load mode: takes bytes that have come, up to a line's end,
 * acts on that line, and says what is due.  It makes at most one erase and one
 * write, takes at most SMLM_LOADER_PASS_BYTES and never waits.  Gives the time
 * by which the next pass is due where nothing arrives before, up to a report's
 * interval away: a port that feeds the watchdog before each pass needs a period
 * longer than that wait with an erase and a write.  After a
 * load or a clear, a request of another command or the deadline it resets the
 * board.
 */
uint64_t	smlm_loader_pass(smlm_loader_t *loader);

#define	SMLM_LOADER_PASS_BYTES	64

/*
 * Writes to out the line, a string, that opens each report of a start whose
 * number is a command's that has ended: it stands where the identity line
 * stands in other reports.  False where identity is no identity line.
 */
bool	smlm_loader_result_line(const char *identity, uint32_t number,
    char out[SMLM_SLOT_ANSWER_LINE_BYTES]);

#endif /* !SMLM_READYMADE_LOADER_H */
