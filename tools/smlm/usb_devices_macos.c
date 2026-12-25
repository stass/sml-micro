/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The USB devices of a Mac (usb_devices.h) and the serial ports of its bridges
 * (serial_ports.h), from IOKit's registry.
 */

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <string.h>

#include "serial_ports.h"
#include "usb_devices.h"

/* The value of a number property of the device; false when it has none yet. */
static bool
number(io_service_t service, CFStringRef name, uint64_t *out)
{
	CFTypeRef value;
	int64_t read = 0;
	bool found;

	value = IORegistryEntryCreateCFProperty(service, name,
	    kCFAllocatorDefault, 0);
	if (value == NULL)
		return (false);
	found = CFGetTypeID(value) == CFNumberGetTypeID() &&
	    CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &read);
	CFRelease(value);
	*out = (uint64_t)read;
	return (found);
}

/*
 * What the registry says of one device; false when it does not say all of it.
 * Of another vendor's device only *vendor is wanted, and filled.
 * The bus is the first byte of the location, as libusb numbers buses here.
 */
static bool
describe(io_service_t service, uint64_t *vendor, uint64_t *location,
    usb_device_t *out)
{
	uint64_t product, address, session;

	if (!number(service, CFSTR("idVendor"), vendor))
		return (false);
	if (*vendor != USB_VENDOR)
		return (true);
	if (!number(service, CFSTR("idProduct"), &product) ||
	    !number(service, CFSTR("locationID"), location) ||
	    !number(service, CFSTR("USB Address"), &address) ||
	    !number(service, CFSTR("sessionID"), &session))
		return (false);
	*out = (usb_device_t){
		.attachment = session,
		.product = (uint16_t)product,
		.bus = (uint8_t)(*location >> 24),
		.address = (uint8_t)address,
	};
	return (true);
}

static bool
all_devices(io_iterator_t *out)
{
	CFMutableDictionaryRef matching = IOServiceMatching("IOUSBHostDevice");

	/* The call takes the reference to matching. */
	return (matching != NULL && IOServiceGetMatchingServices(
	    kIOMainPortDefault, matching, out) == KERN_SUCCESS);
}

/*
 * Two devices at one location are the attachment that has ended and the new
 * one, which the registry shows together for a moment.
 */
bool
usb_devices_list(usb_devices_t *out)
{
	uint64_t locations[USB_DEVICES_KEPT];
	uint64_t vendor, location;
	io_iterator_t iterator;
	io_service_t service;
	usb_device_t device;
	bool settled = true;

	*out = (usb_devices_t){ .count = 0 };
	if (!all_devices(&iterator))
		return (false);
	while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
		if (!describe(service, &vendor, &location, &device)) {
			settled = false;
		} else if (vendor == USB_VENDOR) {
			for (size_t i = 0; i < out->count &&
			    i < USB_DEVICES_KEPT; i++)
				if (locations[i] == location)
					settled = false;
			if (out->count < USB_DEVICES_KEPT)
				locations[out->count] = location;
			usb_devices_add(out, device);
		}
		(void)IOObjectRelease(service);
	}
	settled = settled && IOIteratorIsValid(iterator);
	(void)IOObjectRelease(iterator);
	return (settled);
}

/* The path of the console below the device in the registry. */
static bool
console_below(io_service_t service, char path[static USB_CONSOLE_PATH])
{
	CFTypeRef value;
	bool found;

	value = IORegistryEntrySearchCFProperty(service, kIOServicePlane,
	    CFSTR("IOCalloutDevice"), kCFAllocatorDefault,
	    kIORegistryIterateRecursively);
	if (value == NULL)
		return (false);
	found = CFGetTypeID(value) == CFStringGetTypeID() &&
	    CFStringGetCString((CFStringRef)value, path, USB_CONSOLE_PATH,
	    kCFStringEncodingASCII);
	CFRelease(value);
	return (found);
}

bool
usb_devices_console(const usb_device_t *device,
    char path[static USB_CONSOLE_PATH])
{
	uint64_t vendor, location;
	io_iterator_t iterator;
	io_service_t service;
	usb_device_t found;
	bool has = false;

	if (!all_devices(&iterator))
		return (false);
	while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
		if (!has && describe(service, &vendor, &location, &found) &&
		    vendor == USB_VENDOR &&
		    found.attachment == device->attachment)
			has = console_below(service, path);
		(void)IOObjectRelease(service);
	}
	(void)IOObjectRelease(iterator);
	return (has);
}

/*
 * The serial ports below the device in the registry, each with the number of the
 * interface that it hangs below.
 */
static void
ports_below(io_service_t service, serial_device_t *out)
{
	char path[SERIAL_PORT_PATH];
	io_registry_entry_t entry;
	io_iterator_t iterator;
	CFTypeRef value;
	int64_t interface;

	if (IORegistryEntryCreateIterator(service, kIOServicePlane,
	    kIORegistryIterateRecursively, &iterator) != KERN_SUCCESS)
		return;
	while ((entry = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
		value = NULL;
		if (IOObjectConformsTo(entry, "IOSerialBSDClient") &&
		    console_below(entry, path))
			value = IORegistryEntrySearchCFProperty(entry,
			    kIOServicePlane, CFSTR("bInterfaceNumber"),
			    kCFAllocatorDefault, kIORegistryIterateRecursively |
			    kIORegistryIterateParents);
		if (value != NULL) {
			if (CFGetTypeID(value) == CFNumberGetTypeID() &&
			    CFNumberGetValue((CFNumberRef)value,
			    kCFNumberSInt64Type, &interface))
				serial_device_add(out, (unsigned)interface, path);
			CFRelease(value);
		}
		(void)IOObjectRelease(entry);
	}
	(void)IOObjectRelease(iterator);
}

/* A bridge that goes or comes while the list is read is read again. */
bool
serial_ports_list(serial_ports_t *out)
{
	const serial_bridge_t *bridge;
	uint64_t vendor, product, session;
	io_iterator_t iterator;
	io_service_t service;
	bool settled = true;

	*out = (serial_ports_t){ .count = 0 };
	if (!all_devices(&iterator))
		return (false);
	while ((service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
		serial_device_t device = { .count = 0 };

		if (number(service, CFSTR("idVendor"), &vendor) &&
		    number(service, CFSTR("idProduct"), &product) &&
		    (bridge = serial_bridge_of(vendor, product)) != NULL) {
			ports_below(service, &device);
			if (number(service, CFSTR("sessionID"), &session))
				serial_ports_add(out, session, bridge, &device);
			else
				settled = false;
		}
		(void)IOObjectRelease(service);
	}
	settled = settled && IOIteratorIsValid(iterator);
	(void)IOObjectRelease(iterator);
	return (settled);
}
