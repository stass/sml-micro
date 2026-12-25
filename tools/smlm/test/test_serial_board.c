/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * smlm run and smlm stop on a board that is loaded over its serial port, against
 * the firmware's own load mode behind two wires that lose, damage, cut and echo
 * (serial_desk.h).  Whatever the wires do, a command that says that the program
 * runs left the image whole in the slot, one that says that there is none left
 * none, and any other left the earlier program, the new one or none.
 */

#define	_XOPEN_SOURCE	700

#include <dirent.h>
#include <stdio.h>
#include <string.h>

#include "board_lines.h"
#include "fuzz_serial_board.h"
#include "loader_line.h"
#include "serial_desk.h"
#include "unit.h"

enum {
	SMALL = 1000,
	KB_10 = 10007,		/* no multiple of the write block */
	KB_100 = 100003,
	RANDOM_LOADS = 3000,
};

#define	FOUND	"Found a Some board, rev 2 running SMLMicro 0.1.0.\n"
#define	RUNS	"Running. It starts by itself whenever the board has power.\n"
#define	UNKNOWN	"What the board holds is not known until it reports: run "	\
		"this again.\n"

static uint8_t	image[BOARD_CAPACITY + 1];
static uint8_t	earlier[700];
static char	words[2048];

static void
lay(void)
{
	if (earlier[0] == 0) {
		for (size_t i = 0; i < sizeof(image); i++)
			image[i] = (uint8_t)(i * 31 + i / 256);
		for (size_t i = 0; i < sizeof(earlier); i++)
			earlier[i] = (uint8_t)(i * 17 + 5);
	}
	desk_lay(earlier, sizeof(earlier));
}

static board_end_t
run(size_t size)
{
	return (desk_command(image, size, NULL, words, sizeof(words)));
}

static board_end_t
stop(void)
{
	return (desk_command(NULL, 0, NULL, words, sizeof(words)));
}

static bool
says(const char *text)
{
	if (strcmp(words, text) == 0)
		return (true);
	fprintf(stderr, "said: %s", words);
	return (false);
}

/* Whether the slot is as the end of a load of size bytes says. */
static bool
ended_right(board_end_t end, size_t size)
{
	if (desk.board.broken != NULL)
		return (false);
	if (end == BOARD_RUNS)
		return (desk_holds(image, size));
	return (desk_holds(image, size) || desk_holds(NULL, 0) ||
	    desk_holds(earlier, sizeof(earlier)));
}

/* ---- the good way ----------------------------------------------------------- */

static void
test_load(smlm_unit_t *unit)
{
	static const size_t sizes[] = { 1, SMLM_SLOT_DATA_BYTES, SMALL, KB_10,
	    KB_100, BOARD_CAPACITY };

	for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
		lay();
		SMLM_CHECK_EQ(unit, run(sizes[i]), BOARD_RUNS);
		SMLM_CHECK(unit, ended_right(BOARD_RUNS, sizes[i]));
		SMLM_CHECK(unit, strcmp(desk.said, FOUND) == 0);
		SMLM_CHECK(unit, says(RUNS));
		SMLM_CHECK_EQ(unit, desk.loads, 1);
		SMLM_CHECK_EQ(unit, desk.tools, 0);
		SMLM_CHECK_EQ(unit, desk.astray, 0);
		printf("%zu bytes: %.2f s from the command to its end\n",
		    sizes[i], (double)(desk.now - 1000000) / 1e6);
		desk_clear();
	}
}

static void
test_stop(smlm_unit_t *unit)
{
	lay();
	SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
	SMLM_CHECK(unit, desk_holds(NULL, 0) && desk.board.broken == NULL);
	SMLM_CHECK(unit, says("Stopped. The board has no program and starts none "
	    "at power on.\n"));
	SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
	SMLM_CHECK(unit, ended_right(BOARD_RUNS, SMALL));
	desk_clear();
}

/* ---- finding the board --------------------------------------------------------- */

