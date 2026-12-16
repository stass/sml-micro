/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A seeded fault for expect_compile_error.cmake: a start request that
 * gives the scratch size as the count of stack words, which would give the
 * process a stack of as many words as its scratch has bytes.  Half of a
 * swap of the two; start_words_as_bytes.c is the other half.  C lets a
 * bare integer initialize a struct of one member, so what refuses this is
 * -Wmissing-braces, which the warning set makes an error.  This must not
 * compile.
 */

#include "interp.h"
#include "units.h"

smlm_start_outcome_t smlm_seed_start(const smlm_code_t *code,
    uint32_t *stack, uint32_t scratch_bytes,
    smlm_process_storage_t *storage, smlm_process_t **process);

smlm_start_outcome_t
smlm_seed_start(const smlm_code_t *code, uint32_t *stack,
    uint32_t scratch_bytes, smlm_process_storage_t *storage,
    smlm_process_t **process)
{
	smlm_start_t request;

	request = (smlm_start_t){
		.code = code,
		.stack = stack,
		.entry = smlm_function_id(0),
		.stack_words = scratch_bytes,
		.scratch_bytes = scratch_bytes,
	};
	return (smlm_process_start(&request, storage, process));
}
