/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The engine, with the end of a process and the firing of a timer or a watch
 * reported (app_record.h).
 */

#include "app_record.h"

#define	smlm_peers_serve_timer	recorded_serve_timer
#define	smlm_peers_serve_watch	recorded_serve_watch
/*
 * Stands in the scope of the engine's one end of a process, for the number of
 * its slot, which the slot does not hold.
 */
#define	smlm_process_slot_end(slot, end)				\
	recorded_end(index, (slot), (end))

#include "engine.c"