/* A port that does not say who the board is gets no byte. */
static void
test_silent_ports(smlm_unit_t *unit)
{
	lay();
	desk.ports[0] = DESK_SILENT;
	(void)run(SMALL);
	SMLM_CHECK_EQ(unit, desk.wrote[0], 0);
	desk.port_count = 2;
	desk.ports[1] = DESK_TEXT;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_NOT_ONE);
	SMLM_CHECK_EQ(unit, desk.wrote[0], 0);
	SMLM_CHECK_EQ(unit, desk.wrote[1], 0);
	SMLM_CHECK(unit, says("No board found.\n"
	    "The serial port /dev/cu.port0 is there, and nothing on it says "
	    "SMLMicro.\n"
	    "The serial port /dev/cu.port1 is there, and nothing on it says "
	    "SMLMicro.\n"
	    "Press the board's reset button and run this again. If a serial "
	    "terminal is open, close it first. A new board needs SMLMicro "
	    "installed before its first program.\n"));
	SMLM_CHECK_EQ(unit, desk.tools, 0);
	desk_clear();
}

static void
test_closed_ports(smlm_unit_t *unit)
{
	lay();
	desk.port_count = 3;
	desk.ports[0] = DESK_HELD;
	desk.ports[1] = DESK_FORBIDDEN;
	desk.ports[2] = DESK_RATELESS;
	SMLM_CHECK_EQ(unit, stop(), BOARD_NOT_ONE);
	SMLM_CHECK(unit, says("No board found.\n"
	    "The serial port /dev/cu.port0 is in use by another program, such as "
	    "a serial terminal. Close that program and run this again.\n"
	    "The serial port /dev/cu.port1 is open to the group dialout alone, "
	    "and your account is not in it. Add it, log in again and run this "
	    "again.\n"
	    "The serial port /dev/cu.port2 does not take 1000000 baud, the rate "
	    "of the board's console. Unplug the board, plug it in and run this "
	    "again. If the port says the same, this computer cannot use a board "
	    "on it.\n"));

	/* The board on the port beside it is found all the same. */
	lay();
	desk.port_count = 2;
	desk.ports[0] = DESK_RATELESS;
	desk.ports[1] = DESK_BOARD;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
	desk_clear();
}

static void
test_board_count(smlm_unit_t *unit)
{
	/* None. */
	lay();
	desk.port_count = 0;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_NOT_ONE);
	SMLM_CHECK(unit, says("No board found. Plug one in with a cable that "
	    "carries data. If it does not run SMLMicro yet, hold BOOTSEL while "
	    "you plug it in.\n"));

	/* Two on serial ports, and one there beside an RP2040. */
	desk.port_count = 2;
	desk.ports[1] = DESK_ANOTHER;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_NOT_ONE);
	SMLM_CHECK(unit, says("2 boards found. Unplug all but one.\n"));
	desk.port_count = 1;
	desk.rp2040s = 1;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_NOT_ONE);
	SMLM_CHECK(unit, says("2 boards found. Unplug all but one.\n"));
	SMLM_CHECK_EQ(unit, desk.wrote[0] + desk.wrote[1], 0);
	SMLM_CHECK_EQ(unit, desk.tools, 0);

	/* An RP2040 beside a port without a board is gone on with. */
	desk.ports[0] = DESK_SILENT;
	SMLM_CHECK_EQ(unit, stop(), BOARD_NO_PICOTOOL);
	SMLM_CHECK_EQ(unit, desk.tools, 1);
	SMLM_CHECK_EQ(unit, desk.wrote[0], 0);

	/* A board beside a silent port is loaded. */
	desk.rp2040s = 0;
	desk.port_count = 2;
	desk.ports[0] = DESK_BOARD;
	desk.ports[1] = DESK_SILENT;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
	SMLM_CHECK_EQ(unit, desk.wrote[1], 0);
	desk_clear();
}

/* Refused before a byte is sent, with the earlier program running on. */
static void
test_unfit(smlm_unit_t *unit)
{
	lay();
	SMLM_CHECK_EQ(unit, run(BOARD_CAPACITY + 1), BOARD_TOO_LARGE);
	SMLM_CHECK(unit, says("The program has 262145 bytes, and this board holds "
	    "at most 262144. Nothing was written.\n"));
	desk.identity = "smlmicro 00000009 0.9 A \x1b[31mboard\n";
	desk.to_host.count = 0;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_NOT_ONE);
	desk.identity = "smlmicro 00000009 0.9 A board\n";
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_OTHER_FORMAT);
	SMLM_CHECK(unit, says("The board runs SMLMicro 0.9 and this smlm builds "
	    "for 0.2. Install SMLMicro 0.2 on the board as you did the first "
	    "time, or use smlm 0.9.\n"));
	SMLM_CHECK_EQ(unit, desk.wrote[0], 0);

	/* The loader's own line says it, where the first one was damaged. */
	desk.identity = NULL;
	desk.board.port.identity = "smlmicro 00000009 0.9 A board\n";
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_OTHER_FORMAT);
	SMLM_CHECK_EQ(unit, desk.loads, 1);
	SMLM_CHECK(unit, desk_holds(earlier, sizeof(earlier)));
	desk_clear();
}

