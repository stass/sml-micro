/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The float vectors on a firmware as linked, one pass of them (float_steps.h),
 * as a port's shared test.
 */

#include <stdbool.h>

#include "float_steps.h"
#include "port_test.h"

bool
smlm_port_test_run(void)
{
	bool ok = smlm_float_steps_pass();

	smlm_port_test_value("float_steps", "vectors",
	    smlm_float_steps_vectors);
	return (smlm_port_test_report("float_steps", ok));
}

/* No device interrupts. */
void
smlm_port_test_device_irq(void)
{
}
