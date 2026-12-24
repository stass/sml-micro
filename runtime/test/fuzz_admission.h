/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of admission and of the interpreter.  An input of any
 * length decodes to one call of smlm_admit and, when the code is admitted,
 * a run of its function 0:
 *
 *   byte 0, bit 0   the role: set for a test, clear for an app
 *   byte 0, bit 1   set for an image of one class, which enters function 0 and
 *                   has a need of each kind of the target's table; clear for
 *                   an image without a class
 *   byte 1          the byte count of the function table, capped at 252
 *   byte 2          the byte count of the schedule
 *   byte 3          the byte count of the shape section
 *   then            the function table: that many bytes, cut to those present
 *   then            the schedule: that many bytes, cut to those present
 *   then            the shape section: that many bytes, cut to those present
 *   then            the code section: every byte after the shape section
 *
 * A header byte the input does not have reads as zero, and an input is cut
 * to its first SMLM_FUZZ_MAX_INPUT bytes.  Each section is copied into an
 * allocation of exactly its size, and the scratch is one of its own, so a
 * read outside them is a sanitizer report.
 *
 * The run starts function 0 with a stack of exactly its frame and makes at
 * most SMLM_FUZZ_MAX_CALLS calls of the interpreter, stopping after the
 * first that ends the process.  Call i has the quantum of schedule byte
 * i modulo the schedule's length, taken modulo SMLM_FUZZ_MAX_QUANTUM + 1;
 * with no schedule every call has SMLM_FUZZ_MAX_QUANTUM.  The first poll of a
 * call whose schedule byte is SMLM_FUZZ_STOPPED or more finds the stop flag
 * set, and no other poll does.  The process has
 * no object memory.
 */

#ifndef SMLM_FUZZ_ADMISSION_H
#define SMLM_FUZZ_ADMISSION_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "admission.h"
#include "interp.h"
#include "smlm_isa.h"

/* The header's bytes: bytes 0 to 3 above. */
#define	SMLM_FUZZ_HEADER	4
/* The bits of byte 0. */
#define	SMLM_FUZZ_TEST_ROLE	1
#define	SMLM_FUZZ_NEEDS		2
#define	SMLM_FUZZ_MAX_INPUT	4096
#define	SMLM_FUZZ_MAX_TABLE	252
#define	SMLM_FUZZ_MAX_CALLS	256
/* Four windows, so that a schedule's one byte reaches every quantum. */
#define	SMLM_FUZZ_MAX_QUANTUM	128
/* A schedule byte of this or more also has its call stopped at a poll. */
#define	SMLM_FUZZ_STOPPED	128

/*
 * What an input reached: the refusal, when admission refused it; the
 * outcome of the start, when it admitted it (all fields zero, so not
 * started, otherwise); and each
 * result some call of the run returned.
 */
typedef struct smlm_fuzz_report smlm_fuzz_report_t;

struct smlm_fuzz_report {
	smlm_refusal_t		refusal;
	smlm_start_outcome_t	start;
	bool			results[SMLM_ISA_RESULT_COUNT + 1];
};

/*
 * Admits the input and runs the admitted code as above, and aborts where
 * admission or the interpreter breaks a promise the target checks (the
 * comment of fuzz_admission.c lists them).  Returns the outcome of
 * admission and fills *report.
 */
smlm_admission_outcome_t smlm_fuzz_admission(const uint8_t *data,
    size_t size, smlm_fuzz_report_t *report);

/* The entry point of libFuzzer and compatible engines. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
