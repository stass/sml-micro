/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine, with the end of a process and the firing of a timer reported
 * (app_record.h).
 */

#include "app_record.h"

#define	smlm_peers_serve_timer	recorded_serve_timer
/*
 * Stands in the scope of the engine and of the worker whose process has ended,
 * for the number of its slot, which the slot does not hold.
 */
#define	smlm_process_slot_end(slot, end)				\
	recorded_end((uint32_t)((slot) -				\
	    e->apps[worker.app].peers->slots), (slot), (end))

#include "engine.c"
