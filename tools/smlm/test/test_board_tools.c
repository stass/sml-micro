/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What smlm's work on a board stands on: a run of another program
 * (tool_run.h), for which this program stands in, started again under a role;
 * a console (console.h), for which a pseudo-terminal stands in; the readers of
 * text (picotool.h, usb_text.h), with their fuzz target's findings; the list
 * of this computer's devices, which only has to come; and SHA-256 (sha256.h).
 */

#define	_XOPEN_SOURCE	700
#ifdef __APPLE__
#define	_DARWIN_C_SOURCE
#endif

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "console.h"
#include "fuzz_board_text.h"
#include "picotool.h"
#include "serial_ports.h"
#include "sha256.h"
#include "unit.h"
#include "usb_devices.h"
#include "usb_text.h"

static char	*self;

/* ---- the roles of this program as another ---------------------------------- */

/* Waits longer than any case, ignoring what can be ignored. */
static int
hang(void)
{
	(void)signal(SIGTERM, SIG_IGN);
	(void)signal(SIGINT, SIG_IGN);
	for (int i = 0; i < 60; i++)
		(void)sleep(1);
	return (0);
}

static int
play(const char *role, int argc, char *argv[])
{
	if (strcmp(role, "say") == 0) {
		for (int i = 3; i < argc; i++)
			printf("[%s]", argv[i]);
		return (getchar() == EOF ? 0 : 3);
	}
	if (strcmp(role, "fail") == 0) {
		fputs("no board\n", stderr);
		return (1);
	}
	if (strcmp(role, "flood") == 0) {
		for (int i = 0; i < 100000; i++)
			printf("%07d\n", i);
		return (0);
	}
	if (strcmp(role, "pour") == 0)
		for (;;)
			puts("more");
	if (strcmp(role, "leave") == 0)
		/* A child of its own that goes on after it. */
		return (fork() == 0 ? hang() : 0);
	if (strcmp(role, "hang") == 0) {
		(void)fork();
		return (hang());
	}
	return (2);
}

/* ---- runs ------------------------------------------------------------------- */

static int	asked;

static int
never(void)
{
	return (0);
}

static int
soon(void)
{
	return (++asked > 5);
}

static tool_output_t	output;

/*
 * Runs a role with a pipe that each of its processes holds, and tells in
 * *left whether any still does afterwards.
 */
static tool_end_t
run_role(const char *role, unsigned seconds, int (*interrupted)(void),
    bool *left)
{
	char as[] = "--as", name[16], *argv[] = { self, as, name, NULL };
	struct pollfd p;
	tool_end_t end;
	int held[2];
	char byte;

	(void)snprintf(name, sizeof(name), "%s", role);
	*left = true;
	if (pipe(held) != 0)
		return (TOOL_MISSING);
	(void)fcntl(held[0], F_SETFD, FD_CLOEXEC);
	end = tool_run(argv, seconds, interrupted, &output);
	(void)close(held[1]);
	p = (struct pollfd){ .fd = held[0], .events = POLLIN };
	*left = poll(&p, 1, 5000) != 1 || read(held[0], &byte, 1) != 0;
	(void)close(held[0]);
	return (end);
}

static void
test_run(smlm_unit_t *unit)
{
	char as[] = "--as", say[] = "say", first[] = "a b", second[] = "$(x);*";
	char *argv[] = { self, as, say, first, second, NULL };
	char missing[] = "smlm-no-such-program", *none[] = { missing, NULL };
	bool left;

	SMLM_CHECK_EQ(unit, tool_run(argv, 20, never, &output), TOOL_DONE);
	SMLM_CHECK(unit, output.length == strlen("[a b][$(x);*]") &&
	    memcmp(output.untrusted, "[a b][$(x);*]", output.length) == 0);
	SMLM_CHECK_EQ(unit, tool_run(none, 20, never, &output), TOOL_MISSING);
	SMLM_CHECK_EQ(unit, run_role("fail", 20, never, &left), TOOL_FAILED);
	SMLM_CHECK(unit, output.length == 9 &&
	    memcmp(output.untrusted, "no board\n", 9) == 0);
	SMLM_CHECK_EQ(unit, run_role("flood", 20, never, &left), TOOL_DONE);
	SMLM_CHECK(unit, output.length == TOOL_OUTPUT_BYTES);
	SMLM_CHECK(unit, memcmp(output.untrusted + TOOL_OUTPUT_BYTES - 8,
	    "0099999\n", 8) == 0);
}

