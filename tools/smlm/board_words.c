/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The outcomes of board.h in words.  Text from a board or from picotool goes
 * through the escaping funnel.
 */

#include <inttypes.h>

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

static void
say_devices(FILE *to, const board_outcome_t *o)
{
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

/* The rule that a refused program broke, and what the board has instead. */
static void
say_refusal(FILE *to, const smlm_slot_report_t *report)
{
	fputs("The board refused the program: ", to);
	put(to, report->rule.untrusted);
	if (report->has_need)
		fprintf(to, ", need %" PRIu32, report->need);
	if (report->held_by == SMLM_SLOT_LINE_KIND_HOLDER)
		fprintf(to, ", held by need %" PRIu32, report->holder);
	else if (report->held_by == SMLM_SLOT_LINE_KIND_RESERVED)
		fputs(", which the board's firmware uses itself", to);
	fputc('.', to);
	if (report->name_count > 0)
		fputs(" It has:", to);
	for (uint32_t i = 0; i < report->name_count; i++) {
		fputc(' ', to);
		put(to, report->names[i].untrusted);
	}
	fputs("\nThe board runs no program until this is put right.\n", to);
}

/* Each process that last ended by a fault. */
static void
say_faults(FILE *to, const smlm_slot_report_t *report)
{
	for (uint32_t i = 0; i < report->process_count; i++) {
		const smlm_slot_process_t *p = &report->processes[i];

		if (p->end != SMLM_SLOT_LINE_KIND_FAULTED)
			continue;
		fprintf(to, "Process %" PRIu32 " of class %" PRIu32
		    " stopped: ", p->slot, p->class_number);
		put(to, p->fault.untrusted);
		fprintf(to, " at code offset %" PRIu32 ".\n", p->offset);
	}
}

static void
say_other_format(FILE *to, const board_outcome_t *o, const char *release)
{
	fputs("The board runs SMLMicro ", to);
	put(to, o->identity.version.untrusted);
	fprintf(to, " and this smlm builds for %s. Drag ", release);
	say_file(to, release);
	fputs(" onto the board, or use smlm ", to);
	put(to, o->identity.version.untrusted);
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
board_say_found(FILE *to, const smlm_slot_identity_t *identity)
{
	fputs("Found a ", to);
	put(to, identity->board.untrusted);
	fputs(" running SMLMicro ", to);
	put(to, identity->version.untrusted);
	fputs(".\n", to);
}

static void
say_end(FILE *to, const board_outcome_t *o, const char *release)
{
	switch (o->end) {
	case BOARD_RUNS:
		fputs("Running. It starts by itself whenever the board has "
		    "power.\n", to);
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
		say_other_format(to, o, release);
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
		fputs("The write did not finish. ", to);
		say_unknown(to, o);
		say_tool(to, o);
		return;
	case BOARD_NO_RESTART:
		fputs("The board was written and did not restart. Unplug it "
		    "and plug it in. ", to);
		say_unknown(to, o);
		say_tool(to, o);
		return;
	case BOARD_BACK_IN_LOADER:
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
		say_refusal(to, &o->report);
		return;
	case BOARD_NOT_STARTED:
		fputs("The board holds the program and has not said that it "
		    "runs.\n", to);
		say_faults(to, &o->report);
		return;
	case BOARD_PROGRAM_ENDED:
		say_faults(to, &o->report);
		fputs("The program stopped. The board is ready: fix the "
		    "program and run it again.\n", to);
		return;
	case BOARD_STILL_HOLDS:
		fputs("The board still holds a program. ", to);
		say_unknown(to, o);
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
	if (o->in_loader)
		fputs("If the board is still in its loader, unplug it and "
		    "plug it in.\n", to);
}