/* ---- wires that fail --------------------------------------------------------------- */

/*
 * One run of bytes lost on either wire, from each byte on in turn, costs a try
 * and not the load.
 */
static void
test_cut_everywhere(smlm_unit_t *unit)
{
	static const size_t lost[] = { 1, 40 };
	size_t loads = 0;

	for (int host = 0; host < 2; host++)
		for (size_t n = 0; n < sizeof(lost) / sizeof(lost[0]); n++)
			for (size_t at = 0;; at++) {
				desk_wire_t *const wire = host ? &desk.to_host :
				    &desk.to_board;
				board_end_t end;

				lay();
				wire->lose_at = at;
				wire->lose_count = lost[n];
				end = run(SMALL);
				SMLM_CHECK_EQ(unit, end, BOARD_RUNS);
				SMLM_CHECK(unit, ended_right(end, SMALL));
				desk_clear();
				loads++;
				if (wire->carried <= at)
					break;
			}
	printf("%zu loads with a cut, each ended with the program\n", loads);
}

/* A reset by hand, a loss of power and the cable, at each byte in turn. */
static void
test_events_everywhere(smlm_unit_t *unit)
{
	static const desk_event_t events[] = { DESK_RESET, DESK_POWER,
	    DESK_UNPLUG };
	size_t loads = 0;

	for (size_t e = 0; e < sizeof(events) / sizeof(events[0]); e++)
		for (size_t at = 0;; at++) {
			board_end_t end;

			lay();
			desk.event = events[e];
			desk.event_at = at;
			end = run(SMALL);
			SMLM_CHECK(unit, ended_right(end, SMALL));
			/* With the last byte of the result, it is done. */
			if (desk.happened && events[e] == DESK_UNPLUG)
				SMLM_CHECK(unit, end == BOARD_PORT_LOST ||
				    end == BOARD_NOT_ONE || (end == BOARD_RUNS &&
				    desk.to_host.count == 0));
			else
				SMLM_CHECK_EQ(unit, end, BOARD_RUNS);
			desk_clear();
			loads++;
			if (!desk.happened)
				break;
		}
	printf("%zu loads with a reset, a loss of power or no cable\n", loads);
}

/* Each operation on the memory in turn fails, half done. */
static void
test_memory_fails(smlm_unit_t *unit)
{
	for (uint32_t at = 1;; at++) {
		lay();
		desk.board.fail_at = at;
		desk.board.fails = BOARD_HALF;
		SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
		SMLM_CHECK(unit, ended_right(BOARD_RUNS, SMALL));
		desk_clear();
		if (!desk.board.failed)
			break;
	}

	/* From the first on, or from the header's write on, they all fail. */
	lay();
	desk.board.fail_at = 1;
	desk.board.fails = BOARD_NOTHING;
	desk.board.keeps_failing = true;
	SMLM_CHECK_EQ(unit, stop(), BOARD_WRITE_FAILED);
	SMLM_CHECK(unit, says("The board could not write its memory. The write did "
	    "not finish. The program may still start at power on. Run smlm stop "
	    "again.\n"));
	desk_clear();
	lay();
	desk.board.fail_at = 5;
	desk.board.fails = BOARD_NOTHING;
	desk.board.keeps_failing = true;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_WRITE_FAILED);
	SMLM_CHECK(unit, says("The board could not write its memory. The write did "
	    "not finish. " UNKNOWN));
	SMLM_CHECK(unit, desk_holds(NULL, 0));
	desk_clear();
}

/*
 * Bytes lost and damaged at random, up to a rate at which many a load fails.
 * Every end is right, and with few losses every load is done.  A report's lines
 * but the first have no check, so a damaged one can say that the board holds
 * something else, or is of another format; none can say that a program runs or
 * is gone.
 */