/* Whatever ends the run, no process of it is left. */
static void
test_run_ends_all(smlm_unit_t *unit)
{
	const time_t began = time(NULL);
	bool left;

	SMLM_CHECK_EQ(unit, run_role("hang", 1, never, &left), TOOL_STOPPED);
	SMLM_CHECK(unit, !left);
	SMLM_CHECK_EQ(unit, run_role("leave", 20, never, &left), TOOL_DONE);
	SMLM_CHECK(unit, !left);
	SMLM_CHECK_EQ(unit, run_role("pour", 1, never, &left), TOOL_STOPPED);
	SMLM_CHECK(unit, !left);
	asked = 0;
	SMLM_CHECK_EQ(unit, run_role("hang", 20, soon, &left),
	    TOOL_INTERRUPTED);
	SMLM_CHECK(unit, !left);
	SMLM_CHECK(unit, time(NULL) - began < 40);
}

/* A run whose output is this program's own, as that of smlmc is. */
static void
test_run_openly(smlm_unit_t *unit)
{
	char sh[] = "/bin/sh", c[] = "-c", three[] = "exit 3";
	char killed[] = "kill -9 $$", forever[] = "sleep 60";
	char directory[] = "/", none[] = "/nonexistent/smlmc";
	int status;

	SMLM_CHECK_EQ(unit, tool_run_openly((char *[]){ sh, c, three, NULL },
	    20, never, &status), TOOL_FAILED);
	SMLM_CHECK_EQ(unit, status, 3);
	SMLM_CHECK_EQ(unit, tool_run_openly((char *[]){ sh, c, killed, NULL },
	    20, never, &status), TOOL_FAILED);
	SMLM_CHECK_EQ(unit, status, 128 + SIGKILL);
	SMLM_CHECK_EQ(unit, tool_run_openly((char *[]){ directory, NULL }, 20,
	    never, &status), TOOL_FAILED);
	SMLM_CHECK_EQ(unit, status, -1);
	SMLM_CHECK_EQ(unit, tool_run_openly((char *[]){ none, NULL }, 20,
	    never, &status), TOOL_MISSING);
	SMLM_CHECK_EQ(unit, tool_run_openly((char *[]){ sh, c, forever, NULL },
	    1, never, &status), TOOL_STOPPED);
	asked = 0;
	SMLM_CHECK_EQ(unit, tool_run_openly((char *[]){ sh, c, forever, NULL },
	    20, soon, &status), TOOL_INTERRUPTED);
}

/* ---- the console ------------------------------------------------------------- */

/*
 * What a board writes arrives as written, nothing goes back to the board, and
 * a board that leaves is seen.
 */
static void
test_console(smlm_unit_t *unit)
{
	static const char line[] = "end\r\n\x03\x04\x7f";
	const int board = posix_openpt(O_RDWR | O_NOCTTY);
	struct pollfd back;
	uint8_t bytes[64];
	int fd, holder, count = 0, got;

	SMLM_CHECK(unit, board != -1 && grantpt(board) == 0 &&
	    unlockpt(board) == 0);
	/* A system may forget the settings while no one holds the terminal. */
	holder = open(ptsname(board), O_RDWR | O_NOCTTY);
	SMLM_CHECK(unit, holder != -1);
	fd = console_open(ptsname(board));
	SMLM_CHECK(unit, fd != -1);
	SMLM_CHECK_EQ(unit, console_read(fd, bytes, sizeof(bytes), 10), 0);
	SMLM_CHECK_EQ(unit, write(board, line, sizeof(line) - 1),
	    (ssize_t)sizeof(line) - 1);
	while (count < (int)sizeof(line) - 1) {
		got = console_read(fd, bytes + count,
		    sizeof(bytes) - (size_t)count, 2000);
		SMLM_CHECK(unit, got > 0);
		count += got;
	}
	SMLM_CHECK(unit, count == (int)sizeof(line) - 1 &&
	    memcmp(bytes, line, sizeof(line) - 1) == 0);
	back = (struct pollfd){ .fd = board, .events = POLLIN };
	SMLM_CHECK_EQ(unit, poll(&back, 1, 50), 0);
	(void)close(holder);
	(void)close(board);
	SMLM_CHECK_EQ(unit, console_read(fd, bytes, sizeof(bytes), 2000), -1);
	(void)close(fd);
	SMLM_CHECK_EQ(unit, console_open("/dev/null"), -1);
}

