/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The run's frame of a test firmware on the Zephyr port, and its lines. */

#ifndef SMLM_ZEPHYR_RUN_H
#define	SMLM_ZEPHYR_RUN_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_run.h"

/*
 * begin writes the ready line and takes the runner's one line. A reset line is
 * acknowledged and answered by a reset; a start line, in a boot that found no
 * watchdog running, opens the result block, and begin returns. Any other line
 * is refused, and the engine thread waits for good. say writes a line of the
 * test's own text, and value one of a name and a number. trace writes one
 * record of a replay trace, false when the format has no line for it. end
 * writes the end line with the test's result and waits for good.
 */
void	smlm_zephyr_run_begin(uint32_t build);
void	smlm_zephyr_run_say(const char *line);
void	smlm_zephyr_run_value(const char *name, uint32_t value);
bool	smlm_zephyr_run_trace(const uint8_t *record, size_t count);
[[noreturn]] void	smlm_zephyr_run_end(smlm_run_result_t result,
			    uint32_t status);

#endif /* SMLM_ZEPHYR_RUN_H */
