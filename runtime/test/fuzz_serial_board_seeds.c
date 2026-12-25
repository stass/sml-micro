/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * fuzz_serial_board_seeds DIR: writes the seed corpus of fuzz_serial_board to
 * DIR: the port of a board that is loaded, stopped, refuses a frame, waits after
 * the watchdog and runs a program that stops, and of one that is no board.
 */

#include <stdio.h>
#include <string.h>

#include "fuzz_serial_board.h"

/* Lines with a check of zeros, which the target makes right. */
#define	OPENING		"loader 00000000 00000007 request 00000001 0.1 A board\n"
#define	WATCHED		"loader 00000000 00000000 watchdog 00000001 0.1 A board\n"
#define	EXPECTS(offset)	"expects 00000000 00000007 " offset "\n"
#define	RESULT		"\nresult 00000000 00000007 00000001 0.1 A board\n"
#define	IDENTITY	"\nsmlmicro 00000001 0.1 A board\n"
/* The digest of the target's image. */
#define	PRESENT								\
	"present "							\
	"7a12e561363385e9dfeeab326368731c030ed4b374e7f5897ac819159d2884c5\n"
#define	LOADED		OPENING EXPECTS("00000000") EXPECTS("00000180")	\
	EXPECTS("00000190")

static int
write_seed(const char *dir, const char *name, int flags, const char *text)
{
	char path[1024];
	FILE *file;
	int bad;

	if (snprintf(path, sizeof(path), "%s/%s", dir, name) >=
	    (int)sizeof(path) || (file = fopen(path, "wb")) == NULL)
		return (1);
	bad = fputc(flags | SMLM_FUZZ_SERIAL_BOARD_REPAIR, file) == EOF ||
	    fputs(text, file) == EOF;
	return (fclose(file) != 0 || bad);
}

int
main(int argc, char **argv)
{
	int bad = 0;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_serial_board_seeds DIR\n");
		return (2);
	}
	bad |= write_seed(argv[1], "run", 0, IDENTITY "none\nend\n" LOADED
	    RESULT PRESENT "app running\nend\n");
	bad |= write_seed(argv[1], "stay", SMLM_FUZZ_SERIAL_BOARD_STAY,
	    IDENTITY "none\nend\n" LOADED RESULT PRESENT "app running\nend\n"
	    IDENTITY PRESENT "app stopped\nend\n");
	bad |= write_seed(argv[1], "stop", SMLM_FUZZ_SERIAL_BOARD_STOP,
	    IDENTITY "foreign\nend\n" OPENING RESULT "none\nend\n");
	bad |= write_seed(argv[1], "refused", 0, IDENTITY OPENING
	    "refuses 00000000 00000007 memory\n" LOADED);
	bad |= write_seed(argv[1], "watchdog", 0, "\n" WATCHED LOADED WATCHED);
	bad |= write_seed(argv[1], "other", SMLM_FUZZ_SERIAL_BOARD_LOST,
	    "uart:~$ help\n");
	return (bad);
}
