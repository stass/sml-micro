/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The float vectors as a pass that another test makes (float_steps.c). */

#ifndef SMLM_FLOAT_STEPS_H
#define	SMLM_FLOAT_STEPS_H

#include <stdbool.h>
#include <stdint.h>

/* How many vectors a pass applies. */
extern const uint32_t	smlm_float_steps_vectors;

/*
 * Runs every vector's process once.  Says whether each ended as the
 * specification's run of it does, having written what differs.
 */
bool	smlm_float_steps_pass(void);

#endif /* !SMLM_FLOAT_STEPS_H */
