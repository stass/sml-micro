/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A board's serial console (console.h). */

#define	_XOPEN_SOURCE	700

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <termios.h>
#include <unistd.h>

#include "console.h"

/* Bytes as they come: no line editing, echo, signals or changed characters. */
static int
set_raw(int fd)
{
	struct termios t;

	if (tcgetattr(fd, &t) == -1)
		return (-1);
	t.c_iflag = 0;
	t.c_oflag = 0;
	t.c_lflag = 0;
	t.c_cflag = CS8 | CREAD | CLOCAL;
	t.c_cc[VMIN] = 1;
	t.c_cc[VTIME] = 0;
	if (cfsetispeed(&t, B9600) == -1 || cfsetospeed(&t, B9600) == -1)
		return (-1);
	return (tcsetattr(fd, TCSANOW, &t));
}

int
console_open(const char *path)
{
	const int fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK |
	    O_CLOEXEC);

	if (fd != -1 && set_raw(fd) == -1) {
		(void)close(fd);
		return (-1);
	}
	return (fd);
}

int
console_read(int fd, uint8_t *bytes, size_t room, int wait_ms)
{
	struct pollfd p = { .fd = fd, .events = POLLIN };
	const int ready = poll(&p, 1, wait_ms);
	ssize_t count;

	if (ready == 0 || (ready == -1 && errno == EINTR))
		return (0);
	if (ready == -1)
		return (-1);
	count = read(fd, bytes, room < INT_MAX ? room : INT_MAX);
	if (count == -1 && (errno == EAGAIN || errno == EINTR))
		return (0);
	return (count > 0 ? (int)count : -1);
}
