/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* What the ports' shared tests report with (port_test.h). */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "port_test.h"

enum {
	LINE_CHARS = 96,
	VALUE_CHARS = 10,	/* a space, eight digits and the end */
};

/* Adds text to the line of length at, cut to leave room for a value. */
static size_t
add(char line[], size_t at, const char *text)
{
	while (*text != '\0' && at < LINE_CHARS - VALUE_CHARS)
		line[at++] = *text++;
	return (at);
}

void
smlm_port_test_value(const char *name, const char *what, uint32_t value)
{
	static const char digit[] = "0123456789abcdef";
	char line[LINE_CHARS];
	size_t at = add(line, add(line, add(line, 0, name), ": "), what);

	line[at++] = ' ';
	for (int shift = 28; shift >= 0; shift -= 4)
		line[at++] = digit[(value >> shift) & 0xfu];
	line[at] = '\0';
	smlm_port_test_say(line);
}

bool
smlm_port_test_fail(const char *name, const char *what, uint32_t value)
{
	smlm_port_test_value(name, what, value);
	return (false);
}

bool
smlm_port_test_report(const char *name, bool ok)
{
	char line[LINE_CHARS];

	if (ok) {
		line[add(line, add(line, 0, name), " ok")] = '\0';
		smlm_port_test_say(line);
	}
	return (ok);
}

smlm_engine_t *
smlm_port_test_engine(const smlm_config_t *config)
{
	smlm_engine_t *engine = NULL;
	smlm_err err = smlm_port_test_init(&engine, config);

	if (err != SMLM_OK) {
		(void)smlm_port_test_fail("engine", "init", (uint32_t)err);
		return (NULL);
	}
	return (engine);
}
