/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* A board's serial console (console.h). */

#define	_XOPEN_SOURCE	700
#if defined(__APPLE__)
#define	_DARWIN_C_SOURCE	/* TIOCEXCL */
#elif defined(__FreeBSD__)
#define	__BSD_VISIBLE	1	/* TIOCEXCL */
#else
#define	_DEFAULT_SOURCE		/* TIOCEXCL */
#endif

#include <sys/ioctl.h>

#ifdef __APPLE__
#include <IOKit/serial/ioss.h>	/* IOSSIOSPEED */
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "console.h"

/* Bytes as they come: no line editing, echo, signals or changed characters. */
static int
set_raw(int fd, speed_t speed)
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
	if (cfsetispeed(&t, speed) == -1 || cfsetospeed(&t, speed) == -1)
		return (-1);
	return (tcsetattr(fd, TCSANOW, &t));
}

int
console_open(const char *path)
{
	const int fd = open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK |
	    O_CLOEXEC);

	if (fd != -1 && set_raw(fd, B9600) == -1) {
		(void)close(fd);
		return (-1);
	}
	return (fd);
}

/* What termios calls the rate, or B0 for one that has no name here. */
static speed_t
speed_of(uint32_t baud)
{
#ifdef __linux__
	switch (baud) {
	case 115200:
		return (B115200);
	case 1000000:
		return (B1000000);
	default:
		return (B0);
	}
#else
	return (baud);
#endif
}

/*
 * As set_raw(), at a rate that termios refused, by a request of the driver's
 * own where the system has one.  That request sets the rate alone, so the rest
 * is set first, at a rate that termios takes.
 */
static int
set_raw_by_driver(int fd, speed_t speed)
{
#ifdef __APPLE__
	if (set_raw(fd, B115200) == -1)
		return (-1);
	if (ioctl(fd, IOSSIOSPEED, &speed) == 0)
		return (0);
	/* The driver's other word for a refusal, and a driver without it. */
	if (errno == EDEVERR || errno == ENOTTY)
		errno = EINVAL;
#else
	(void)fd;
	(void)speed;
	errno = EINVAL;
#endif
	return (-1);
}

/* As set_raw(), at that rate; EINVAL where the port does not take it. */
static int
set_raw_at(int fd, uint32_t baud)
{
	const speed_t speed = speed_of(baud);
	struct termios t;

	if (speed == B0) {
		errno = EINVAL;
		return (-1);
	}
	if (set_raw(fd, speed) == -1)
		return (errno == EINVAL ? set_raw_by_driver(fd, speed) : -1);
	/* A system may answer that all is done and keep another rate. */
	if (tcgetattr(fd, &t) == -1)
		return (-1);
	if (cfgetispeed(&t) != speed || cfgetospeed(&t) != speed) {
		errno = EINVAL;
		return (-1);
	}
	return (0);
}

int
console_open_port(const char *path, uint32_t baud)
{
	const int fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
	int error;

	if (fd == -1)
		return (-1);
	if (ioctl(fd, TIOCEXCL) == -1 || set_raw_at(fd, baud) == -1) {
		error = errno;
		(void)close(fd);
		errno = error;
		return (-1);
	}
	return (fd);
}

static int64_t
clock_ms(void)
{
	struct timespec t;

	(void)clock_gettime(CLOCK_MONOTONIC, &t);
	return ((int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

bool
console_write(int fd, const uint8_t *bytes, size_t count, int within_ms)
{
	const int64_t ends = clock_ms() + within_ms;
	struct pollfd p = { .fd = fd, .events = POLLOUT };
	int64_t left;
	ssize_t wrote;

	while (count > 0) {
		wrote = write(fd, bytes, count);
		if (wrote >= 0) {
			bytes += wrote;
			count -= (size_t)wrote;
		} else if (errno != EAGAIN && errno != EINTR) {
			return (false);
		}
		left = ends - clock_ms();
		if (count > 0 && (left <= 0 ||
		    (poll(&p, 1, (int)left) == -1 && errno != EINTR)))
			return (false);
	}
	return (true);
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
