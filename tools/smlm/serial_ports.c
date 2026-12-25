/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The table of bridges, and what the systems' lists share (serial_ports.h). */

#include <stdio.h>
#include <string.h>

#include "serial_ports.h"
#include "smlm_slot.h"

static const serial_bridge_t	bridges[] = {
	/*
	 * The J-Link OB of Nordic's nRF54L15-PDK, under SEGGER's vendor
	 * number.  Its product number, and that the second of its two serial
	 * ports carries the chip's console and the first is silent, were read
	 * on the board; the rate is the one its firmware's console has.
	 */
	{ .vendor = 0x1366, .product = 0x1069, .port = 1, .baud = 115200,
	    .capacity = SMLM_SLOT_NRF54L15_CAPACITY },
};

const serial_bridge_t *
serial_bridge_of(uint64_t vendor, uint64_t product)
{
	for (size_t i = 0; i < sizeof(bridges) / sizeof(bridges[0]); i++)
		if (bridges[i].vendor == vendor && bridges[i].product == product)
			return (&bridges[i]);
	return (NULL);
}

void
serial_device_add(serial_device_t *device, unsigned interface,
    const char *path)
{
	const size_t length = strlen(path);

	if (device->count == SERIAL_DEVICE_PORTS || length >= SERIAL_PORT_PATH)
		return;
	device->items[device->count].interface = interface;
	memcpy(device->items[device->count].path_untrusted, path, length + 1);
	device->count++;
}

void
serial_ports_add(serial_ports_t *out, uint64_t attachment,
    const serial_bridge_t *bridge, const serial_device_t *device)
{
	for (size_t i = 0; i < device->count; i++) {
		size_t before = 0;

		for (size_t j = 0; j < device->count; j++)
			if (device->items[j].interface <
			    device->items[i].interface)
				before++;
		if (before != bridge->port)
			continue;
		if (out->count < SERIAL_PORTS_KEPT) {
			serial_port_t *const port = &out->items[out->count];

			port->attachment = attachment;
			port->bridge = bridge;
			memcpy(port->path_untrusted,
			    device->items[i].path_untrusted, SERIAL_PORT_PATH);
		}
		out->count++;
		return;
	}
}
