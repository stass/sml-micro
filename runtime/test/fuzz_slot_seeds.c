/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Writes the seed corpus of the app slot's readers' fuzz target into the
 * directory its argument names: a header, an identity line and three reports.
 */

#include <stdio.h>
#include <string.h>

#include "fuzz_slot.h"

#define IDENTITY	"smlmicro 00000001 0.1.0 Raspberry Pi Pico\n"
#define PRESENT								\
	IDENTITY "present "						\
	"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n"

/* Writes reader's byte and then bytes to dir/name; gives 0, or 1 on failure. */
static int
write_seed(const char *dir, const char *name, uint8_t reader,
    const void *bytes, size_t count)
{
	char path[1024];
	FILE *file;
	int n = snprintf(path, sizeof(path), "%s/%s", dir, name);
	bool written;

	if (n < 0 || (size_t)n >= sizeof(path) ||
	    (file = fopen(path, "wb")) == NULL) {
		fprintf(stderr, "fuzz_slot_seeds: cannot write %s\n", name);
		return (1);
	}
	written = fputc(reader, file) != EOF &&
	    fwrite(bytes, 1, count, file) == count;
	return (fclose(file) != 0 || !written);
}

int
main(int argc, char **argv)
{
	const char *none = IDENTITY "none\nend\n";
	const char *result = "result d6ba7cea 00000007 00000001 0.1.0 Pico\n"
	    "none\nend\n";
	const char *refused = PRESENT "refused in_use\nneed 00000002\n"
	    "name GP0\nname GP1\nend\n";
	const char *runs = PRESENT "app running\n"
	    "process 00000000 00000003 live 00000000\n"
	    "faulted divide_by_zero 0000001c\ncaller 00000024\nend\n";
	uint8_t header[SMLM_SLOT_HEADER_SIZE + 4];
	int failed = 0;

	if (argc != 2) {
		fprintf(stderr, "usage: fuzz_slot_seeds DIR\n");
		return (2);
	}
	memset(header, SMLM_SLOT_ERASED_BYTE, sizeof(header));
	smlm_slot_put_header(header, &(smlm_slot_header_fields_t){
	    .magic = SMLM_SLOT_MAGIC, .format = SMLM_SLOT_FORMAT,
	    .length = 4096 });
	failed |= write_seed(argv[1], "header", SMLM_FUZZ_SLOT_HEADER, header,
	    sizeof(header));
	failed |= write_seed(argv[1], "identity", SMLM_FUZZ_SLOT_IDENTITY,
	    IDENTITY, strlen(IDENTITY));
	failed |= write_seed(argv[1], "report_none", SMLM_FUZZ_SLOT_REPORT, none,
	    strlen(none));
	failed |= write_seed(argv[1], "report_result", SMLM_FUZZ_SLOT_REPORT,
	    result, strlen(result));
	failed |= write_seed(argv[1], "report_refused", SMLM_FUZZ_SLOT_REPORT,
	    refused, strlen(refused));
	failed |= write_seed(argv[1], "report_runs", SMLM_FUZZ_SLOT_REPORT, runs,
	    strlen(runs));
	return (failed);
}
