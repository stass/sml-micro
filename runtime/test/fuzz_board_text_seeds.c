/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* Writes the seed corpus of fuzz_board_text to the directory named. */

#include <stdio.h>
#include <string.h>

#include "fuzz_board_text.h"

static int
write_seed(const char *dir, const char *name, smlm_fuzz_board_text_t reader,
    const char *text)
{
	char path[1024];
	FILE *file;
	int n = snprintf(path, sizeof(path), "%s/%s", dir, name);
	bool written;

	if (n < 0 || (size_t)n >= sizeof(path) ||
	    (file = fopen(path, "wb")) == NULL) {
		fprintf(stderr, "fuzz_board_text_seeds: cannot write %s\n",
		    name);
		return (1);
	}
	written = fputc((int)reader, file) != EOF &&
	    fwrite(text, 1, strlen(text), file) == strlen(text);
	return (fclose(file) != 0 || !written);
}

int
main(int argc, char **argv)
{
	int failed = 0;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_board_text_seeds DIR\n");
		return (2);
	}
	failed |= write_seed(argv[1], "version", SMLM_FUZZ_BOARD_TEXT_PICOTOOL,
	    "picotool v2.3.1 (Darwin, AppleClang-21.0.0, Release)\n");
	failed |= write_seed(argv[1], "failure", SMLM_FUZZ_BOARD_TEXT_PICOTOOL,
	    "Loading into Flash:   [====]  40%\r\nERROR: The device returned "
	    "an error\n\n");
	failed |= write_seed(argv[1], "identity", SMLM_FUZZ_BOARD_TEXT_USB,
	    "vendor=0x2e8a product=0x0003 devclass=0x00 devsubclass=0x00 "
	    "devproto=0x00 sernum=\"E0C9125B0D9B\" release=0x0100 mode=host");
	failed |= write_seed(argv[1], "location", SMLM_FUZZ_BOARD_TEXT_USB,
	    "bus=0 hubaddr=1 port=4 devaddr=5 interface=0 ugen=ugen0.5");
	failed |= write_seed(argv[1], "places", SMLM_FUZZ_BOARD_TEXT_PLACES,
	    "need 2 Pin.output led D7\nclass 0 1 main\n"
	    "size 0 96 stack_bytes\nsize 4 8192 heap_space_bytes\n");
	return (failed);
}
