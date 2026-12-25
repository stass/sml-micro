/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * A computer with nothing on its USB, in place of the system's list, for the
 * smlm of the tests: whatever is attached to the computer that runs them, no
 * test opens a board's port.
 */

#include "serial_ports.h"
#include "usb_devices.h"

bool
usb_devices_list(usb_devices_t *out)
{
	out->count = 0;
	return (true);
}

bool
usb_devices_console(const usb_device_t *device,
    char path[static USB_CONSOLE_PATH])
{
	(void)device;
	(void)path;
	return (false);
}

bool
serial_ports_list(serial_ports_t *out)
{
	out->count = 0;
	return (true);
}
