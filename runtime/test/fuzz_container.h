/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The fuzz target of the container reader.  An input is an image: its
 * bytes, cut to SMLM_FUZZ_CONTAINER_MAX_INPUT, copied into an allocation
 * of exactly their size and read once, then loaded and run.  test_container
 * runs every sample of container_samples.h and the committed findings
 * (runtime/test/fuzz/container) in the gate; fuzz_container_seeds writes the
 * samples, and apps that run, out for a fuzzing engine.
 */

#ifndef SMLM_FUZZ_CONTAINER_H
#define SMLM_FUZZ_CONTAINER_H

#include <stddef.h>
#include <stdint.h>

#include "container.h"

#define	SMLM_FUZZ_CONTAINER_MAX_INPUT	4096

/*
 * Reads the input as above and aborts where the reader breaks a promise
 * the target checks (fuzz_container.c lists them); returns the answer.
 */
smlm_container_rule_t smlm_fuzz_container(const uint8_t *data, size_t size);

/* The entry point of libFuzzer and compatible engines. */
int	LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);

#endif
