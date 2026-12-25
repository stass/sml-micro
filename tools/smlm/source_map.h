/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The one reader of an image's debug section: the places in the source of the
 * instructions where a program stopped.
 *
 * The section is untrusted bytes.  source_map_read() checks all of it once, so
 * that no question asked of a map that it accepted can fail or run on.  The
 * names are printable ASCII and are otherwise as untrusted as the rest: they
 * reach a terminal only escaped.
 */

#ifndef SMLM_SOURCE_MAP_H
#define SMLM_SOURCE_MAP_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/*
 * A section accepted, whose bytes stay the caller's and unchanged for as long as
 * the map is used.  One of all zero knows no place.
 */
typedef struct source_map {
	const uint8_t	*runs;
	const uint8_t	*places;
	const uint8_t	*name_ends;
	const char	*names_untrusted;
	uint32_t	run_count;
	uint32_t	place_count;
	uint32_t	name_count;
} source_map_t;

/* A name in the section, which no zero byte ends. */
typedef struct source_name {
	const char	*untrusted;
	size_t		length;
} source_name_t;

/* A construct of the source, in a file of the library or of the program. */
typedef struct source_place {
	source_name_t	file;
	source_name_t	function;
	uint32_t	line;
	uint32_t	column;
	bool		in_library;
	uint32_t	entered_at;	/* source_map_entered_at()'s */
} source_place_t;

/*
 * Where a process stopped: the place of the instruction that faulted, and own,
 * the innermost place in the program's own file, the same one unless the fault
 * lies in the library.  has_own is false when no place given is the program's.
 */
typedef struct source_stop {
	source_place_t	at;
	source_place_t	own;
	bool		has_own;
} source_stop_t;

/* False, with *out all zero, when the size bytes are not a debug section. */
bool	source_map_read(source_map_t *out, const uint8_t *bytes, size_t size);

/* The place of the instruction that has the byte of code at pc. */
bool	source_map_at(const source_map_t *map, uint32_t pc, source_place_t *out);

/*
 * The place of the call that place's copy was entered by, or false for a place
 * of no copy.
 */
bool	source_map_entered_at(const source_map_t *map,
    const source_place_t *place, source_place_t *out);

/*
 * Where a process stopped whose fault was by the instruction at pc, and whose
 * callers go on, the innermost first, at the count PCs of callers.  False when
 * the map has no place for pc, as one of all zero.
 */
bool	source_map_stop(const source_map_t *map, uint32_t pc,
    const uint32_t *callers, uint32_t count, source_stop_t *out);

#endif /* !SMLM_SOURCE_MAP_H */