static void
test_random_losses(smlm_unit_t *unit)
{
	static const uint32_t rates[] = { 20, 100, 500, 2000 };

	for (size_t r = 0; r < sizeof(rates) / sizeof(rates[0]); r++) {
		size_t done = 0;

		for (uint32_t i = 0; i < RANDOM_LOADS / 4; i++) {
			const size_t size = 1 + i * 37 % 5000;
			board_end_t end;

			lay();
			desk.random = 1 + i * 2654435761u;
			desk.loss = rates[r];
			end = i % 5 == 4 ? stop() : run(size);
			SMLM_CHECK(unit, end == BOARD_CLEARED ?
			    desk_holds(NULL, 0) : ended_right(end, size));
			SMLM_CHECK(unit, desk.board.broken == NULL);
			if (end == BOARD_RUNS || end == BOARD_CLEARED)
				done++;
			else
				SMLM_CHECK(unit, end == BOARD_NO_ANSWER ||
				    end == BOARD_WRITE_FAILED ||
				    end == BOARD_SILENT ||
				    end == BOARD_OTHER_PROGRAM ||
				    end == BOARD_OTHER_FORMAT ||
				    end == BOARD_NOT_ONE);
			desk_clear();
		}
		printf("%u of a million bytes lost: %zu of %d commands done, the "
		    "others said so\n", rates[r], done, RANDOM_LOADS / 4);
		SMLM_CHECK(unit, r != 0 || done == RANDOM_LOADS / 4);
	}
}

/* The board's lines come back to it, or smlm's to smlm. */
static void
test_echo(smlm_unit_t *unit)
{
	static const desk_echo_t echoes[] = { DESK_ECHO_BOARD, DESK_ECHO_SMLM };

	for (size_t i = 0; i < sizeof(echoes) / sizeof(echoes[0]); i++) {
		lay();
		desk.echo = echoes[i];
		SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
		SMLM_CHECK(unit, ended_right(BOARD_RUNS, SMALL));
		SMLM_CHECK_EQ(unit, desk.loads, 1);
		SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
		desk_clear();
	}
}

/*
 * What a command that ended amid a frame left in the board's reader does not
 * take the next command's request with it.
 */
static void
test_half_a_line(smlm_unit_t *unit)
{
	static const char half[] = "data 1234";
	int port;
	board_port_t opened;
	serial_ports_t ports;

	lay();
	SMLM_CHECK(unit, desk_host.ports(NULL, &ports));
	port = desk_host.open_port(NULL, &ports.items[0], &opened);
	desk_host.sleep_ms(NULL, 100);
	(void)desk_host.read_port(NULL, port, (uint8_t *)words, 1, 100);
	SMLM_CHECK(unit, desk_host.write_port(NULL, port, (const uint8_t *)half,
	    sizeof(half) - 1));
	desk_host.close_port(NULL, port);
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
	SMLM_CHECK(unit, desk.board.headers == 1);
	/* The first request was heard: no time went by for another. */
	SMLM_CHECK(unit, desk.now < 1000000 + 2500000);
	desk_clear();
}

/* ---- a program that lies ------------------------------------------------------------ */

/* Writes the line with its check behind what is there. */
static void
forge(char *text, size_t room, smlm_loader_line_t line)
{
	const size_t used = strlen(text);
	const size_t length = smlm_loader_line_write(&line,
	    (uint8_t *)text + used, room - used - 1);

	text[used + length] = '\0';
}

/* Whole lines of a loader of another command, right checks and all. */
static void
test_forged_lines(smlm_unit_t *unit)
{
	static char text[1024];
	smlm_loader_line_t line = { .kind = SMLM_SLOT_LOADER_LINE_OPENING,
	    .number = 0x11111111, .brought_by = SMLM_SLOT_BROUGHT_BY_REQUEST };

	SMLM_CHECK(unit, smlm_loader_line_name_board(&line, BOARD_IDENTITY));
	text[0] = '\0';
	forge(text, sizeof(text), line);
	for (uint32_t offset = 0; offset <= SMALL; offset += 384)
		forge(text, sizeof(text), (smlm_loader_line_t){
		    .kind = SMLM_SLOT_LOADER_LINE_EXPECTS,
		    .number = 0x11111111, .offset = offset });
	forge(text, sizeof(text), (smlm_loader_line_t){
	    .kind = SMLM_SLOT_LOADER_LINE_REFUSES, .number = 0x11111111,
	    .rule = SMLM_SLOT_REFUSAL_MEMORY });
	lay();
	desk.prints = text;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_RUNS);
	SMLM_CHECK_EQ(unit, desk.astray, 0);
	SMLM_CHECK(unit, ended_right(BOARD_RUNS, SMALL));
	desk_clear();
}

