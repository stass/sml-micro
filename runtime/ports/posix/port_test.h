/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The POSIX port's structure as the engine sees it, for the port's own
 * tests, which call its functions without an engine run.  Only the port's
 * test build (SMLM_POSIX_TESTING) defines it, so a host links no way to it
 * and reaches the port through smlm_posix.h alone: handed this structure,
 * it could make an engine with smlm_init() outside smlm_posix_init(), with
 * no alarm thread and a doorbell nothing clears.
 */

#ifndef SMLM_POSIX_PORT_TEST_H
#define SMLM_POSIX_PORT_TEST_H

#include "smlm_posix.h"

/* The port structure that smlm_posix_init() hands smlm_init(). */
const smlm_port_t	*smlm_posix_port(const smlm_posix_t *p);

#endif /* !SMLM_POSIX_PORT_TEST_H */
