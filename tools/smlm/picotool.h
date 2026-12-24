/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The commands that smlm gives picotool, and the readers of what it answers.
 * picotool_command() is the only maker of such a command: every one that
 * erases or writes names an explicit range inside the RP2040's app slot, and
 * every one that touches a device names that device alone.
 */

#ifndef SMLM_PICOTOOL_H
#define SMLM_PICOTOOL_H

#include <stdbool.h>
#include <stddef.h>

#include "tool_run.h"
#include "usb_devices.h"

/* The oldest picotool whose behavior was read. */
#define	PICOTOOL_FLOOR	"2.3.1"

typedef enum picotool_act {
	PICOTOOL_VERSION,
	/* The running firmware is asked to restart into the loader. */
	PICOTOOL_ENTER_LOADER,
	/* The bytes of the identity line are saved to the file. */
	PICOTOOL_READ_IDENTITY,
	PICOTOOL_ERASE_HEADER,
	/* The file is written at the image's place, or at the header's. */
	PICOTOOL_WRITE_IMAGE,
	PICOTOOL_WRITE_HEADER,
	/* The loader is asked to start the firmware. */
	PICOTOOL_RESTART,
} picotool_act_t;

#define	PICOTOOL_ARGUMENTS	12
#define	PICOTOOL_TEXT		1200

/*
 * An argument list, which ends with NULL and points into text: so a command
 * is used where it was made and not copied.
 */
typedef struct picotool_command picotool_command_t;

struct picotool_command {
	char		*argv[PICOTOOL_ARGUMENTS + 1];
	size_t		 count;
	size_t		 used;
	unsigned	 seconds;	/* the most the command may take */
	char		 text[PICOTOOL_TEXT];
};

/*
 * Makes the command of act for device, with the file at path where act has
 * one, of size bytes where it is written.  False when the range that the
 * command would erase or write does not lie in the slot, or the path is too
 * long: there is then no command.
 */
bool	picotool_command(picotool_command_t *out, picotool_act_t act,
    const usb_device_t *device, const char *path, size_t size);

/* Whether the answer to PICOTOOL_VERSION names PICOTOOL_FLOOR or later. */
bool	picotool_version_fits(const tool_output_t *answer);

/*
 * Stores in out, ended by a zero byte, the last line of the answer that holds
 * more than blanks, cut to the room: the reason of a command that failed.  It
 * is untrusted text, and holds no line's end.
 */
void	picotool_last_line(const tool_output_t *answer, char *out, size_t room);

#endif /* !SMLM_PICOTOOL_H */