/* A report by the program that there is none stops nothing. */
static void
test_forged_report(smlm_unit_t *unit)
{
	lay();
	desk.prints = "\n" BOARD_IDENTITY "none\nend\n";
	SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
	SMLM_CHECK(unit, desk_holds(NULL, 0));
	desk_clear();
}

/* ---- a board that fails -------------------------------------------------------------- */

/* The program hangs the firmware as it starts: it is not loaded again. */
static void
test_failing_program(smlm_unit_t *unit)
{
	lay();
	SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
	desk.fails = true;
	desk.loads = 0;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_BACK_IN_LOADER);
	SMLM_CHECK_EQ(unit, desk.loads, 2);
	SMLM_CHECK(unit, says("The program was written, and SMLMicro itself failed "
	    "when the board started: please report it. The board waits for "
	    "another program.\n"));
	/* The board that waits is found, and stopped or loaded as usual. */
	SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
	SMLM_CHECK(unit, strcmp(desk.said, "Found a Some board, rev 2 with "
	    "SMLMicro 0.1.0, which failed there and waits for a program: please "
	    "report it.\n") == 0);
	desk_clear();

	/* The same with the first tries lost. */
	for (size_t lost = 10; lost < 90; lost += 25) {
		lay();
		desk.board.slot[0] = 0;		/* no program to hang on yet */
		desk.fails = true;
		desk.to_board.lose_at = 0;
		desk.to_board.lose_count = lost;
		SMLM_CHECK_EQ(unit, run(SMALL), BOARD_BACK_IN_LOADER);
		desk_clear();
	}
}

/* An RP2040 that is unplugged amid its write, beside a silent port. */
static void
test_unplugged_words(smlm_unit_t *unit)
{
	const board_outcome_t outcome = { .end = BOARD_NOT_ONE,
	    .changed = true, .port_count = 1 };
	FILE *const f = tmpfile();

	SMLM_CHECK(unit, f != NULL);
	board_say(f, &outcome, "0.2");
	rewind(f);
	words[fread(words, 1, sizeof(words) - 1, f)] = '\0';
	fclose(f);
	SMLM_CHECK(unit, says("The board was unplugged. " UNKNOWN));
}

static void
test_no_answer(smlm_unit_t *unit)
{
	lay();
	desk.deaf = true;
	SMLM_CHECK_EQ(unit, run(SMALL), BOARD_NO_ANSWER);
	SMLM_CHECK(unit, says("The board does not answer. Press its reset button "
	    "and run this again. If that does not help, install SMLMicro on it "
	    "again. Nothing was written.\n"
	    "If the board's earlier program does not run, unplug the board and "
	    "plug it in.\n"));
	SMLM_CHECK(unit, desk_holds(earlier, sizeof(earlier)));
	desk_clear();
}

static void
test_cable_words(smlm_unit_t *unit)
{
	lay();
	desk.event = DESK_UNPLUG;
	desk.event_at = 2000;
	SMLM_CHECK_EQ(unit, run(KB_10), BOARD_PORT_LOST);
	SMLM_CHECK(unit, says("The connection to the board was lost. Check the "
	    "cable, plug the board in and run this again. " UNKNOWN));
	SMLM_CHECK(unit, desk_holds(NULL, 0));
	desk_clear();
}

/* At any time: nothing is sent after it. */
static void
test_interrupted(smlm_unit_t *unit)
{
	for (int64_t at = 1000000;; at += 7000) {
		lay();
		desk.interrupt_at = at;
		if (run(SMALL) == BOARD_RUNS)
			break;
		SMLM_CHECK_EQ(unit, desk.outcome.end, BOARD_INTERRUPTED);
		SMLM_CHECK(unit, !desk.sent_late);
		SMLM_CHECK(unit, desk.outcome.changed ||
		    desk_holds(earlier, sizeof(earlier)));
		desk_clear();
	}
	desk_clear();
}

/* ---- while a project's program runs ----------------------------------------------------- */

static const project_t	project = { .file_untrusted = "blink.toml",
	.name_untrusted = "blink" };

