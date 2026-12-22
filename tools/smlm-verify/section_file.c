/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The reader of section files (section_file.h).
 */

#define	_XOPEN_SOURCE	700

#include <sys/stat.h>

#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdckdint.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "section_file.h"
#include "smlm_image.h"
#include "smlm_isa.h"

static void	complain_about(const char *tool, untrusted_text_t path);

/*
 * Controls (C0, C1), bidirectional overrides, invisible format characters
 * and invalid UTF-8 all lie outside printable ASCII, so none of them
 * reaches the stream as itself; a name outside ASCII is shown escaped too,
 * which a diagnostic can afford.
 */
void
put_untrusted(FILE *stream, untrusted_text_t text)
{
	const unsigned char *p;

	for (p = (const unsigned char *)text.bytes; *p != '\0'; p++) {
		if (*p == '\\')
			fputs("\\\\", stream);
		else if (*p >= 0x20 && *p <= 0x7e)
			fputc(*p, stream);
		else
			fprintf(stream, "\\x%02x", *p);
	}
}

/* Prints "TOOL: PATH: " to standard error, the path escaped. */
static void
complain_about(const char *tool, untrusted_text_t path)
{
	fprintf(stderr, "%s: ", tool);
	put_untrusted(stderr, path);
	fputs(": ", stderr);
}

/*
 * A table without the function word's row would make a cap of no bytes,
 * which would hide a table from admission, so it is no bound.
 */
bool
section_caps(const char *tool, size_t *table_cap, size_t *code_cap)
{
	smlm_image_word_info_t word = { .bytes = 0 };

	if (!smlm_image_word_lookup(SMLM_IMAGE_WORD_FUNCTION, &word) ||
	    word.bytes == 0 ||
	    ckd_mul(table_cap, (size_t)SMLM_IMAGE_MAX_FUNCTIONS + 1,
	    (size_t)word.bytes) ||
	    ckd_mul(code_cap, (size_t)SMLM_IMAGE_MAX_CODE_UNITS + 1,
	    (size_t)SMLM_ISA_CODE_UNIT_BYTES)) {
		fprintf(stderr, "%s: the generated tables give no bound on a "
		    "section\n", tool);
		return (false);
	}
	return (true);
}

/*
 * The room in an image's cap for all but its function table and code
 * section: the header, the directory, the padding between sections and the
 * sections no reader takes yet.  The header and directory layouts are the
 * container reader's alone (runtime/src/container.h; a build check refuses
 * their names elsewhere), so their sizes are not summed here; 64 KiB holds a
 * header, a full directory and its padding many times over.  A section
 * without a reader has no bound in the generated tables: its bound joins the
 * cap when it gets one.
 */
#define	IMAGE_OTHER_BYTES	((size_t)64 * 1024)

/*
 * Rounded up to the alignment and then one byte on, the cap is no image's
 * total: a longer file read as its first cap bytes has a size no header can
 * claim, and is refused for it.
 */
bool
image_cap(const char *tool, size_t *cap)
{
	size_t table_cap, code_cap, most;

	if (!section_caps(tool, &table_cap, &code_cap))
		return (false);
	if (ckd_add(&most, table_cap, code_cap) ||
	    ckd_add(&most, most, IMAGE_OTHER_BYTES) ||
	    ckd_add(&most, most, (size_t)SMLM_IMAGE_ALIGNMENT - 1) ||
	    ckd_add(cap, most - most % SMLM_IMAGE_ALIGNMENT, (size_t)1)) {
		fprintf(stderr, "%s: the bound on an image overflows\n", tool);
		return (false);
	}
	return (true);
}

bool
section_read(const char *tool, untrusted_text_t path, size_t cap,
    section_file_t *out)
{
	struct stat st;
	uint8_t *bytes;
	size_t capacity, got, want;
	ssize_t n;
	bool longer;
	int fd, error;

	fd = open(path.bytes, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
	if (fd < 0) {
		error = errno;
		complain_about(tool, path);
		fprintf(stderr, "%s\n", strerror(error));
		return (false);
	}
	if (fstat(fd, &st) != 0) {
		error = errno;
		complain_about(tool, path);
		fprintf(stderr, "%s\n", strerror(error));
		(void)close(fd);
		return (false);
	}
	if (!S_ISREG(st.st_mode)) {
		complain_about(tool, path);
		fputs("not a regular file\n", stderr);
		(void)close(fd);
		return (false);
	}
	if (st.st_size < 0) {
		complain_about(tool, path);
		fputs("has a negative size\n", stderr);
		(void)close(fd);
		return (false);
	}
	longer = (uintmax_t)st.st_size > cap;
	want = longer ? cap : (size_t)st.st_size;

	/*
	 * One byte more than wanted: for a file of at most cap bytes, to see
	 * it grow; for a longer one, to see it is still longer than cap.
	 */
	if (want == SIZE_MAX) {
		complain_about(tool, path);
		fputs("the file is larger than the most this host can read\n",
		    stderr);
		(void)close(fd);
		return (false);
	}
	capacity = want + 1;
	bytes = malloc(capacity);
	if (bytes == NULL) {
		complain_about(tool, path);
		fputs("out of memory\n", stderr);
		(void)close(fd);
		return (false);
	}
	got = 0;
	while (got < capacity) {
		n = read(fd, bytes + got, capacity - got);
		if (n == 0)
			break;
		if (n < 0) {
			if (errno == EINTR)
				continue;
			error = errno;
			complain_about(tool, path);
			fprintf(stderr, "%s\n", strerror(error));
			free(bytes);
			(void)close(fd);
			return (false);
		}
		got += (size_t)n;
	}
	(void)close(fd);
	if (got != (longer ? capacity : want)) {
		complain_about(tool, path);
		fputs("changed while being read\n", stderr);
		free(bytes);
		return (false);
	}
	out->bytes = bytes;
	out->size = want;
	return (true);
}
