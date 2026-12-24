/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The USB devices of a Linux computer (usb_devices.h), from sysfs. */

#define	_XOPEN_SOURCE	700

#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "usb_devices.h"

#define	DEVICES		"/sys/bus/usb/devices"
#define	PATH_ROOM	512

/* The number in a device's file; false when it cannot be read. */
static bool
number(const char *device, const char *name, int base, unsigned long *out)
{
	char path[PATH_ROOM], text[32], *end;
	FILE *f;
	bool read;

	(void)snprintf(path, sizeof(path), DEVICES "/%.128s/%s", device, name);
	f = fopen(path, "re");
	if (f == NULL)
		return (false);
	read = fgets(text, sizeof(text), f) != NULL;
	(void)fclose(f);
	if (!read)
		return (false);
	*out = strtoul(text, &end, base);
	return (end != text && (*end == '\n' || *end == '\0'));
}

/*
 * A device's bus and address.  Linux gives an attachment the bus's next
 * address, so the two name the attachment.
 */
static bool
describe(const char *name, unsigned long *vendor, usb_device_t *out)
{
	unsigned long product, bus, address;

	if (!number(name, "idVendor", 16, vendor) ||
	    !number(name, "idProduct", 16, &product) ||
	    !number(name, "busnum", 10, &bus) ||
	    !number(name, "devnum", 10, &address))
		return (false);
	*out = (usb_device_t){
		.attachment = (uint64_t)bus << 8 | address,
		.product = (uint16_t)product,
		.bus = (uint8_t)bus,
		.address = (uint8_t)address,
	};
	return (true);
}

/* An entry of the directory that is a device, not one of its interfaces. */
static bool
is_device(const char *name)
{
	return (name[0] != '.' && strchr(name, ':') == NULL);
}

bool
usb_devices_list(usb_devices_t *out)
{
	const struct dirent *entry;
	unsigned long vendor;
	usb_device_t device;
	bool settled = true;
	DIR *d;

	*out = (usb_devices_t){ .count = 0 };
	d = opendir(DEVICES);
	if (d == NULL)
		return (errno == ENOENT);	/* a computer without USB */
	while ((entry = readdir(d)) != NULL) {
		if (!is_device(entry->d_name))
			continue;
		if (!describe(entry->d_name, &vendor, &device))
			settled = false;
		else if (vendor == USB_VENDOR)
			usb_devices_add(out, device);
	}
	(void)closedir(d);
	return (settled);
}

/* The console that an interface of a device gives, as /dev/ttyACM0. */
static bool
console_of(const char *interface, char path[static USB_CONSOLE_PATH])
{
	char directory[PATH_ROOM];
	const struct dirent *entry;
	bool found = false;
	DIR *d;

	(void)snprintf(directory, sizeof(directory), DEVICES "/%.128s/tty",
	    interface);
	d = opendir(directory);
	if (d == NULL)
		return (false);
	while (!found && (entry = readdir(d)) != NULL)
		if (strncmp(entry->d_name, "ttyACM", 6) == 0) {
			(void)snprintf(path, USB_CONSOLE_PATH, "/dev/%.64s",
			    entry->d_name);
			found = true;
		}
	(void)closedir(d);
	return (found);
}

bool
usb_devices_console(const usb_device_t *device,
    char path[static USB_CONSOLE_PATH])
{
	const struct dirent *entry;
	char name[128] = "";
	unsigned long vendor;
	usb_device_t found;
	bool has = false;
	DIR *d;

	d = opendir(DEVICES);
	if (d == NULL)
		return (false);
	while (name[0] == '\0' && (entry = readdir(d)) != NULL)
		if (is_device(entry->d_name) &&
		    describe(entry->d_name, &vendor, &found) &&
		    vendor == USB_VENDOR &&
		    found.attachment == device->attachment)
			(void)snprintf(name, sizeof(name), "%.120s:",
			    entry->d_name);
	rewinddir(d);
	while (name[0] != '\0' && !has && (entry = readdir(d)) != NULL)
		if (strncmp(entry->d_name, name, strlen(name)) == 0)
			has = console_of(entry->d_name, path);
	(void)closedir(d);
	return (has);
}
