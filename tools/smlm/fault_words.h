/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What smlm says of a process that a fault stopped, on this computer or on a
 * board: the line of the source, what the process did, and for a size that ran
 * out what to write in the project file.  It is worded from the image that the
 * process ran, whose debug section is untrusted, and from the project that the
 * image was built from, if it is at hand.
 */

#ifndef SMLM_FAULT_WORDS_H
#define SMLM_FAULT_WORDS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

#include "project.h"
#include "source_map.h"

/*
 * What an image that was judged says of its faults, in the image's own bytes:
 * its lines, none where it was built without them or where what it holds of them
 * is not whole, and the table of its process classes.
 */
typedef struct fault_image {
	source_map_t	lines;
	bool		has_debug;
	const uint8_t	*classes;
	uint32_t	class_count;
} fault_image_t;

/*
 * A fault: its name, the process and its class, and the places in the code.
 * image_untrusted is the image's file, to be named where no line of the source
 * is, or NULL.
 */
typedef struct fault_told {
	const char	*image_untrusted;
	const char	*name_untrusted;
	uint32_t	process;
	uint32_t	class_number;
	uint32_t	offset;
	const uint32_t	*callers;
	uint32_t	caller_count;
} fault_told_t;

/* Reads the size bytes at image, which no refusal is expected of. */
void	fault_image_read(fault_image_t *out, const uint8_t *image, size_t size);

/*
 * Says of the fault, in one line without its newline, where it was, whose and
 * what: "blink.sml:6: the process main stopped: it divided by zero
 * (DivideByZero)."  Of an image without lines it gives the code offset.
 * project may be NULL.
 */
void	fault_say(FILE *to, const fault_image_t *image,
    const project_t *project, const fault_told_t *fault);

/*
 * The lines after it: why the image has no line for the fault, and for a size
 * that ran out what it is and what to write to try more.  None for the others.
 */
void	fault_say_more(FILE *to, const fault_image_t *image,
    const project_t *project, const fault_told_t *fault);

#endif /* !SMLM_FAULT_WORDS_H */
