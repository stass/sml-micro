/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A new project (new_project.h). */

#define	_XOPEN_SOURCE	700
#ifdef __APPLE__
#define	_DARWIN_C_SOURCE	/* O_NOFOLLOW */
#endif

#include <sys/types.h>
#include <sys/stat.h>

#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#include "new_project.h"
#include "section_file.h"

/* The longest name, which every file system takes with an ending. */
#define	NAME_BYTES	64

#define	LETTERS	"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

typedef struct content {
	const char		*ending;
	const unsigned char	*bytes;
	size_t			size;
} content_t;

static const unsigned char	program[] = {
#embed "../../examples/blink/blink.sml"
};

static const unsigned char	project_file[] = {
#embed "../../examples/blink/blink.toml"
};

static const content_t	contents[] = {
	{ ".sml", program, sizeof(program) },
	{ ".toml", project_file, sizeof(project_file) },
};

#define	CONTENTS	(sizeof(contents) / sizeof(contents[0]))

/* Letters, digits, hyphens and underscores, a letter first. */
static bool
is_name(const char *name)
{
	const size_t length = strlen(name);

	return (length > 0 && length <= NAME_BYTES &&
	    strchr(LETTERS, name[0]) != NULL &&
	    strspn(name, LETTERS "0123456789-_") == length);
}

/* The name of a content's file. */
static void
file_name(char path[NAME_BYTES + 8], const char *name, const content_t *content)
{
	(void)snprintf(path, NAME_BYTES + 8, "%s%s", name, content->ending);
}

/*
 * Makes a file that is not there yet and writes it; false, with errno and the
 * file gone again, when it fails.
 */
static bool
write_file(int directory, const char *path, const content_t *content)
{
	const int fd = openat(directory, path,
	    O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
	size_t written = 0;
	int error = 0;

	if (fd < 0)
		return (false);
	while (error == 0 && written < content->size) {
		const ssize_t n = write(fd, content->bytes + written,
		    content->size - written);

		if (n > 0)
			written += (size_t)n;
		else if (n == 0 || errno != EINTR)
			error = n == 0 ? EIO : errno;
	}
	if (close(fd) != 0 && error == 0)
		error = errno;
	if (error != 0)
		(void)unlinkat(directory, path, 0);
	errno = error;
	return (error == 0);
}

/* Fills the new directory; false, with errno, and empty again when it fails. */
static bool
fill(const char *name)
{
	const int directory = open(name,
	    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	char path[NAME_BYTES + 8];
	size_t made = 0;
	int error = 0;

	if (directory < 0)
		return (false);
	while (made < CONTENTS && error == 0) {
		file_name(path, name, &contents[made]);
		if (write_file(directory, path, &contents[made]))
			made++;
		else
			error = errno;
	}
	while (error != 0 && made > 0) {
		file_name(path, name, &contents[--made]);
		(void)unlinkat(directory, path, 0);
	}
	(void)close(directory);
	errno = error;
	return (error == 0);
}

static void
say_not_made(const char *name, int error)
{
	fprintf(stderr, "%s could not be made: %s.\n", name, strerror(error));
}

bool
new_project(const char *name_untrusted)
{
	int error;

	if (!is_name(name_untrusted)) {
		put_untrusted(stderr, (untrusted_text_t){ name_untrusted });
		fprintf(stderr, " cannot be a project's name. Use letters, "
		    "digits, - and _, a letter first, and at most %d of "
		    "them: smlm new blink\n", NAME_BYTES);
		return (false);
	}
	if (mkdir(name_untrusted, 0777) != 0) {
		error = errno;
		if (error == EEXIST)
			fprintf(stderr, "There is already something named %s "
			    "here, and it was left as it is. Take another "
			    "name.\n", name_untrusted);
		else
			say_not_made(name_untrusted, error);
		return (false);
	}
	if (!fill(name_untrusted)) {
		error = errno;
		(void)rmdir(name_untrusted);
		say_not_made(name_untrusted, error);
		return (false);
	}
	printf("Made %s/%s.sml, the program, and %s/%s.toml, which names the "
	    "LED's pin.\nTo put it on your board: cd %s && smlm run\n",
	    name_untrusted, name_untrusted, name_untrusted, name_untrusted,
	    name_untrusted);
	return (true);
}
