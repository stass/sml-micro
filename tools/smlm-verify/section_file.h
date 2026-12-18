/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The host tools' one reader of the files they judge or run: the image
 * that smlm-verify judges, and the function table, code section and shape
 * section that the differential test runner
 * (runtime/test/differential_runner.c) runs.
 * A file is untrusted input: it is read once, under a cap, into memory the
 * caller then owns, and nothing of its bytes is ever printed.  A path is the
 * user's text and reaches a stream only through put_untrusted(), the tools'
 * one escaping funnel.  Hosted C; nothing here is part of the runtime.
 */

#ifndef SMLM_SECTION_FILE_H
#define SMLM_SECTION_FILE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

/*
 * Text the user or a file system gave a tool.  Only put_untrusted() reads
 * it, so it reaches a stream escaped or not at all.
 */
typedef struct untrusted_text {
	const char	*bytes;
} untrusted_text_t;

/* A file's bytes, read into memory the caller frees. */
typedef struct section_file {
	uint8_t	*bytes;
	size_t	 size;
} section_file_t;

/*
 * Writes text to stream: every byte of printable ASCII but the backslash
 * as itself, the backslash as "\\" and every other byte as "\xHH".
 */
void	put_untrusted(FILE *stream, untrusted_text_t text);

/*
 * The caps section_read() takes for a function table and a code section:
 * one function word or code unit past the most each may hold (spec/image),
 * so that a longer file still reaches admission, which refuses it by its
 * own rule on the section's size.  Returns false, with a diagnostic naming
 * tool on standard error, when the generated tables give no bound.
 */
bool	section_caps(const char *tool, size_t *table_cap, size_t *code_cap);

/*
 * The cap section_read() takes for an image: one byte past the largest
 * image whose function table and code section fit their caps above, so
 * that a longer file, read as its first cap bytes, still reaches the
 * container reader, which refuses it by its own rule on the total.  Returns
 * false, with a diagnostic naming tool on standard error, when the
 * generated tables give no bound.
 */
bool	image_cap(const char *tool, size_t *cap);

/*
 * Reads the regular file at path into memory it allocates, whole or up to
 * cap bytes, and returns true; or writes "TOOL: PATH: why" to standard
 * error and returns false.  The cap bounds the memory a file can take and
 * judges nothing.  The file is opened without blocking, so a FIFO or a
 * device named in its place does not stop the tool, and is read once:
 * should it grow or shrink while being read, it is refused rather than
 * judged on a part.
 */
bool	section_read(const char *tool, untrusted_text_t path, size_t cap,
    section_file_t *out);

#endif /* !SMLM_SECTION_FILE_H */
