/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the trace reader: any bytes, read as a trace and as a
 * schedule, under limits the input cannot raise.  It checks what the reader
 * promises of every reading: each record it hands on lies within the bytes,
 * follows the one before, and is of a kind with a closed layout at that
 * kind's length; the reading ends; and the end, once given, stays.  A
 * broken promise aborts, which a fuzzing engine reports as a crash.
 */

#ifndef SMLM_FUZZ_TRACE_H
#define SMLM_FUZZ_TRACE_H

#include <stddef.h>
#include <stdint.h>

/* Reads data both ways; aborts if the reader breaks a promise. */
void	smlm_fuzz_trace(const uint8_t *data, size_t size);

#endif /* !SMLM_FUZZ_TRACE_H */
