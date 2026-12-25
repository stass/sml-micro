/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The serial ports of this computer behind which a board could be that is
 * loaded over its console: those of the USB bridges of one table, as the
 * operating system lists them.  Reading the list opens and touches no device.
 * Which board is behind a port, if any, only the port itself says.
 */

#ifndef SMLM_SERIAL_PORTS_H
#define SMLM_SERIAL_PORTS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/* The path of a serial port, ended by a zero byte. */
#define	SERIAL_PORT_PATH	128

/*
 * A bridge that carries a board's console.  port says which of its serial ports
 * does, from 0 in the order of their interfaces' numbers; baud is the console's
 * rate, and capacity the longest image that the slot of the board's chip holds.
 */
typedef struct serial_bridge serial_bridge_t;

struct serial_bridge {
	uint16_t	vendor;
	uint16_t	product;
	uint8_t		port;
	uint32_t	baud;
	uint32_t	capacity;
};

/* The table's row of this USB device, or NULL for a device that is none. */
const serial_bridge_t	*serial_bridge_of(uint64_t vendor, uint64_t product);

/*
 * The port of one attachment of a bridge.  attachment is as in usb_devices.h.
 * The system makes the path of what the device says of itself, so it is
 * untrusted.
 */
typedef struct serial_port serial_port_t;

struct serial_port {
	uint64_t		 attachment;
	const serial_bridge_t	*bridge;
	char			 path_untrusted[SERIAL_PORT_PATH];
};

/* Every such port: count of them, of which items holds the first. */
#define	SERIAL_PORTS_KEPT	8

typedef struct serial_ports serial_ports_t;

struct serial_ports {
	size_t		count;
	serial_port_t	items[SERIAL_PORTS_KEPT];
};

/*
 * Fills *out.  False when the list cannot be read or is not settled, as for
 * usb_devices_list().  Each system's usb_devices_SYSTEM.c has it.
 */
bool	serial_ports_list(serial_ports_t *out);

/*
 * The serial ports of one device as a system finds them, in any order, for the
 * sources of this interface: the interface's number and the path of each.
 */
#define	SERIAL_DEVICE_PORTS	4

typedef struct serial_device serial_device_t;

struct serial_device {
	size_t		count;
	struct {
		unsigned	interface;
		char		path_untrusted[SERIAL_PORT_PATH];
	}		items[SERIAL_DEVICE_PORTS];
};

/* Adds a port to those of the device; one past the room is left out. */
void	serial_device_add(serial_device_t *device, unsigned interface,
    const char *path);

/* Adds the device's port that the bridge names to *out, if the device has it. */
void	serial_ports_add(serial_ports_t *out, uint64_t attachment,
    const serial_bridge_t *bridge, const serial_device_t *device);

#endif /* !SMLM_SERIAL_PORTS_H */