static void
test_stay(smlm_unit_t *unit)
{
	/* The cable comes out for good. */
	lay();
	desk.event = DESK_UNPLUG;
	desk.event_at = 4500;
	SMLM_CHECK_EQ(unit, desk_command(image, SMALL, &project, words,
	    sizeof(words)), BOARD_UNPLUGGED);
	SMLM_CHECK(unit, says("The board was unplugged. The program starts again "
	    "when the board has power.\n"));
	SMLM_CHECK(unit, desk_holds(image, SMALL));
	desk_clear();

	/* It comes back at once, and then the person ends the command. */
	lay();
	desk.event = DESK_UNPLUG;
	desk.event_at = 4500;
	desk.back_at = 1000000;
	desk.interrupt_at = 1000000 + 20000000;
	SMLM_CHECK_EQ(unit, desk_command(image, SMALL, &project, words,
	    sizeof(words)), BOARD_LEFT);
	SMLM_CHECK(unit, says("\nThe program runs on. To stop it: smlm stop\n"));
	SMLM_CHECK(unit, desk.happened && !desk.sent_late);
	desk_clear();

	/* The firmware fails under the program, and its watchdog brings the loader. */
	lay();
	desk.event = DESK_HANG;
	desk.event_at = 4500;
	SMLM_CHECK_EQ(unit, desk_command(image, SMALL, &project, words,
	    sizeof(words)), BOARD_FELL_BACK);
	SMLM_CHECK(unit, says("The board went into its loader. If nobody pressed a "
	    "button, SMLMicro itself failed: please report it. Run this "
	    "again.\n"));
	desk_clear();
}

/* ---- the reader ----------------------------------------------------------------------------- */

/* A stream that begins in the middle of a line, and lines past the room. */
static void
test_reader(smlm_unit_t *unit)
{
	static const char stream[] = "smlmicro 00000001 0.1 Half a line\n"
	    "smlmicro 00000001 0.1 A board\n";
	board_lines_t lines;
	board_said_t said;
	int taken = 0;

	board_lines_begin(&lines);
	for (size_t i = 0; i < sizeof(stream) - 1; i++)
		if (board_lines_take(&lines, (uint8_t)stream[i], &said)) {
			SMLM_CHECK(unit, said.names_board && said.kind == 0);
			SMLM_CHECK(unit, strcmp(said.identity.board.untrusted,
			    "A board") == 0);
			taken++;
		}
	SMLM_CHECK_EQ(unit, taken, 1);
	for (size_t i = 0; i < 1000; i++)
		SMLM_CHECK(unit, !board_lines_take(&lines, 'a', &said));
	for (size_t i = 0; i < 31; i++)
		SMLM_CHECK(unit, !board_lines_take(&lines,
		    (uint8_t)stream[34 + i % 30], &said));
}

static void
test_findings_replay(smlm_unit_t *unit)
{
	const struct dirent *entry;
	static uint8_t bytes[65536];
	char path[1024];
	size_t count;
	FILE *f;
	DIR *const d = opendir(SMLM_FUZZ_SERIAL_BOARD_FINDINGS);

	SMLM_CHECK(unit, d != NULL);
	while ((entry = readdir(d)) != NULL) {
		if (entry->d_name[0] == '.')
			continue;
		(void)snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_SERIAL_BOARD_FINDINGS, entry->d_name);
		f = fopen(path, "rb");
		SMLM_CHECK(unit, f != NULL);
		count = fread(bytes, 1, sizeof(bytes), f);
		(void)fclose(f);
		(void)LLVMFuzzerTestOneInput(bytes, count);
	}
	(void)closedir(d);
}

static const smlm_unit_case_t	cases[] = {
	SMLM_UNIT_CASE(test_load),
	SMLM_UNIT_CASE(test_stop),
	SMLM_UNIT_CASE(test_silent_ports),
	SMLM_UNIT_CASE(test_closed_ports),
	SMLM_UNIT_CASE(test_board_count),
	SMLM_UNIT_CASE(test_unfit),
	SMLM_UNIT_CASE(test_cut_everywhere),
	SMLM_UNIT_CASE(test_events_everywhere),
	SMLM_UNIT_CASE(test_memory_fails),
	SMLM_UNIT_CASE(test_random_losses),
	SMLM_UNIT_CASE(test_echo),
	SMLM_UNIT_CASE(test_half_a_line),
	SMLM_UNIT_CASE(test_forged_lines),
	SMLM_UNIT_CASE(test_forged_report),
	SMLM_UNIT_CASE(test_failing_program),
	SMLM_UNIT_CASE(test_unplugged_words),
	SMLM_UNIT_CASE(test_no_answer),
	SMLM_UNIT_CASE(test_cable_words),
	SMLM_UNIT_CASE(test_interrupted),
	SMLM_UNIT_CASE(test_stay),
	SMLM_UNIT_CASE(test_reader),
	SMLM_UNIT_CASE(test_findings_replay),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
