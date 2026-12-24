/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The USB devices of a FreeBSD computer (usb_devices.h), from the sysctl nodes
 * of the two drivers that the devices of interest have: an RP2040's loader is
 * a disk (umass) and pico-sdk's console a modem (umodem).  Any user may read
 * them.
 */

#include <sys/types.h>
#include <sys/sysctl.h>

#include <stdio.h>
#include <string.h>

#include "usb_devices.h"
#include "usb_text.h"

/* The units of a driver that are looked at. */
#define	UNITS	32

static const char *const	drivers[] = { "umass", "umodem" };

/* The text of the node dev.DRIVER.UNIT.NAME; false when there is none. */
static bool
node(const char *driver, unsigned unit, const char *name, char *text,
    size_t room)
{
	char path[64];
	size_t length = room - 1;

	(void)snprintf(path, sizeof(path), "dev.%s.%u.%s", driver, unit, name);
	if (sysctlbyname(path, text, &length, NULL, 0) != 0)
		return (false);
	text[length] = '\0';
	return (true);
}

/* The device of USB_VENDOR that a driver's unit is attached to, if any. */
static bool
describe(const char *driver, unsigned unit, usb_device_t *out)
{
	char identity[512], location[256];
	uint16_t vendor;

	if (!node(driver, unit, "%pnpinfo", identity, sizeof(identity)) ||
	    !node(driver, unit, "%location", location, sizeof(location)) ||
	    !usb_text_identity(identity, &vendor, &out->product) ||
	    !usb_text_location(location, &out->bus, &out->address))
		return (false);
	out->attachment = (uint64_t)out->bus << 8 | out->address;
	return (vendor == USB_VENDOR);
}

/* A device whose interfaces have several drivers counts once. */
static bool
listed(const usb_devices_t *devices, const usb_device_t *device)
{
	for (size_t i = 0; i < devices->count && i < USB_DEVICES_KEPT; i++)
		if (devices->items[i].attachment == device->attachment)
			return (true);
	return (false);
}

bool
usb_devices_list(usb_devices_t *out)
{
	usb_device_t device;

	*out = (usb_devices_t){ .count = 0 };
	for (size_t i = 0; i < sizeof(drivers) / sizeof(drivers[0]); i++)
		for (unsigned unit = 0; unit < UNITS; unit++)
			if (describe(drivers[i], unit, &device) &&
			    !listed(out, &device))
				usb_devices_add(out, device);
	return (true);
}

bool
usb_devices_console(const usb_device_t *device,
    char path[static USB_CONSOLE_PATH])
{
	usb_device_t found;
	char name[32];

	for (unsigned unit = 0; unit < UNITS; unit++)
		if (describe("umodem", unit, &found) &&
		    found.attachment == device->attachment &&
		    node("umodem", unit, "ttyname", name, sizeof(name))) {
			(void)snprintf(path, USB_CONSOLE_PATH, "/dev/cua%s",
			    name);
			return (true);
		}
	return (false);
}
