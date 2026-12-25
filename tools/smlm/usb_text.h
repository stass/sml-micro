/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The readers of what FreeBSD's kernel says of the USB device a driver is
 * attached to.  The text holds the device's own serial number, so it is
 * untrusted; the fields read here stand before it or in another text.
 */

#ifndef SMLM_USB_TEXT_H
#define SMLM_USB_TEXT_H

#include <stdbool.h>
#include <stdint.h>

/* The start of a %pnpinfo node: "vendor=0x2e8a product=0x0003 ". */
bool	usb_text_identity(const char *text, uint16_t *vendor,
    uint16_t *product);

/* The interface's number in a %location node: " interface=2 ". */
bool	usb_text_interface(const char *text, uint8_t *interface);

/* The bus and the address in a %location node, which ends "ugen=ugen0.4". */
bool	usb_text_location(const char *text, uint8_t *bus, uint8_t *address);

#endif /* !SMLM_USB_TEXT_H */
