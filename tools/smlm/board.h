/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What smlm does to a board: it puts a program into the app slot of the one
 * RP2040 attached to this computer, or removes the one there, hears from the
 * board's firmware what became of it, and for a project's program stays to hear
 * how it fares.
 *
 * The steps, each ending the command at its first failure:
 *
 *  1. picotool is there and new enough;
 *  2. exactly one board is attached; if it runs a firmware, it is asked into
 *     the chip's loader;
 *  3. the identity line in its flash is of SMLMicro and of the slot's format
 *     that this smlm writes; any other board is given back as it was;
 *  4. the header's erase unit is erased, and for a program the image is
 *     written, and then the header;
 *  5. the board is restarted;
 *  6. its firmware's report says what the slot holds and how it fares;
 *  7. a project's program that runs is listened to until it stops, the board
 *     is gone or the person interrupts.  Nothing is sent to the board for it.
 *
 * Before each command that changes the board, the board that step 3 identified
 * must be the only one still.  Nothing here says that a program runs, or that
 * the slot is empty, but on the word of a whole report.
 */

#ifndef SMLM_BOARD_H
#define SMLM_BOARD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "fault_words.h"
#include "project.h"
#include "slot_report.h"
#include "tool_run.h"
#include "usb_devices.h"

/* The longest image that a board's slot holds. */
#define	BOARD_IMAGE_BYTES	SMLM_SLOT_RP2040_CAPACITY

/* What the console gave to a read; a count of bytes otherwise. */
#define	BOARD_CONSOLE_LOST	(-1)

/*
 * A program for a board: its image, of 1 to BOARD_IMAGE_BYTES bytes, that the
 * caller has judged, the project that it was built from, or NULL, and what the
 * image says of a fault.
 */
typedef struct board_program board_program_t;

struct board_program {
	const uint8_t	*image;
	size_t		size;
	const project_t	*project;
	fault_image_t	faults;
};

/*
 * The computer, as the commands use it: its list of devices, picotool, the
 * board's console, a clock and a directory for the files that picotool reads
 * and writes, which is the command's alone.  context is handed to each call.
 */
typedef struct board_host board_host_t;

struct board_host {
	void		*context;
	const char	*directory;
	bool		(*list)(void *context, usb_devices_t *out);
	tool_end_t	(*tool)(void *context, char *const argv[],
			    unsigned seconds, tool_output_t *out);
	/* False while the device has no console that opens. */
	bool		(*open_console)(void *context,
			    const usb_device_t *device);
	/* The bytes read within wait_ms, 0 for none, or BOARD_CONSOLE_LOST. */
	int		(*read_console)(void *context, uint8_t *bytes,
			    size_t room, int wait_ms);
	void		(*close_console)(void *context);
	int64_t		(*now_ms)(void *context);
	void		(*sleep_ms)(void *context, int ms);
	/* Whether the person has asked for the end of the command. */
	bool		(*interrupted)(void *context);
	/* Whether anyone still reads the command's words. */
	bool		(*is_read)(void *context);
	/* The board is SMLMicro's, and the command goes on. */
	void		(*found)(void *context,
			    const smlm_slot_identity_t *identity);
	/* A report of a program that runs; was is all zero with the first. */
	void		(*fares)(void *context,
			    const board_program_t *program,
			    const smlm_slot_report_t *was,
			    const smlm_slot_report_t *report);
};

