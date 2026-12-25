/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The outcomes of board.h in words.  Text from a board or from picotool goes
 * through the escaping funnel.
 */

#include <errno.h>
#include <inttypes.h>
#include <string.h>

#include "board.h"
#include "picotool.h"
#include "section_file.h"

#ifdef __APPLE__
#define	GET_PICOTOOL	"brew install picotool"
#else
#define	GET_PICOTOOL	"see https://github.com/raspberrypi/picotool"
#endif

static void
put(FILE *to, const char *text)
{
#ifdef SMLM_BOARD_SEED_RAW_TEXT
	fputs(text, to);
#else
	put_untrusted(to, (untrusted_text_t){ text });
#endif
}

/* The file to drag, with the release it is of. */
static void
say_file(FILE *to, const char *release)
{
	fprintf(to, "the file for your board, such as "
	    "smlmicro-%s-kb2040.uf2,", release);
}

/* What the person knows of the slot after a command that changed it. */
static void
say_unknown(FILE *to, const board_outcome_t *o)
{
	if (!o->changed)
		fputs("Nothing was written.\n", to);
	else if (o->stop)
		fputs("The program may still start at power on. Run smlm "
		    "stop again.\n", to);
	else
		fputs("What the board holds is not known until it reports: "
		    "run this again.\n", to);
}

/* The picotool command that ended the work, and its own last words. */
static void
say_tool(FILE *to, const board_outcome_t *o)
{
	if (o->tool == TOOL_STOPPED)
		fputs("picotool did not end in time and was stopped.\n", to);
	else if (o->tool == TOOL_FAILED && o->reason_untrusted[0] != '\0') {
		fputs("picotool said: ", to);
		put(to, o->reason_untrusted);
		fputc('\n', to);
	}
}

/* The serial ports on which no board was heard, and what to do about each. */
static void
say_ports(FILE *to, const board_outcome_t *o)
{
	const board_port_t *port;
	bool silent = false;

	fputs("No board found.\n", to);
	for (size_t i = 0; i < o->port_count; i++) {
		port = &o->ports[i];
		fputs("The serial port ", to);
		put(to, port->path_untrusted);
		if (port->error == 0) {
			fputs(" is there, and nothing on it says SMLMicro.\n",
			    to);
			silent = true;
		} else if (port->error == EBUSY) {
			fputs(" is in use by another program, such as a serial "
			    "terminal. Close that program and run this again.\n",
			    to);
		} else if (port->error == EINVAL) {
			fprintf(to, " does not take %" PRIu32 " baud, the rate "
			    "of the board's console. Unplug the board, plug it "
			    "in and run this again. If the port says the same, "
			    "this computer cannot use a board on it.\n",
			    port->baud);
		} else if (port->group_untrusted[0] != '\0') {
			fputs(" is open to the group ", to);
			put(to, port->group_untrusted);
			fputs(" alone, and your account is not in it. Add it, "
			    "log in again and run this again.\n", to);
		} else {
			fprintf(to, " could not be opened: %s. Unplug the board, "
			    "plug it in and run this again.\n",
			    strerror(port->error));
		}
	}
	if (silent)
		fputs("Press the board's reset button and run this again. If a "
		    "serial terminal is open, close it first. A new board needs "
		    "SMLMicro installed before its first program.\n", to);
}

static void
say_devices(FILE *to, const board_outcome_t *o)
{
	if (o->devices == 0 && o->port_count > 0 && !o->changed) {
		say_ports(to, o);
		return;
	}
	if (o->devices == 0)
		fputs(o->changed ? "The board was unplugged. " :
		    "No board found. Plug one in with a cable that carries "
		    "data. If it does not run SMLMicro yet, hold BOOTSEL "
		    "while you plug it in.\n", to);
	else
		fprintf(to, "%zu boards found. Unplug all but one.%s",
		    o->devices, o->changed ? " " : "\n");
	if (o->changed)
		say_unknown(to, o);
}

