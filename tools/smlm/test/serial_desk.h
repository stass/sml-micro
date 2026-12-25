/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A desk with boards on serial ports, for the tests of a load over one: the
 * code of the ready-made firmware's load mode and of its reader of a request,
 * over a memory that judges each write (loader_board.h), behind two wires with
 * the timing of a console's rate.  The wires lose, damage and echo bytes; the
 * board is reset, loses power or its cable at a chosen byte.  Time is the
 * desk's own.  What the firmware's normal mode says is written here.
 */

#ifndef SMLM_SERIAL_DESK_H
#define SMLM_SERIAL_DESK_H

#include "board.h"
#include "loader_board.h"

/* What happens at the byte numbered event_at of both wires, from 0. */
typedef enum desk_event {
	DESK_NOTHING,
	DESK_RESET,		/* by hand */
	DESK_POWER,		/* lost and back */
	DESK_UNPLUG,		/* the bridge's cable */
	DESK_HANG,		/* the firmware, until its watchdog's reset */
} desk_event_t;

/* Whose bytes come back to them. */
typedef enum desk_echo {
	DESK_NO_ECHO,
	DESK_ECHO_BOARD,
	DESK_ECHO_SMLM,
} desk_echo_t;

/* What is behind a port. */
typedef enum desk_port {
	DESK_BOARD,		/* the board */
	DESK_SILENT,		/* nothing that speaks */
	DESK_TEXT,		/* another firmware's text */
	DESK_ANOTHER,		/* a second board, which only says who it is */
	DESK_HELD,		/* a port that another program holds */
	DESK_FORBIDDEN,		/* a port of a group that the person is not in */
	DESK_RATELESS,		/* a port that does not take the rate */
} desk_port_t;

#define	DESK_PORTS	3
#define	DESK_WIRE	8192

/* Bytes under way, each with the time in microseconds when it is there. */
typedef struct desk_wire {
	uint8_t		bytes[DESK_WIRE];
	int64_t		at[DESK_WIRE];
	size_t		first;
	size_t		count;
	int64_t		busy_until;
	/* The bytes from lose_at on, lose_count of them, are lost. */
	size_t		carried;
	size_t		lose_at;
	size_t		lose_count;
} desk_wire_t;

/* A mode of the firmware, or none while the board starts or hangs. */
typedef enum desk_mode {
	DESK_OFF,
	DESK_NORMAL,
	DESK_LOAD,
	DESK_HUNG,
} desk_mode_t;

typedef struct desk {
	/* The board. */
	loader_board_t		board;
	smlm_loader_t		loader;
	smlm_request_reader_t	reader;
	desk_mode_t		mode;
	smlm_reset_record_t	record;
	uint32_t		number;		/* this start's */
	const char		*identity;	/* the line; NULL: BOARD_IDENTITY */
	const char		*prints;	/* the program, after each report */
	bool			fails;		/* any program hangs the firmware */
	bool			deaf;		/* no request is heard */
	int64_t			due;		/* the next start, line or reset */
	int			astray;		/* lines but requests outside a loader */
	bool			line_begins;	/* with the next byte heard */
	int			loads;		/* starts of the load mode */

	/* The wires. */
	desk_wire_t		to_board;
	desk_wire_t		to_host;
	uint32_t		random;
	uint32_t		loss;		/* bytes in a million */
	desk_echo_t		echo;
	desk_event_t		event;
	size_t			event_at;
	bool			happened;

	/* The computer. */
	int64_t			now;		/* in microseconds */
	size_t			rp2040s;
	size_t			port_count;
	desk_port_t		ports[DESK_PORTS];
	bool			open[DESK_PORTS];
	int			wrote[DESK_PORTS];
	bool			unplugged;
	int64_t			back_at;	/* 0: never */
	int64_t			interrupt_at;	/* 0: never */
	uint32_t		drawn;		/* the numbers drawn */
	bool			sent_late;	/* a byte after the interrupt */
	int			tools;		/* the runs of picotool */
	char			said[2048];	/* found() and fares() */
	board_outcome_t		outcome;
} desk_t;

extern desk_t	desk;

/*
 * Lays a new desk with one board on one port, whose slot holds the size bytes at
 * earlier as a program, or none with size 0; desk_clear releases it.
 */
void	desk_lay(const uint8_t *earlier, size_t size);
void	desk_clear(void);

/*
 * One command: smlm run with the size bytes at image, of the project or NULL, or
 * with image NULL smlm stop.  Its words are then in out, of room bytes.
 */
board_end_t	desk_command(const uint8_t *image, size_t size,
    const project_t *project, char *out, size_t room);

/* The calls of the desk's computer. */
extern const board_host_t	desk_host;

/* Whether the slot holds these bytes as its program; none with size 0. */
bool	desk_holds(const uint8_t *image, size_t size);

/* A number of the desk's own run of them. */
uint32_t	desk_random(void);

#endif /* !SMLM_SERIAL_DESK_H */
