/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The USB devices of a FreeBSD computer (usb_devices.h) and the serial ports of
 * its bridges (serial_ports.h), from the sysctl nodes of the two drivers that
 * the devices of interest have: an RP2040's loader is a disk (umass), and
 * pico-sdk's console and a bridge's serial port are modems (umodem).  Any user
 * may read them.
 */

#include <sys/types.h>
#include <sys/sysctl.h>

#include <stdio.h>
#include <string.h>

#include "serial_ports.h"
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

/* The device that a driver's unit is attached to, if any. */
static bool
attached(const char *driver, unsigned unit, uint16_t *vendor,
    usb_device_t *out)
{
	char identity[512], location[256];

	if (!node(driver, unit, "%pnpinfo", identity, sizeof(identity)) ||
	    !node(driver, unit, "%location", location, sizeof(location)) ||
	    !usb_text_identity(identity, vendor, &out->product) ||
	    !usb_text_location(location, &out->bus, &out->address))
		return (false);
	out->attachment = (uint64_t)out->bus << 8 | out->address;
	return (true);
}

/* The same, of a device of USB_VENDOR alone. */
static bool
describe(const char *driver, unsigned unit, usb_device_t *out)
{
	uint16_t vendor;

	return (attached(driver, unit, &vendor, out) &&
	    vendor == USB_VENDOR);
}

/* The path of the serial port that a unit of umodem gives, once it has one. */
static bool
path_of(unsigned unit, char path[static USB_CONSOLE_PATH])
{
	char name[32];

	if (!node("umodem", unit, "ttyname", name, sizeof(name)))
		return (false);
	(void)snprintf(path, USB_CONSOLE_PATH, "/dev/cua%s", name);
	return (true);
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

	for (unsigned unit = 0; unit < UNITS; unit++)
		if (describe("umodem", unit, &found) &&
		    found.attachment == device->attachment &&
		    path_of(unit, path))
			return (true);
	return (false);
}

/* The serial ports of the device of this attachment. */
static void
ports_of(uint64_t attachment, serial_device_t *out)
{
	char path[USB_CONSOLE_PATH], location[256];
	usb_device_t found;
	uint16_t vendor;
	uint8_t interface;

	for (unsigned unit = 0; unit < UNITS; unit++)
		if (attached("umodem", unit, &vendor, &found) &&
		    found.attachment == attachment && path_of(unit, path) &&
		    node("umodem", unit, "%location", location,
		    sizeof(location)) && usb_text_interface(location, &interface))
			serial_device_add(out, interface, path);
}

/* Whether the port of the device of this attachment is among those kept. */
static bool
has_port(const serial_ports_t *ports, uint64_t attachment)
{
	for (size_t i = 0; i < ports->count && i < SERIAL_PORTS_KEPT; i++)
		if (ports->items[i].attachment == attachment)
			return (true);
	return (false);
}

/* A device is taken at the first of its units and passed over at the others. */
bool
serial_ports_list(serial_ports_t *out)
{
	const serial_bridge_t *bridge;
	usb_device_t found;
	uint16_t vendor;

	*out = (serial_ports_t){ .count = 0 };
	for (unsigned unit = 0; unit < UNITS; unit++) {
		serial_device_t device = { .count = 0 };

		if (!attached("umodem", unit, &vendor, &found) ||
		    (bridge = serial_bridge_of(vendor, found.product)) == NULL ||
		    has_port(out, found.attachment))
			continue;
		ports_of(found.attachment, &device);
		serial_ports_add(out, found.attachment, bridge, &device);
	}
	return (true);
}
