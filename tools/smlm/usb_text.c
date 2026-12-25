/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The readers of FreeBSD's text on a USB device (usb_text.h). */

#include <string.h>

#include "usb_text.h"

/* Takes word at the cursor. */
static bool
take_word(const char **at, const char *word)
{
	const size_t length = strlen(word);

	if (strncmp(*at, word, length) != 0)
		return (false);
	*at += length;
	return (true);
}

/* Takes four digits of base 16, in lower case. */
static bool
take_hex16(const char **at, uint16_t *out)
{
	static const char digits[] = "0123456789abcdef";
	unsigned value = 0;
	const char *digit;

	for (int i = 0; i < 4; i++, (*at)++) {
		if (**at == '\0' || (digit = strchr(digits, **at)) == NULL)
			return (false);
		value = value << 4 | (unsigned)(digit - digits);
	}
	*out = (uint16_t)value;
	return (true);
}

/* Takes a decimal number of at most 255. */
static bool
take_byte(const char **at, uint8_t *out)
{
	const char *const start = *at;
	unsigned value = 0;

	while (**at >= '0' && **at <= '9') {
		value = value * 10 + (unsigned)(**at - '0');
		if (value > UINT8_MAX)
			return (false);
		(*at)++;
	}
	*out = (uint8_t)value;
	return (*at != start);
}

bool
usb_text_identity(const char *text, uint16_t *vendor, uint16_t *product)
{
	return (take_word(&text, "vendor=0x") && take_hex16(&text, vendor) &&
	    take_word(&text, " product=0x") && take_hex16(&text, product) &&
	    *text == ' ');
}

bool
usb_text_interface(const char *text, uint8_t *interface)
{
	const char *at = strstr(text, " interface=");

	return (at != NULL && take_word(&at, " interface=") &&
	    take_byte(&at, interface) && *at == ' ');
}

bool
usb_text_location(const char *text, uint8_t *bus, uint8_t *address)
{
	const char *at = strstr(text, " ugen=ugen");

	return (at != NULL && take_word(&at, " ugen=ugen") &&
	    take_byte(&at, bus) && take_word(&at, ".") &&
	    take_byte(&at, address) && *at == '\0');
}