/*
 * A port that a board is loaded through carries every byte both ways, unchanged
 * and not echoed, and is the program's alone.
 */
static void
test_port(smlm_unit_t *unit)
{
	const int board = posix_openpt(O_RDWR | O_NOCTTY);
	uint8_t sent[256], bytes[256];
	int fd, count = 0, got;

	SMLM_CHECK(unit, board != -1 && grantpt(board) == 0 &&
	    unlockpt(board) == 0);
	fd = console_open_port(ptsname(board), 115200);
	SMLM_CHECK(unit, fd != -1);
#ifndef __APPLE__	/* which opens a pseudo-terminal again all the same */
	if (geteuid() != 0) {
		SMLM_CHECK_EQ(unit, console_open_port(ptsname(board), 115200),
		    -1);
		SMLM_CHECK_EQ(unit, errno, EBUSY);
	}
#endif
	for (int i = 0; i < 256; i++)
		sent[i] = (uint8_t)i;
	SMLM_CHECK(unit, console_write(fd, sent, sizeof(sent), 2000));
	while (count < 256) {
		got = console_read(board, bytes + count,
		    sizeof(bytes) - (size_t)count, 2000);
		SMLM_CHECK(unit, got > 0);
		count += got;
	}
	SMLM_CHECK(unit, memcmp(bytes, sent, sizeof(sent)) == 0);
	SMLM_CHECK_EQ(unit, write(board, "ab\n", 3), 3);
	SMLM_CHECK_EQ(unit, console_read(fd, bytes, sizeof(bytes), 2000), 3);
	SMLM_CHECK_EQ(unit, console_read(board, bytes, sizeof(bytes), 50), 0);

	/* A port that takes nothing more ends the write at its time. */
	got = 0;
	while (got < 10000 && console_write(fd, sent, sizeof(sent), 20))
		got++;
	SMLM_CHECK(unit, got < 10000);
	(void)close(board);
	SMLM_CHECK(unit, !console_write(fd, sent, sizeof(sent), 100));
	(void)close(fd);
	SMLM_CHECK_EQ(unit, console_open_port("/dev/null", 115200), -1);
	SMLM_CHECK(unit, errno != EINVAL);
}

/*
 * A port has the rate that it was opened at, a board's, or it is refused:
 * FreeBSD holds a pseudo-terminal at 115200 baud and answers that the rate was
 * set.
 */
static void
test_port_rate(smlm_unit_t *unit)
{
	const uint32_t baud = serial_bridge_of(0x1366, 0x1069)->baud;
	const int board = posix_openpt(O_RDWR | O_NOCTTY);
	struct termios t;
	int fd;

	SMLM_CHECK(unit, board != -1 && grantpt(board) == 0 &&
	    unlockpt(board) == 0);
	fd = console_open_port(ptsname(board), baud);
#ifdef __FreeBSD__
	SMLM_CHECK_EQ(unit, fd, -1);
	SMLM_CHECK_EQ(unit, errno, EINVAL);
	fd = console_open_port(ptsname(board), 115200);
	SMLM_CHECK(unit, fd != -1 && tcgetattr(fd, &t) == 0);
	SMLM_CHECK(unit, cfgetospeed(&t) == 115200);
#else
	SMLM_CHECK(unit, fd != -1 && tcgetattr(fd, &t) == 0);
#ifdef __linux__	/* whose termios has a name for it, no number */
	SMLM_CHECK(unit, cfgetospeed(&t) == B1000000);
#else
	SMLM_CHECK(unit, cfgetospeed(&t) == baud);
#endif
#endif
	(void)close(fd);
	(void)close(board);
}

