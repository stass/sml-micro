/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* own_path.h on macOS, Linux and FreeBSD, each by its own means. */

#if defined(__APPLE__)
#define	_DARWIN_C_SOURCE
#elif defined(__linux__)
#define	_DEFAULT_SOURCE
#endif

#include <sys/types.h>

#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <mach-o/dyld.h>
#elif defined(__FreeBSD__)
#include <sys/sysctl.h>
#endif

#include "own_path.h"

/* The path as the system tells it, ended by a zero byte. */
static bool
told_path(char path[static PATH_MAX])
{
#if defined(__APPLE__)
	uint32_t room = PATH_MAX;

	return (_NSGetExecutablePath(path, &room) == 0);
#elif defined(__FreeBSD__)
	const int name[] = { CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, -1 };
	size_t room = PATH_MAX;

	return (sysctl(name, 4, path, &room, NULL, 0) == 0);
#else
	const ssize_t length = readlink("/proc/self/exe", path, PATH_MAX - 1);

	if (length <= 0)
		return (false);
	path[length] = '\0';
	return (true);
#endif
}

bool
own_path(char *path, size_t room)
{
	char told[PATH_MAX], resolved[PATH_MAX];
	int length;

	if (!told_path(told) || realpath(told, resolved) == NULL)
		return (false);
	length = snprintf(path, room, "%s", resolved);
	return (length > 0 && (size_t)length < room);
}