/* How a command ended. */
typedef enum board_end {
	/* As asked: the program runs, or the slot is empty. */
	BOARD_RUNS,
	BOARD_CLEARED,

	/* No command was sent to a board. */
	BOARD_NO_PICOTOOL,
	BOARD_OLD_PICOTOOL,
	BOARD_NO_FILE,		/* no file in directory could be written */

	/* The board could not be told from others, or left. */
	BOARD_UNLISTED,		/* the list of devices could not be read */
	BOARD_NOT_ONE,		/* devices says how many there are */
	BOARD_EXCHANGED,	/* another attachment than the identified */

	/* The board is not one that this smlm can write. */
	BOARD_FOREIGN,		/* it runs another firmware */
	BOARD_EMPTY_LOADER,	/* in its loader, without SMLMicro */
	BOARD_OTHER_FORMAT,	/* identity says which SMLMicro */
	BOARD_NO_LOADER,	/* it did not go into its loader */
	BOARD_UNREAD,		/* the identity could not be read from it */

	BOARD_WRITE_FAILED,

	/* The slot was written, and the board did not say what it should. */
	BOARD_NO_RESTART,
	BOARD_BACK_IN_LOADER,
	BOARD_NO_CONSOLE,	/* its console did not open */
	BOARD_SILENT,		/* no whole report came */
	BOARD_NO_PROGRAM,
	BOARD_UNREADABLE_SLOT,
	BOARD_OTHER_PROGRAM,	/* the digest is not the image's */
	BOARD_DAMAGED,
	BOARD_REFUSED,		/* report has the rule */
	BOARD_NOT_STARTED,	/* admitted, and not said to run */
	BOARD_PROGRAM_ENDED,	/* report has the processes */
	BOARD_STILL_HOLDS,	/* the slot was to be empty */

	/* The program ran, and smlm no longer hears of it. */
	BOARD_LEFT,		/* the person interrupted, or reads no more */
	BOARD_UNPLUGGED,
	BOARD_FELL_BACK,	/* the board is in its loader */
	BOARD_LOST,		/* it is attached and has no console */

	BOARD_INTERRUPTED,
} board_end_t;

#define	BOARD_REASON_BYTES	160

/*
 * A command's outcome.  changed: a command that erases or writes was sent, so
 * what the slot holds is known only from a report.  in_loader: a board that ran
 * was taken into its loader and may be there still.  tool is how the picotool
 * command that ended the work ended, and reason what it said last.  was is the
 * report that fares() was handed last, all zero before the first.
 */
typedef struct board_outcome board_outcome_t;

struct board_outcome {
	board_end_t		end;
	bool			stop;
	bool			changed;
	bool			in_loader;
	size_t			devices;
	smlm_slot_identity_t	identity;
	board_program_t		program;
	smlm_slot_report_t	was;
	smlm_slot_report_t	report;
	tool_end_t		tool;
	char			reason_untrusted[BOARD_REASON_BYTES];
};

/*
 * Puts the program into the board's slot, or with NULL removes the one there.
 */
void	board_write_slot(const board_host_t *host,
    const board_program_t *program, board_outcome_t *out);

/* Writes what found() tells. */
void	board_say_found(FILE *to, const smlm_slot_identity_t *identity);

/*
 * The next four say what a report has of the program, in the words of its
 * project file, or with project NULL in the report's own numbers.
 */

/* That the program runs, with its devices. */
void	board_say_running(FILE *to, const project_t *project);

/* Each process that ended by a fault, but for the ends that was has too. */
void	board_say_faults(FILE *to, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report);

/* What fares() is told: the faults, and that the program runs with the first. */
void	board_say_fares(FILE *to, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report);

/* Why the board refused the program; release is this smlm's own. */
void	board_say_refusal(FILE *to, const project_t *project,
    const smlm_slot_report_t *report, const char *release);

/* Whether a program that stopped did so otherwise than by returning. */
bool	board_has_fault(const smlm_slot_report_t *report);

/* That the board and this smlm are of two releases, and what to do. */
void	board_say_releases(FILE *to, const smlm_slot_identity_t *identity,
    const char *release);

/* Writes the outcome in words, release being this smlm's own version. */
void	board_say(FILE *to, const board_outcome_t *outcome,
    const char *release);

/*
 * What makes the program of smlm run: in *program, which lives until
 * board_command() returns, or false with its words said and smlm's exit status
 * in *status.  directory is the command's own for its files; interrupted tells
 * that a signal has come, and its end is then to come soon.
 */
typedef bool	board_maker_t(void *context, const char *directory,
    int (*interrupted)(void), board_program_t *program, int *status);

/*
 * smlm run with the program that make makes, which is called before a board is
 * looked for, and with make NULL smlm stop: the whole command on this computer,
 * with its words on standard output and error.  Returns smlm's exit status; a
 * signal that ended the command is in *signo, which is otherwise 0.
 */
int	board_command(board_maker_t *make, void *context, int *signo);

#endif /* !SMLM_BOARD_H */
