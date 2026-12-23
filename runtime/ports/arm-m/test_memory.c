/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The memory functions by words against copies a byte at a time: each length
 * from 0 to LONGEST from and to each alignment, every distance of two ranges
 * that overlap, and nothing written beside a range.
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

/* The functions of the file under names of their own. */
#define	memcpy	words_memcpy
#define	memmove	words_memmove
#define	memset	words_memset
#include "memory.c"
#undef memcpy
#undef memmove
#undef memset

enum { LONGEST = 70, ROOM = 4 * LONGEST };

typedef struct bytes bytes_t;

struct bytes {
	uint8_t	at[ROOM];
};

static bytes_t
counted(void)
{
	bytes_t b;

	for (size_t i = 0; i < ROOM; i++)
		b.at[i] = (uint8_t)(i * 7 + 1);
	return (b);
}

static void
check(const char *what, const bytes_t *got, const bytes_t *want, size_t to,
    size_t from, size_t bytes)
{
	for (size_t i = 0; i < ROOM; i++)
		if (got->at[i] != want->at[i]) {
			(void)fprintf(stderr, "%s: %zu bytes from %zu to %zu: "
			    "byte %zu is %u, not %u\n", what, bytes, from, to, i,
			    (unsigned)got->at[i], (unsigned)want->at[i]);
			exit(EXIT_FAILURE);
		}
}

/* Moves bytes from from to to in one buffer, by function and by byte. */
static void
move(size_t to, size_t from, size_t bytes)
{
	const bytes_t before = counted();
	bytes_t want = before, got = before;

	for (size_t i = 0; i < bytes; i++)
		want.at[to + i] = before.at[from + i];
	if (words_memmove(&got.at[to], &got.at[from], bytes) != &got.at[to])
		exit(EXIT_FAILURE);
	check("memmove", &got, &want, to, from, bytes);
	if (to + bytes > from && from + bytes > to)
		return;
	got = before;
	if (words_memcpy(&got.at[to], &got.at[from], bytes) != &got.at[to])
		exit(EXIT_FAILURE);
	check("memcpy", &got, &want, to, from, bytes);
}

static void
set(size_t to, int value, size_t bytes)
{
	bytes_t want = counted(), got = want;

	for (size_t i = 0; i < bytes; i++)
		want.at[to + i] = (uint8_t)value;
	if (words_memset(&got.at[to], value, bytes) != &got.at[to])
		exit(EXIT_FAILURE);
	check("memset", &got, &want, to, to, bytes);
}

int
main(void)
{
	for (size_t bytes = 0; bytes <= LONGEST; bytes++) {
		for (size_t to = 4; to < 8; to++) {
			for (size_t from = 0; from < 4; from++)
				move(to + 2 * LONGEST, from + 4, bytes);
			for (size_t from = 0; from <= to + LONGEST; from++) {
				move(to, from, bytes);
				move(from, to, bytes);
			}
			set(to, 0, bytes);
			set(to, 0x1a5, bytes);
		}
	}
	return (EXIT_SUCCESS);
}
