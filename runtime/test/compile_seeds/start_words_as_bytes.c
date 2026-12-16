/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a start request that
 * gives the count of stack words as the scratch size, which would give the
 * process a scratch of as many bytes as its stack has words.  Half of a
 * swap of the two; start_bytes_as_words.c is the other half.  This must
 * not compile.
 */

#include "interp.h"
#include "units.h"

smlm_start_outcome_t smlm_seed_start(const smlm_code_t *code,
    uint32_t *stack, smlm_words_t stack_words,
    smlm_process_storage_t *storage, smlm_process_t **process);

smlm_start_outcome_t
smlm_seed_start(const smlm_code_t *code, uint32_t *stack,
    smlm_words_t stack_words, smlm_process_storage_t *storage,
    smlm_process_t **process)
{
	smlm_start_t request;

	request = (smlm_start_t){
		.code = code,
		.stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = stack_words,
		.scratch_bytes = stack_words,
	};
	return (smlm_process_start(&request, storage, process));
}
