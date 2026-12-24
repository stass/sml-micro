/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What smlm does to a board: it puts a program into the app slot of the one
 * RP2040 attached to this computer, or removes the one there, and hears from
 * the board's firmware what became of it.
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
 *  6. its firmware's report says what the slot holds and how it fares.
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

#include "slot_report.h"
#include "tool_run.h"
#include "usb_devices.h"

/* The longest image that a board's slot holds. */
#define	BOARD_IMAGE_BYTES	SMLM_SLOT_RP2040_CAPACITY

/* What the console gave to a read; a count of bytes otherwise. */
#define	BOARD_CONSOLE_LOST	(-1)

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
	/* The board is SMLMicro's, and the command goes on. */
	void		(*found)(void *context,
			    const smlm_slot_identity_t *identity);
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

	BOARD_INTERRUPTED,
} board_end_t;

#define	BOARD_REASON_BYTES	160

/*
 * A command's outcome.  changed: a command that erases or writes was sent, so
 * what the slot holds is known only from a report.  in_loader: a board that ran
 * was taken into its loader and may be there still.  tool is how the picotool
 * command that ended the work ended, and reason what it said last.
 */
typedef struct board_outcome board_outcome_t;

struct board_outcome {
	board_end_t		end;
	bool			stop;
	bool			changed;
	bool			in_loader;
	size_t			devices;
	smlm_slot_identity_t	identity;
	smlm_slot_report_t	report;
	tool_end_t		tool;
	char			reason_untrusted[BOARD_REASON_BYTES];
};

/*
 * Puts the image, of 1 to BOARD_IMAGE_BYTES bytes, into the board's slot, or
 * with image NULL removes the program there.  The caller has judged the image.
 */
void	board_write_slot(const board_host_t *host, const uint8_t *image,
    size_t size, board_outcome_t *out);

/* Writes what found() tells. */
void	board_say_found(FILE *to, const smlm_slot_identity_t *identity);

/* Writes the outcome in words, release being this smlm's own version. */
void	board_say(FILE *to, const board_outcome_t *outcome,
    const char *release);

/*
 * smlm run with an image that is judged, and with NULL smlm stop: the whole
 * command on this computer, with its words on standard output and error.
 * Returns smlm's exit status; a signal that ended the command is in *signo,
 * which is otherwise 0.
 */
int	board_command(const uint8_t *image, size_t size, int *signo);

#endif /* !SMLM_BOARD_H */
