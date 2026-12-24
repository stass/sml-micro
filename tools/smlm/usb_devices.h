/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The USB devices of this computer that could be a board, as the operating
 * system lists them: reading the list opens and touches no device.  Each
 * system has a source of its own, usb_devices_SYSTEM.c.
 */

#ifndef SMLM_USB_DEVICES_H
#define SMLM_USB_DEVICES_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* Raspberry Pi's, of the RP2040's loader and of pico-sdk's console. */
#define	USB_VENDOR		0x2E8A
/* The RP2040 in its loader. */
#define	USB_PRODUCT_LOADER	0x0003
/* An RP2040 whose firmware has pico-sdk's console, as SMLMicro's has. */
#define	USB_PRODUCT_RUNNING	0x000A

/*
 * One attachment of a device of USB_VENDOR.  bus and address are the numbers
 * that picotool knows it by.  attachment is another number once the device
 * has left the bus and come back, where the system gives such a number, and
 * may be the same where it does not (FreeBSD).
 */
typedef struct usb_device usb_device_t;

struct usb_device {
	uint64_t	attachment;
	uint16_t	product;
	uint8_t		bus;
	uint8_t		address;
};

/* Every device of USB_VENDOR: count of them, of which items holds the first. */
#define	USB_DEVICES_KEPT	4

typedef struct usb_devices usb_devices_t;

struct usb_devices {
	size_t		count;
	usb_device_t	items[USB_DEVICES_KEPT];
};

/*
 * Fills *out.  False when the list cannot be read or is not settled, as while
 * a device in it is being attached: it is to be read again.
 */
bool	usb_devices_list(usb_devices_t *out);

/* The path of a serial console, ended by a zero byte. */
#define	USB_CONSOLE_PATH	128

/*
 * The path of the console that the attached device gives.  False when it has
 * none, or none yet.
 */
bool	usb_devices_console(const usb_device_t *device,
    char path[static USB_CONSOLE_PATH]);

/* Adds a device to *devices, for the sources of this interface. */
static inline void
usb_devices_add(usb_devices_t *devices, usb_device_t device)
{
	if (devices->count < USB_DEVICES_KEPT)
		devices->items[devices->count] = device;
	devices->count++;
}

#endif /* !SMLM_USB_DEVICES_H */