/* The bridge's port is the one whose interface comes in its turn. */
static void
test_bridge_ports(smlm_unit_t *unit)
{
	const serial_bridge_t *const bridge = serial_bridge_of(0x1366, 0x1069);
	serial_device_t device = { .count = 0 };
	serial_ports_t ports = { .count = 0 };

	SMLM_CHECK(unit, bridge != NULL);
	SMLM_CHECK(unit, serial_bridge_of(0x1366, 0x1020) == NULL);
	SMLM_CHECK(unit, serial_bridge_of(USB_VENDOR, 0x1069) == NULL);
	serial_device_add(&device, 3, "/dev/second");
	serial_ports_add(&ports, 9, bridge, &device);
	SMLM_CHECK(unit, ports.count == 0);
	serial_device_add(&device, 1, "/dev/first");
	serial_ports_add(&ports, 9, bridge, &device);
	SMLM_CHECK(unit, ports.count == 1);
	SMLM_CHECK(unit, strcmp(ports.items[0].path_untrusted,
	    "/dev/second") == 0);
	SMLM_CHECK(unit, ports.items[0].attachment == 9);
}

/* ---- the readers of text ------------------------------------------------------ */

static const tool_output_t *
answered(const char *text)
{
	output.length = strlen(text);
	memcpy(output.untrusted, text, output.length);
	return (&output);
}

static void
test_version(smlm_unit_t *unit)
{
	static const char *const fit[] = { "picotool v2.3.1 (Darwin)\n",
	    "picotool v2.3.10\n", "picotool v2.10.0 x", "picotool v3.0.0\n" };
	static const char *const unfit[] = { "", "picotool v2.3.0 (x)\n",
	    "picotool v1.9.9\n", "picotool v2.3.1", "picotool v2.3\n",
	    "picotool v2.3.1-dev\n", "picotool v2.3.99999\n",
	    "\npicotool v2.3.1 \n", "picotool 2.3.1\n" };

	for (size_t i = 0; i < sizeof(fit) / sizeof(fit[0]); i++)
		SMLM_CHECK(unit, picotool_version_fits(answered(fit[i])));
	for (size_t i = 0; i < sizeof(unfit) / sizeof(unfit[0]); i++)
		SMLM_CHECK(unit, !picotool_version_fits(answered(unfit[i])));
}

static void
test_last_line(smlm_unit_t *unit)
{
	char line[8];

	picotool_last_line(answered("one\rtwo\n \n\n"), line, sizeof(line));
	SMLM_CHECK(unit, strcmp(line, "two") == 0);
	picotool_last_line(answered("0123456789"), line, sizeof(line));
	SMLM_CHECK(unit, strcmp(line, "0123456") == 0);
	picotool_last_line(answered(" \n"), line, sizeof(line));
	SMLM_CHECK(unit, line[0] == '\0');
}

static void
test_usb_text(smlm_unit_t *unit)
{
	uint16_t vendor, product;
	uint8_t bus, address;

	SMLM_CHECK(unit, usb_text_identity("vendor=0x2e8a product=0x000a "
	    "devclass=0xef sernum=\"vendor=0x0000\"", &vendor, &product));
	SMLM_CHECK_EQ(unit, vendor, 0x2e8a);
	SMLM_CHECK_EQ(unit, product, 0x000a);
	SMLM_CHECK(unit, !usb_text_identity("vendor=0x2e8 product=0x000a ",
	    &vendor, &product));
	SMLM_CHECK(unit, !usb_text_identity("vendor=0x2e8a product=0x000",
	    &vendor, &product));
	SMLM_CHECK(unit, !usb_text_identity("", &vendor, &product));

	SMLM_CHECK(unit, usb_text_location("bus=0 hubaddr=1 port=4 devaddr=5 "
	    "interface=0 ugen=ugen3.12", &bus, &address));
	SMLM_CHECK_EQ(unit, bus, 3);
	SMLM_CHECK_EQ(unit, address, 12);
	SMLM_CHECK(unit, !usb_text_location("bus=0 ugen=ugen0.256", &bus,
	    &address));
	SMLM_CHECK(unit, !usb_text_location("bus=0 ugen=ugen0.", &bus,
	    &address));
	SMLM_CHECK(unit, !usb_text_location("bus=0", &bus, &address));
	SMLM_CHECK(unit, usb_text_interface("bus=0 hubaddr=1 port=4 devaddr=5 "
	    "interface=2 ugen=ugen0.5", &bus));
	SMLM_CHECK_EQ(unit, bus, 2);
	SMLM_CHECK(unit, !usb_text_interface("bus=0 interface=256 ugen=ugen0.5",
	    &bus));
	SMLM_CHECK(unit, !usb_text_interface("bus=0 interface=2", &bus));
	SMLM_CHECK(unit, !usb_text_interface("bus=0 ugen=ugen0.5", &bus));
}

