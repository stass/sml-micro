/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What the ready-made firmware says on its console, for any board: a report of
 * the slot, the program and its processes, in the lines of the slot's format, at
 * each opening of the console and when what it states has changed.  The report
 * holds the firmware's own words and numbers and no text of an image.  It is
 * handed out piece by piece as the console has room, so the firmware never
 * waits for a reader.  Freestanding, with no static state.
 */

#ifndef SMLM_READYMADE_REPORT_H
#define SMLM_READYMADE_REPORT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_slot.h"
#include "smlmicro.h"
#include "start.h"

/*
 * What a report states, read once before its first line.  load is the kind of
 * the line that says what became of a present slot's image: damaged, refused or
 * app.
 */
typedef struct smlm_ready_state smlm_ready_state_t;

struct smlm_ready_state {
	smlm_slot_slot_state_t	slot;
	uint8_t			digest[SMLM_SLOT_HEADER_DIGEST_SIZE];
	smlm_slot_line_kind_t	load;
	const char		*rule;		/* of a refusal */
	smlm_device_refusal_t	refusal;
	smlm_app_health_t	app;
	smlm_process_health_t	processes[SMLM_SLOT_REPORT_PROCESSES];
	uint32_t		callers[SMLM_SLOT_REPORT_PROCESSES]
				    [SMLM_HEALTH_CALLERS];
	uint8_t			caller_counts[SMLM_SLOT_REPORT_PROCESSES];
};

/*
 * The firmware's side of the console.  identity is the line that opens each
 * report, a string: the identity line, or the line of a command's result in its
 * place.  The tables are the engine's.  engine is null unless its app was admitted.
 * opening is the opening of the console that is served, 0 while it is closed.
 * While telling, last is the kind of the report's last line, index how many
 * processes or entries of the board's table are behind it and names how many of
 * those were named; callers how many callers of the last process are; and line
 * has the bytes, from sent to length, that the console has not taken.
 */
typedef struct smlm_ready_report smlm_ready_report_t;

struct smlm_ready_report {
	const char		*identity;
	const smlm_kind_t	*kinds;
	const smlm_board_t	*board;
	const smlm_engine_t	*engine;
	uint64_t		 again;		/* no report of a change before */
	uint64_t		 pause;		/* ticks between two of them */
	uint32_t		 opening;
	bool			 telling;
	smlm_slot_line_kind_t	 last;
	uint32_t		 index;
	uint32_t		 names;
	uint32_t		 callers;
	uint32_t		 sent;
	uint32_t		 length;
	char			 line[SMLM_SLOT_ANSWER_LINE_BYTES];
	smlm_ready_state_t	 state;
};

/*
 * Prepares the reports of a firmware that found start and, for a whole image,
 * got err for it from the engine; pause is a stretch of the clock between two
 * reports of a change.
 */
void	smlm_ready_report_begin(smlm_ready_report_t *r, const char *identity,
    const smlm_config_t *config, uint64_t pause,
    const smlm_ready_start_t *start, const smlm_engine_t *engine,
    smlm_err err);

/*
 * The bytes to write now, and in *count how many, or null for none: at the time
 * now, with the console open for the opening-th time, or closed with opening 0.
 * The caller tells how many of them the console took, and asks again while it
 * took them all; with one time given, that ends with the report.
 */
const char	*smlm_ready_report_next(smlm_ready_report_t *r, uint64_t now,
    uint32_t opening, size_t *count);
void		 smlm_ready_report_took(smlm_ready_report_t *r, size_t count);

/*
 * The time from which there is something to write that there was no room or no
 * pause for, or SMLM_NEVER.  A console with room again wakes the firmware too.
 */
uint64_t	 smlm_ready_report_wake(const smlm_ready_report_t *r,
    uint64_t now);

#endif /* !SMLM_READYMADE_REPORT_H */
