/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The scripted logical-time mode of the bare-metal ports (scripted.c): one
 * replay of a schedule the firmware links in, which any port builds, behind
 * the five calls below that the port defines.
 */

#ifndef SMLM_SCRIPTED_H
#define	SMLM_SCRIPTED_H

#include <stddef.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * What the port gives the mode.
 *
 * smlm_scripted_record writes one record of the engine's trace, its count
 * bytes in the binary form, to the port's console in the port's own form
 * of a trace line, waiting until the console has taken it; false, with
 * nothing written, when the console has no line for it.  smlm_scripted_say
 * writes one line of the mode's own text, printable ASCII without its
 * newline, in the port's own form of a text line.
 *
 * smlm_scripted_arena returns the arena the port's link places for a memory
 * class: its base and its size in bytes, zero when the port places none of
 * that class; the same answer on every call.
 *
 * smlm_scripted_init makes the port's one engine on the mode's port, whose
 * clock, stop and trace come from the schedule, with no interrupt of the
 * port's that could stop it, since no alarm of a schedule fires:
 * SMLM_ERR_PORT when the machine is not quiet or the port already serves an
 * engine, otherwise smlm_init()'s result.  smlm_scripted_quiesce makes the machine quiet again
 * and forgets that engine.
 */
bool		smlm_scripted_record(const uint8_t *record, size_t count);
void		smlm_scripted_say(const char *line);
smlm_arena_t	smlm_scripted_arena(smlm_memory_class memory_class);
smlm_err	smlm_scripted_init(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg, const smlm_port_t *port);
void		smlm_scripted_quiesce(void);

/*
 * The mode, for the firmware: replays the schedule of size bytes at schedule
 * as smlm does in logical time on a POSIX host.  It reads the schedule whole
 * first, with the runtime's readers of either form under the mode's limits,
 * and runs nothing of one they refuse; then it makes the engine of its init
 * in the arenas the port places, makes the schedule's host calls in order
 * and answers every intake from the schedule.  Each record of the trace the
 * engine writes goes to smlm_scripted_record as it is written; a record the
 * port refuses is one the engine's sink refused, which the engine reports
 * by its overflow record.  Every line of its own text starts "schedule: "
 * and goes to smlm_scripted_say; none holds a byte of the schedule.
 * Returns one of the statuses below.
 */
enum {
	SMLM_SCRIPTED_FOLLOWED = 0,	/* followed to its end */
	SMLM_SCRIPTED_REFUSED = 2,	/* refused, malformed or unsupported;
					   or init's configuration refused */
	SMLM_SCRIPTED_DIVERGED = 4,	/* the run departed from it */
};
int	smlm_scripted(const uint8_t *schedule, size_t size);

#endif /* SMLM_SCRIPTED_H */
