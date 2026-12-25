/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <stddef.h>
#include <stdint.h>

#include "board.h"
#include "engine.h"
#include "pins.h"
#include "port_test.h"
#include "smlm_isa.h"
#include "test_to_end.h"

enum { GRANT = 10000 };

bool
smlm_zephyr_run_to_end(const char *name, const smlm_image_t *image,
    void (*started)(void))
{
	const smlm_config_t config = { .apps = 1, .kinds = smlm_kinds_table,
	    .kind_count = SMLM_KINDS_COUNT, .board = &smlm_board,
	    .fast_bytes = 8192, .normal_bytes = 32768 };
	static const smlm_policy_t any = { .entry_count = SMLM_EVERY_ENTRY };
	const uint32_t *stack;
	smlm_engine_t *engine;
	smlm_result_t ran;
	smlm_call_t end;
	smlm_err err;

	if ((engine = smlm_port_test_engine(&config)) == NULL)
		return (false);
	err = smlm_load(engine, image, &any, NULL);
	if (err == SMLM_OK)
		err = smlm_start(engine);
	if (err != SMLM_OK)
		return (smlm_port_test_fail(name, "start", err));
	if (started != NULL)
		started();
	do {
		smlm_port_test_doorbell_clear();
		ran = smlm_run(engine, GRANT, smlm_port_test_now() +
		    5 * smlm_port_test_ms);
		if (ran.reason == SMLM_RUN_IDLE && ran.wake != SMLM_NEVER)
			smlm_port_test_idle_until(ran.wake);
	} while (ran.reason == SMLM_RUN_GRANT || ran.reason == SMLM_RUN_STOP ||
	    (ran.reason == SMLM_RUN_IDLE && ran.wake != SMLM_NEVER));
	if (!smlm_engine_ended(engine, 0, 0, &end, &stack) ||
	    end.result != SMLM_ISA_RESULT_RETURNED)
		return (smlm_port_test_fail(name, "did not return", ran.reason));
	smlm_port_test_quiesce();
	return (true);
}