static void
test_findings_replay(smlm_unit_t *unit)
{
	const struct dirent *entry;
	static uint8_t bytes[65536];
	char path[1024];
	size_t count;
	FILE *f;
	DIR *const d = opendir(SMLM_FUZZ_BOARD_TEXT_FINDINGS);

	SMLM_CHECK(unit, d != NULL);
	while ((entry = readdir(d)) != NULL) {
		if (entry->d_name[0] == '.')
			continue;
		(void)snprintf(path, sizeof(path), "%s/%s",
		    SMLM_FUZZ_BOARD_TEXT_FINDINGS, entry->d_name);
		f = fopen(path, "rb");
		SMLM_CHECK(unit, f != NULL);
		count = fread(bytes, 1, sizeof(bytes), f);
		(void)fclose(f);
		(void)LLVMFuzzerTestOneInput(bytes, count);
	}
	(void)closedir(d);
}

/* Whatever is attached, this computer's lists come, and nothing is opened. */
static void
test_device_list(smlm_unit_t *unit)
{
	usb_devices_t devices;
	serial_ports_t ports;
	bool listed = false;

	for (int i = 0; i < 50 && !listed; i++) {
		listed = usb_devices_list(&devices) &&
		    serial_ports_list(&ports);
		if (!listed)
			(void)poll(NULL, 0, 100);
	}
	SMLM_CHECK(unit, listed);
	for (size_t i = 0; i < ports.count && i < SERIAL_PORTS_KEPT; i++)
		SMLM_CHECK(unit, strncmp(ports.items[i].path_untrusted, "/dev/",
		    5) == 0);
	printf("%zu serial ports of known bridges\n", ports.count);
}

/* ---- SHA-256 -------------------------------------------------------------------- */

static bool
digest_is(const uint8_t *bytes, size_t count, const char *want)
{
	uint8_t digest[SMLM_SHA256_BYTES];
	char text[2 * SMLM_SHA256_BYTES + 1];

	smlm_sha256(bytes, count, digest);
	for (int i = 0; i < SMLM_SHA256_BYTES; i++)
		(void)snprintf(text + 2 * i, 3, "%02x", digest[i]);
	return (strcmp(text, want) == 0);
}

/*
 * The examples of FIPS 180-4's companion (one block, two blocks, a million
 * letters), the empty message, and the lengths about a block's end.
 */
static void
test_sha256(smlm_unit_t *unit)
{
	static const char two[] =
	    "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq";
	static uint8_t letters[1000000];

	memset(letters, 'a', sizeof(letters));
	SMLM_CHECK(unit, digest_is(letters, 0, "e3b0c44298fc1c149afbf4c8996fb924"
	    "27ae41e4649b934ca495991b7852b855"));
	SMLM_CHECK(unit, digest_is((const uint8_t *)"abc", 3,
	    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"));
	SMLM_CHECK(unit, digest_is((const uint8_t *)two, sizeof(two) - 1,
	    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"));
	SMLM_CHECK(unit, digest_is(letters, sizeof(letters),
	    "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"));
	SMLM_CHECK(unit, digest_is(letters, 55,
	    "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"));
	SMLM_CHECK(unit, digest_is(letters, 56,
	    "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"));
	SMLM_CHECK(unit, digest_is(letters, 64,
	    "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"));
}

static const smlm_unit_case_t	cases[] = {
	SMLM_UNIT_CASE(test_run),
	SMLM_UNIT_CASE(test_run_ends_all),
	SMLM_UNIT_CASE(test_run_openly),
	SMLM_UNIT_CASE(test_console),
	SMLM_UNIT_CASE(test_port),
	SMLM_UNIT_CASE(test_port_rate),
	SMLM_UNIT_CASE(test_bridge_ports),
	SMLM_UNIT_CASE(test_version),
	SMLM_UNIT_CASE(test_last_line),
	SMLM_UNIT_CASE(test_usb_text),
	SMLM_UNIT_CASE(test_findings_replay),
	SMLM_UNIT_CASE(test_device_list),
	SMLM_UNIT_CASE(test_sha256),
};

int
main(int argc, char **argv)
{
	if (argc > 2 && strcmp(argv[1], "--as") == 0)
		return (play(argv[2], argc, argv));
	self = argv[0];
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
