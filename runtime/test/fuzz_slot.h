/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the app slot's readers.  An input's first byte chooses the
 * reader, of the header, of the identity line in flash or of the report, and
 * the rest is what it reads.  It checks what each reader promises: what it
 * accepts is byte for byte what a writer makes of the values it gave, a
 * present header's length is within the capacity, and a unit it calls foreign
 * is neither erased nor a header.  A broken promise aborts, which a fuzzing
 * engine reports as a crash.
 */

#ifndef SMLM_FUZZ_SLOT_H
#define SMLM_FUZZ_SLOT_H

#include <stddef.h>
#include <stdint.h>

#include "slot_header.h"
#include "slot_report.h"

/* The first byte of an input, which chooses the reader. */
enum {
	SMLM_FUZZ_SLOT_HEADER,
	SMLM_FUZZ_SLOT_IDENTITY,
	SMLM_FUZZ_SLOT_REPORT,
	SMLM_FUZZ_SLOT_READERS,
};

/* The most bytes of a report's text, its terminating zero included. */
#define SMLM_FUZZ_SLOT_TEXT						\
	((2 * SMLM_SLOT_REPORT_PROCESSES + SMLM_SLOT_REPORT_NAMES + 11) *	\
	SMLM_SLOT_LINE_BYTES)

/*
 * Writes the lines that say report into text, ended by a zero byte, and gives
 * their bytes.  Written apart from the reader and its tables.
 */
size_t	smlm_fuzz_slot_write(const smlm_slot_report_t *report,
	    char text[static SMLM_FUZZ_SLOT_TEXT]);

/* Reads data; aborts if a reader breaks a promise. */
void	smlm_fuzz_slot(const uint8_t *data, size_t size);

#endif /* !SMLM_FUZZ_SLOT_H */
