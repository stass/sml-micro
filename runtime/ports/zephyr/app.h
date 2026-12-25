/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A firmware that holds one program: between the program's code, which is
 * compiled with the runtime (app.c), and what a person sees when it fails, which
 * the firmware's own code shows.
 */

#ifndef SMLM_ZEPHYR_APP_H
#define	SMLM_ZEPHYR_APP_H

#include <stdint.h>

/* How many flashes tell of each failure. */
enum {
	SMLM_ZEPHYR_APP_REFUSED = 1,
	SMLM_ZEPHYR_APP_ENDED = 2,
	SMLM_ZEPHYR_APP_FIRMWARE = 3,
};

/*
 * Stops the firmware and shows the flashes, over and over, until a reset: from
 * any context, also with interrupts masked.
 */
[[noreturn]] void	smlm_zephyr_app_failed(uint32_t flashes);

#endif /* !SMLM_ZEPHYR_APP_H */
