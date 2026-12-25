/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The images of runtime/test/device_apps/ticks/tick.sml, one for each of its
 * entries, which the build writes into the directory this file finds them in.
 */

#include "tick_images.h"

alignas(8) static const uint8_t every_1_ms[] = {
#embed "tick_every1.img"
};

alignas(8) static const uint8_t every_20_ms[] = {
#embed "tick_every20.img"
};

const smlm_tick_program_t smlm_tick_programs[] = {
	{ "every_1_ms", every_1_ms, sizeof(every_1_ms), 1000, 1000000 },
	{ "every_20_ms", every_20_ms, sizeof(every_20_ms), 100, 2000000 },
};
const size_t smlm_tick_program_count = sizeof(smlm_tick_programs) /
    sizeof(smlm_tick_programs[0]);