void
board_say_releases(FILE *to, const smlm_slot_identity_t *identity,
    bool serial, const char *release)
{
	fputs("The board runs SMLMicro ", to);
	put(to, identity->version.untrusted);
	fprintf(to, " and this smlm builds for %s. ", release);
	if (serial) {
		fprintf(to, "Install SMLMicro %s on the board as you did the "
		    "first time, or use smlm ", release);
	} else {
		fputs("Drag ", to);
		say_file(to, release);
		fputs(" onto the board, or use smlm ", to);
	}
	put(to, identity->version.untrusted);
	fputs(".\n", to);
}

/* After a stop whose report did not come: a run's words say what to do. */
static void
say_may_start(FILE *to, const board_outcome_t *o)
{
	if (o->stop && o->changed)
		say_unknown(to, o);
}

void
board_say_found(FILE *to, const smlm_slot_identity_t *identity, bool failed)
{
	fputs("Found a ", to);
	put(to, identity->board.untrusted);
	fputs(failed ? " with SMLMicro " : " running SMLMicro ", to);
	put(to, identity->version.untrusted);
	fputs(failed ? ", which failed there and waits for a program: please "
	    "report it.\n" : ".\n", to);
}

static void
say_end(FILE *to, const board_outcome_t *o, const char *release)
{
	switch (o->end) {
	case BOARD_RUNS:
		board_say_running(to, o->program.project);
		return;
	case BOARD_CLEARED:
		fputs("Stopped. The board has no program and starts none at "
		    "power on.\n", to);
		return;
	case BOARD_NO_PICOTOOL:
		fputs("picotool is missing. Get it with: " GET_PICOTOOL "\n",
		    to);
		return;
	case BOARD_OLD_PICOTOOL:
		fputs("picotool is older than " PICOTOOL_FLOOR ", or did not "
		    "say its version. Get a new one with: " GET_PICOTOOL "\n",
		    to);
		return;
	case BOARD_NO_FILE:
		fputs("The files for picotool could not be written to the "
		    "directory for temporary files. ", to);
		say_unknown(to, o);
		return;
	case BOARD_UNLISTED:
		fputs("This computer's list of USB devices could not be "
		    "read. ", to);
		say_unknown(to, o);
		return;
	case BOARD_NOT_ONE:
		say_devices(to, o);
		return;
	case BOARD_EXCHANGED:
		fputs("The board was unplugged or restarted in between. ", to);
		say_unknown(to, o);
		return;
	case BOARD_FOREIGN:
		fputs("This board does not run SMLMicro yet. Hold BOOTSEL, "
		    "plug it in, and drag ", to);
		say_file(to, release);
		fputs(" onto the drive that appears.\n", to);
		return;
	case BOARD_EMPTY_LOADER:
		fputs("The board is in its loader and holds no SMLMicro. "
		    "Drag ", to);
		say_file(to, release);
		fputs(" onto its drive, RPI-RP2.\n", to);
		return;
	case BOARD_OTHER_FORMAT:
		board_say_releases(to, &o->identity, o->serial, release);
		say_may_start(to, o);
		return;
	case BOARD_NO_LOADER:
		fputs("The board did not go into its loader. Hold BOOTSEL, "
		    "plug it in, and run this again.\n", to);
		say_tool(to, o);
		return;
	case BOARD_UNREAD:
		fputs("The board could not be read. Nothing was written.\n",
		    to);
		say_tool(to, o);
		return;
	case BOARD_WRITE_FAILED:
		if (o->memory_failed)
			fputs("The board could not write its memory. ", to);
		fputs("The write did not finish. ", to);
		say_unknown(to, o);
		say_tool(to, o);
		return;
	case BOARD_TOO_LARGE:
		fprintf(to, "The program has %zu bytes, and this board holds at "
		    "most %" PRIu32 ". Nothing was written.\n",
		    o->program.size, o->capacity);
		return;
	case BOARD_NO_NUMBER:
		fputs("This computer gave no random number, which a load needs. "
		    "Nothing was written.\n", to);
		return;
	case BOARD_NO_ANSWER:
		fputs("The board does not answer. Press its reset button and run "
		    "this again. If that does not help, install SMLMicro on it "
		    "again. Nothing was written.\n", to);
		return;
	case BOARD_PORT_LOST:
		fputs("The connection to the board was lost. Check the cable, "
		    "plug the board in and run this again. ", to);
		say_unknown(to, o);
		return;
	case BOARD_NO_RESTART:
		fputs("The board was written and did not restart. Unplug it "
		    "and plug it in. ", to);
		say_unknown(to, o);
		say_tool(to, o);
		return;
	case BOARD_BACK_IN_LOADER:
		if (o->serial) {
			fputs("The program was written, and SMLMicro itself "
			    "failed when the board started: please report it. The "
			    "board waits for another program.\n", to);
			return;
		}
		fputs("The board went back to its loader instead of starting. "
		    "If no button was held, SMLMicro itself failed: please "
		    "report it.\n", to);
		say_may_start(to, o);
		return;
	case BOARD_NO_CONSOLE:
		fputs("The board was written and restarted, and its serial "
		    "console could not be opened. Another program may hold "
		    "it, or your account may not use serial ports. ", to);
		say_unknown(to, o);
		return;
	case BOARD_SILENT:
		fputs("The board was written and restarted, and has not "
		    "reported. ", to);
		say_unknown(to, o);
		return;
	case BOARD_NO_PROGRAM:
		fputs("The board has no program. Run it again.\n", to);
		return;
	case BOARD_UNREADABLE_SLOT:
		fputs("The board holds no program that this SMLMicro can "
		    "read. Run it again.\n", to);
		return;
	case BOARD_OTHER_PROGRAM:
		fputs("The board holds another program than the one written. "
		    "Run it again.\n", to);
		return;
	case BOARD_DAMAGED:
		fputs("The program on the board is damaged. Run it again.\n",
		    to);
		return;
	case BOARD_REFUSED:
		board_say_refusal(to, o->program.project, &o->report,
		    o->serial, release);
		return;
	case BOARD_NOT_STARTED:
		fputs("The board holds the program and has not said that it "
		    "runs.\n", to);
		board_say_faults(to, &o->program, &o->was, &o->report);
		return;
	case BOARD_PROGRAM_ENDED:
		board_say_faults(to, &o->program, &o->was, &o->report);
		fputs(board_has_fault(&o->report) ?
		    "The program stopped. The board is ready: fix the "
		    "program and run it again.\n" :
		    "The program came to its end. The board is ready.\n", to);
		return;
	case BOARD_STILL_HOLDS:
		fputs("The board still holds a program. ", to);
		say_unknown(to, o);
		return;
	case BOARD_LEFT:
		fputs("\nThe program runs on. To stop it: smlm stop\n", to);
		return;
	case BOARD_UNPLUGGED:
		fputs("The board was unplugged. The program starts again when "
		    "the board has power.\n", to);
		return;
	case BOARD_FELL_BACK:
		fputs("The board went into its loader. If nobody pressed a "
		    "button, SMLMicro itself failed: please report it. Run "
		    "this again.\n", to);
		return;
	case BOARD_LOST:
		fputs("The board no longer answers. Unplug it and plug it in: "
		    "the program starts again.\n", to);
		return;
	case BOARD_INTERRUPTED:
		fputs("Interrupted. ", to);
		say_unknown(to, o);
		return;
	}
}

void
board_say(FILE *to, const board_outcome_t *o, const char *release)
{
	say_end(to, o, release);
	if (o->in_loader && o->serial)
		fputs("If the board's earlier program does not run, unplug the "
		    "board and plug it in.\n", to);
	else if (o->in_loader)
		fputs("If the board is still in its loader, unplug it and "
		    "plug it in.\n", to);
}
