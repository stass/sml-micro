/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The commands of picotool and the readers of its answers (picotool.h). */

#include <stdckdint.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "picotool.h"
#include "smlm_slot.h"

/* The end of the slot, past the last byte of the longest image. */
#define	SLOT_END	(SMLM_SLOT_RP2040_IMAGE_ADDRESS + \
			    SMLM_SLOT_RP2040_CAPACITY)

/* A range of the board's flash, from its first byte to past its last. */
typedef struct range {
	uint32_t	from;
	uint32_t	to;
} range_t;

static bool
add(picotool_command_t *c, const char *word)
{
	const size_t bytes = strlen(word) + 1;

	if (c->count == PICOTOOL_ARGUMENTS || bytes > PICOTOOL_TEXT - c->used)
		return (false);
	c->argv[c->count] = c->text + c->used;
	memcpy(c->argv[c->count], word, bytes);
	c->argv[++c->count] = NULL;
	c->used += bytes;
	return (true);
}

static bool
add_address(picotool_command_t *c, uint32_t address)
{
	char text[16];

	(void)snprintf(text, sizeof(text), "0x%08lx", (unsigned long)address);
	return (add(c, text));
}

/* picotool and the command's name. */
static bool
begin(picotool_command_t *c, const char *name, unsigned seconds)
{
	c->seconds = seconds;
	return (add(c, "picotool") && add(c, name));
}

/* The one device that the command is for, which picotool takes last. */
static bool
add_device(picotool_command_t *c, const usb_device_t *device)
{
	char bus[8], address[8];

	(void)snprintf(bus, sizeof(bus), "%u", (unsigned)device->bus);
	(void)snprintf(address, sizeof(address), "%u",
	    (unsigned)device->address);
	return (add(c, "--bus") && add(c, bus) && add(c, "--address") &&
	    add(c, address));
}

/*
 * The range that a write of size bytes at from changes, which is of whole
 * erase units; false when it does not lie in the slot.
 */
static bool
slot_range(uint32_t from, size_t size, range_t *out)
{
	size_t end;

	if (size == 0 || ckd_add(&end, (size_t)from, size) ||
	    ckd_add(&end, end, (size_t)SMLM_SLOT_RP2040_ERASE_BYTES - 1))
		return (false);
	end -= end % SMLM_SLOT_RP2040_ERASE_BYTES;
#ifndef SMLM_BOARD_SEED_ANY_RANGE
	if (from < SMLM_SLOT_RP2040_HEADER_ADDRESS || end > SLOT_END)
		return (false);
#endif
	*out = (range_t){ .from = from, .to = (uint32_t)end };
	return (true);
}

/* The write of the size bytes of the file at path to from, read back. */
static bool
add_write(picotool_command_t *c, const usb_device_t *device, uint32_t from,
    const char *path, size_t size, unsigned seconds)
{
	range_t range;

	return (slot_range(from, size, &range) &&
	    begin(c, "load", seconds) && add(c, "-v") && add(c, path) &&
	    add(c, "-t") && add(c, "bin") && add(c, "-o") &&
	    add_address(c, range.from) && add_device(c, device));
}

static bool
add_erase(picotool_command_t *c, const usb_device_t *device, uint32_t from,
    size_t size, unsigned seconds)
{
	range_t range;

	return (slot_range(from, size, &range) &&
	    begin(c, "erase", seconds) && add(c, "-r") &&
	    add_address(c, range.from) && add_address(c, range.to) &&
	    add_device(c, device));
}

bool
picotool_command(picotool_command_t *out, picotool_act_t act,
    const usb_device_t *device, const char *path, size_t size)
{
	picotool_command_t *const c = out;

	c->count = c->used = 0;
	switch (act) {
	case PICOTOOL_VERSION:
		return (begin(c, "version", 20));
	case PICOTOOL_ENTER_LOADER:
		/* A request that was obeyed can hang as picotool leaves. */
		return (begin(c, "reboot", 3) && add(c, "-u") &&
		    add_device(c, device) && add(c, "-f"));
	case PICOTOOL_READ_IDENTITY:
		return (begin(c, "save", 15) && add(c, "-r") &&
		    add_address(c, SMLM_SLOT_RP2040_IDENTITY_ADDRESS) &&
		    add_address(c, SMLM_SLOT_RP2040_IDENTITY_ADDRESS +
		    SMLM_SLOT_LINE_BYTES) && add(c, path) &&
		    add_device(c, device));
	case PICOTOOL_ERASE_HEADER:
		return (add_erase(c, device, SMLM_SLOT_RP2040_HEADER_ADDRESS,
		    SMLM_SLOT_RP2040_ERASE_BYTES, 15));
	case PICOTOOL_WRITE_IMAGE:
		return (add_write(c, device, SMLM_SLOT_RP2040_IMAGE_ADDRESS,
		    path, size, 60));
	case PICOTOOL_WRITE_HEADER:
		return (size <= SMLM_SLOT_RP2040_ERASE_BYTES &&
		    add_write(c, device, SMLM_SLOT_RP2040_HEADER_ADDRESS,
		    path, size, 15));
	case PICOTOOL_RESTART:
		return (begin(c, "reboot", 10) && add_device(c, device));
	}
	return (false);
}

/* A number of at most four digits at *at, which it passes over. */
static bool
take_number(const char **at, const char *end, unsigned *out)
{
	const char *const start = *at;

	*out = 0;
	while (*at < end && **at >= '0' && **at <= '9') {
		if (*at - start == 4)
			return (false);
		*out = *out * 10 + (unsigned)(*(*at)++ - '0');
	}
	return (*at != start);
}

static bool
take_word(const char **at, const char *end, const char *word)
{
	const size_t length = strlen(word);

	if ((size_t)(end - *at) < length || memcmp(*at, word, length) != 0)
		return (false);
	*at += length;
	return (true);
}

/* Three numbers with points between them. */
static bool
take_version(const char **at, const char *end, unsigned out[static 3])
{
	return (take_number(at, end, &out[0]) && take_word(at, end, ".") &&
	    take_number(at, end, &out[1]) && take_word(at, end, ".") &&
	    take_number(at, end, &out[2]));
}

bool
picotool_version_fits(const tool_output_t *answer)
{
	static const char floor_text[] = PICOTOOL_FLOOR;
	const char *at = answer->untrusted;
	const char *const end = at + answer->length;
	const char *floor_at = floor_text;
	unsigned found[3], floor[3];

	if (!take_version(&floor_at, floor_text + sizeof(floor_text) - 1,
	    floor) || !take_word(&at, end, "picotool v") ||
	    !take_version(&at, end, found) || at == end ||
	    (*at != ' ' && *at != '\r' && *at != '\n'))
		return (false);
	for (int i = 0; i < 3; i++)
		if (found[i] != floor[i])
			return (found[i] > floor[i]);
	return (true);
}

static bool
ends_line(char c)
{
	return (c == '\n' || c == '\r');
}

static bool
blank(char c)
{
	return (c == ' ' || c == '\t' || c == '\0' || ends_line(c));
}

void
picotool_last_line(const tool_output_t *answer, char *out, size_t room)
{
	const char *const text = answer->untrusted;
	size_t end = answer->length, start, length;

	while (end > 0 && blank(text[end - 1]))
		end--;
	start = end;
	while (start > 0 && !ends_line(text[start - 1]))
		start--;
	length = end - start < room - 1 ? end - start : room - 1;
	memcpy(out, text + start, length);
	out[length] = '\0';
}
