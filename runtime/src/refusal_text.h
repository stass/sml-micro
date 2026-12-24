/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The line that says why a load refused an app over a device, for a person: what
 * was asked, and what the board has or who holds it.  Freestanding, so that a
 * firmware's console and a host's tool say the same.
 */

#ifndef SMLM_REFUSAL_TEXT_H
#define SMLM_REFUSAL_TEXT_H

#include <stddef.h>

#include "smlmicro.h"

/*
 * What the line is made with beside the refusal: the tables of the engine that
 * gave it; for each kind, what a person calls a device of it, "output pin", or
 * null for no such words; and the names of the refused app and of the holder,
 * where the refusal names one, or null.  All of it is the host's own text.
 */
typedef struct smlm_refusal_words {
	const smlm_kind_t	*kinds;
	const smlm_board_t	*board;
	const char *const	*nouns;
	const char		*app;
	const char		*holder;
} smlm_refusal_words_t;

/*
 * Writes the line to the room bytes at out, at least one, as a string without a
 * newline: empty for a refusal whose rule is SMLM_RULE_NONE, and cut, with three
 * dots at its end, where it needs more than the room.  Every byte of it is
 * printable: a byte of an image's name that is not, a space and a backslash are
 * written \xNN.  A name that the refusal has cut ends in three dots.
 */
void	smlm_refusal_put(const smlm_device_refusal_t *refusal,
	    const smlm_refusal_words_t *words, char *out, size_t room);

#endif /* !SMLM_REFUSAL_TEXT_H */
