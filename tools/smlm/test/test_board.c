/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What smlm does to a board (board.h), over a computer that is a model: its
 * list of devices, its clock, a stand-in for picotool that obeys the argument
 * lists on a flash of its own and can fail, hang or be cut at any step, and a
 * stand-in for the ready-made firmware, which decides at each start what the
 * slot holds and writes its report to the console.  No board and no picotool
 * is touched.
 */

#define	_XOPEN_SOURCE	700
#ifdef __APPLE__
#define	_DARWIN_C_SOURCE	/* mkdtemp */
#endif

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "board.h"
#include "picotool.h"
#include "sha256.h"
#include "slot_header.h"
#include "unit.h"

enum {
	ERASE_BYTES = SMLM_SLOT_RP2040_ERASE_BYTES,
	SLOT_BYTES = ERASE_BYTES + SMLM_SLOT_RP2040_CAPACITY,
	/* The commands of a load that change the board: erase, write, write. */
	LOAD_CHANGES = 3,
	RESTART_TAKES_MS = 700,
};

/* What follows a fault of an image without lines. */
#define	NO_LINES	"The image was built without the lines of its source. "	\
	"smlmc build --debug keeps them.\n"
#define	IDENTITY	"smlmicro 00000001 0.1 KB2040\n"
#define	DIGEST_TEXT	(2 * SMLM_SHA256_BYTES + 1)

/* What happens to the changing command whose turn it is. */
typedef enum fault {
	FAULT_NONE,
	FAULT_BEFORE,		/* it fails and has done nothing */
	FAULT_INSIDE,		/* its range holds any bytes: it fails */
	FAULT_AFTER,		/* it did its work and fails */
	FAULT_HANG,		/* it does nothing and passes its deadline */
} fault_t;

/* The modeled computer, board and flash. */
typedef struct model {
	char		 directory[64];
	int64_t		 now;

	/* The bus: the board's own device, and how many others there are. */
	usb_device_t	 device;
	size_t		 others;
	int		 joined_at;	/* another comes after so many changes */
	bool		 swapped;	/* the loader read is not the one there */
	int64_t		 listed_from;	/* off the bus until then */
	uint16_t	 next_product;
	bool		 unsettled;

	/* The board. */
	uint8_t		 identity[SMLM_SLOT_LINE_BYTES];
	uint8_t		 slot[SLOT_BYTES];
	bool		 keeps_running;	/* the request for the loader is lost */
	bool		 hangs_obeyed;	/* it is obeyed, and picotool hangs */
	bool		 never_starts;	/* it comes back in its loader */

	/* picotool. */
	const char	*version;	/* NULL: there is no picotool */
	bool		 unreadable;
	fault_t		 fault;
	int		 fault_at;	/* the changing command, from 0 */
	int		 changes;	/* the changing commands so far */
	int		 commands;
	bool		 strayed;	/* a change outside the slot */
	int64_t		 interrupt_at;	/* 0: never */

	/* The console: NULL for what the firmware says itself. */
	const char	*says;
	const char	*first_says;	/* at the first opening alone */
	int		 openings;
	char		 text[1024];
	size_t		 said;
	bool		 was_found;
	bool		 no_console;

	/* While a project's program runs: NULL for a program of no project. */
	const project_t	*project;
	const char	*later;		/* a report after the first */
	int64_t		 gone_at;	/* the board leaves the bus; 0: never */
	bool		 falls_back;	/* and comes back in its loader */
	bool		 is_reset;	/* and comes back running */
	int64_t		 unread_at;	/* nobody reads on; 0: never */
	char		 heard[1024];	/* the words of fares() */
} model_t;

static model_t	model;

/* The words of the last outcome. */
static char	words[2048];

static uint8_t	image[3 * ERASE_BYTES + 77];
static uint8_t	earlier[2 * ERASE_BYTES];

/* ---- the stand-in for the firmware --------------------------------------- */

/* The program that the board starts, which its firmware decides as it does. */
typedef enum starts {
	STARTS_NONE,
	STARTS_WHOLE,
	STARTS_DAMAGED,
	STARTS_FOREIGN,
} starts_t;

static starts_t
start_decision(char digest[static DIGEST_TEXT])
{
	uint8_t found[SMLM_SHA256_BYTES];
	smlm_slot_program_t program;

	digest[0] = '\0';
	switch (smlm_slot_read_header(model.slot, ERASE_BYTES,
	    SMLM_SLOT_RP2040_CAPACITY, &program)) {
	case SMLM_SLOT_SLOT_STATE_NONE:
		return (STARTS_NONE);
	case SMLM_SLOT_SLOT_STATE_FOREIGN:
		return (STARTS_FOREIGN);
	case SMLM_SLOT_SLOT_STATE_PRESENT:
		break;
	}
	for (int i = 0; i < SMLM_SHA256_BYTES; i++)
		snprintf(digest + 2 * i, 3, "%02x", program.digest[i]);
	smlm_sha256(model.slot + ERASE_BYTES, program.length, found);
	return (memcmp(found, program.digest, sizeof(found)) == 0 ?
	    STARTS_WHOLE : STARTS_DAMAGED);
}

/* Puts the words on the console, the slot's digest for each @. */
static void
send(const char *says, const char *digest)
{
	model.said = 0;
	model.text[0] = '\0';
	for (size_t used = 0; *says != '\0'; says++) {
		used += (size_t)snprintf(model.text + used,
		    sizeof(model.text) - used, *says == '@' ? "%s" : "%.1s",
		    *says == '@' ? digest : says);
	}
}

/* The report of the firmware, or the case's words with the slot's digest. */
static void
write_report(void)
{
	char digest[DIGEST_TEXT];
	const starts_t starts = start_decision(digest);
	const char *says = model.says;

	if (model.openings == 1 && model.first_says != NULL)
		says = model.first_says;
	if (says == NULL)
		says = starts == STARTS_NONE ? "\n" IDENTITY "none\nend\n" :
		    starts == STARTS_FOREIGN ? "\n" IDENTITY "foreign\nend\n" :
		    starts == STARTS_DAMAGED ?
		    "\n" IDENTITY "present @\ndamaged\nend\n" :
		    "\n" IDENTITY "present @\napp running\nend\n";
	send(says, digest);
}

/* ---- the stand-in for picotool ------------------------------------------- */

static void
restart_into(uint16_t product)
{
	model.next_product = product;
	model.listed_from = model.now + RESTART_TAKES_MS;
	model.device.attachment++;
	model.device.address++;
}

/* The argument after the option, or NULL. */
static const char *
after(char *const argv[], const char *option)
{
	for (; *argv != NULL; argv++)
		if (strcmp(*argv, option) == 0)
			return (argv[1]);
	return (NULL);
}

/*
 * Whether the command is for the board that is there.  picotool refuses a
 * command whose device does not come after everything else but -f.
 */
static bool
names_the_board(char *const argv[])
{
	const char *bus = after(argv, "--bus");
	const char *address = after(argv, "--address");
	size_t count = 0;

	while (argv[count] != NULL)
		count++;
	if (strcmp(argv[count - 1], "-f") == 0)
		count--;
	if (count < 6 || strcmp(argv[count - 4], "--bus") != 0)
		return (false);
	return (bus != NULL && address != NULL &&
	    atoi(bus) == model.device.bus &&
	    atoi(address) == model.device.address &&
	    model.now >= model.listed_from);
}

/*
 * One change of the range of flash from from to to, where bytes, or erased
 * flash with NULL, is to stand; the case's fault takes its turn here.
 */
static tool_end_t
change(uint32_t from, uint32_t to, const uint8_t *bytes, size_t count)
{
	const fault_t fault = model.changes++ == model.fault_at ?
	    model.fault : FAULT_NONE;
	uint8_t *at;

	if (from < SMLM_SLOT_RP2040_HEADER_ADDRESS || from >= to ||
	    to > SMLM_SLOT_RP2040_HEADER_ADDRESS + SLOT_BYTES) {
		model.strayed = true;
		return (TOOL_DONE);
	}
	if (fault == FAULT_BEFORE)
		return (TOOL_FAILED);
	if (fault == FAULT_HANG)
		return (TOOL_STOPPED);
	at = model.slot + (from - SMLM_SLOT_RP2040_HEADER_ADDRESS);
	memset(at, SMLM_SLOT_ERASED_BYTE, to - from);
	if (bytes != NULL)
		memcpy(at, bytes, count);
	if (fault == FAULT_INSIDE)
		for (uint32_t i = 0; i < to - from; i += 7)
			at[i] ^= (uint8_t)(i / 7 + 1);
	return (fault == FAULT_NONE ? TOOL_DONE : TOOL_FAILED);
}

static tool_end_t
load(char *const argv[])
{
	static uint8_t bytes[SLOT_BYTES + 1];
	const char *to = after(argv, "-o");
	uint32_t from, end;
	size_t count;
	FILE *f;

	/* load ... -v FILE -t bin -o ADDRESS */
	f = fopen(after(argv, "-v"), "rb");
	if (f == NULL || to == NULL)
		return (TOOL_FAILED);
	count = fread(bytes, 1, sizeof(bytes), f);
	fclose(f);
	from = (uint32_t)strtoul(to, NULL, 0);
	end = from + (uint32_t)count + ERASE_BYTES - 1;
	return (change(from, end - end % ERASE_BYTES, bytes, count));
}

static tool_end_t
erase(char *const argv[])
{
	char *const *at = argv;

	while (*at != NULL && strcmp(*at, "-r") != 0)
		at++;
	if (*at == NULL) {
		/* Without a range picotool erases the whole flash. */
		model.strayed = true;
		return (TOOL_DONE);
	}
	return (change((uint32_t)strtoul(at[1], NULL, 0),
	    (uint32_t)strtoul(at[2], NULL, 0), NULL, 0));
}

static tool_end_t
save(char *const argv[])
{
	FILE *f;

	if (model.unreadable)
		return (TOOL_FAILED);
	/* save -r FROM TO FILE */
	f = fopen(argv[5], "wb");
	if (f == NULL)
		return (TOOL_FAILED);
	fwrite(model.identity, 1, sizeof(model.identity), f);
	return (fclose(f) == 0 ? TOOL_DONE : TOOL_FAILED);
}

static tool_end_t
restart(char *const argv[])
{
	const bool loader = model.device.product == USB_PRODUCT_LOADER;

	if (after(argv, "-u") == NULL) {
		if (!loader)
			return (TOOL_FAILED);
		restart_into(model.never_starts ? USB_PRODUCT_LOADER :
		    USB_PRODUCT_RUNNING);
		return (TOOL_DONE);
	}
	if (loader || model.keeps_running)
		return (TOOL_FAILED);
	restart_into(USB_PRODUCT_LOADER);
	return (model.hangs_obeyed ? TOOL_STOPPED : TOOL_DONE);
}

static tool_end_t
answer(tool_output_t *out, tool_end_t end, const char *text)
{
	out->length = strlen(text);
	memcpy(out->untrusted, text, out->length);
	return (end);
}

static bool
interrupted(void *context)
{
	(void)context;
	return (model.interrupt_at != 0 && model.now >= model.interrupt_at);
}

static tool_end_t
stand_in(void *context, char *const argv[], unsigned seconds,
    tool_output_t *out)
{
	const char *const name = argv[1];
	tool_end_t end = TOOL_FAILED;

	(void)context;
	if (interrupted(NULL))
		model.strayed = true;	/* begun after the interrupt */
	if (model.version == NULL)
		return (answer(out, TOOL_MISSING, ""));
	if (strcmp(name, "version") == 0)
		return (answer(out, TOOL_DONE, model.version));
	model.commands++;
	if (!names_the_board(argv))
		return (answer(out, TOOL_FAILED, "No accessible device\n"));
	model.now += 200;
	if (strcmp(name, "reboot") == 0)
		end = restart(argv);
	else if (strcmp(name, "save") == 0)
		end = save(argv);
	else if (strcmp(name, "erase") == 0)
		end = erase(argv);
	else if (strcmp(name, "load") == 0)
		end = load(argv);
	if (end == TOOL_STOPPED)
		model.now += (int64_t)seconds * 1000;
	return (answer(out, end, end == TOOL_FAILED ?
	    "Writing: 40%\r\nERROR: \x1b[31mno\n\n" : "OK\n"));
}

/* ---- the computer --------------------------------------------------------- */

static bool
list(void *context, usb_devices_t *out)
{
	(void)context;
	*out = (usb_devices_t){ .count = 0 };
	if (model.listed_from != INT64_MAX && model.now >= model.listed_from) {
		model.device.product = model.next_product;
		usb_devices_add(out, model.device);
	}
	if (model.swapped && model.was_found)
		out->items[0].attachment = 99;
	if (model.changes >= model.joined_at && model.was_found)
		model.others = 1;
	for (size_t i = 0; i < model.others; i++)
		usb_devices_add(out, (usb_device_t){ .attachment = 1000 + i,
		    .product = USB_PRODUCT_LOADER });
	return (!model.unsettled);
}

/* No serial port is attached to this computer. */
static bool
list_ports(void *context, serial_ports_t *out)
{
	(void)context;
	out->count = 0;
	return (true);
}

static bool
open_console(void *context, const usb_device_t *device)
{
	(void)context;
	(void)device;
	if (model.no_console)
		return (false);
	model.openings++;
	write_report();
	return (true);
}

/* At most seven bytes at once, so lines arrive in parts. */
static int
read_console(void *context, uint8_t *bytes, size_t room, int wait_ms)
{
	size_t count = strlen(model.text + model.said);

	(void)context;
	if (model.gone_at != 0 && model.now >= model.gone_at) {
		restart_into(model.falls_back ? USB_PRODUCT_LOADER :
		    USB_PRODUCT_RUNNING);
		if (!model.falls_back && !model.is_reset)
			model.listed_from = INT64_MAX;
		model.gone_at = 0;
		return (BOARD_CONSOLE_LOST);
	}
	if (count == 0) {
		model.now += wait_ms;
		if (model.openings > 1 && model.later != NULL) {
			char digest[DIGEST_TEXT];

			(void)start_decision(digest);
			send(model.later, digest);
			model.later = NULL;
		}
		return (0);
	}
	count = count < 7 ? count : 7;
	count = count < room ? count : room;
	memcpy(bytes, model.text + model.said, count);
	model.said += count;
	return ((int)count);
}

static void
close_console(void *context)
{
	(void)context;
}

static int64_t
now_ms(void *context)
{
	(void)context;
	return (model.now);
}

static void
sleep_ms(void *context, int ms)
{
	(void)context;
	model.now += ms;
}

static void
found(void *context, const smlm_slot_identity_t *identity, bool failed)
{
	(void)context;
	(void)identity;
	(void)failed;
	model.was_found = true;
}

static bool
is_read(void *context)
{
	(void)context;
	return (model.unread_at == 0 || model.now < model.unread_at);
}

static void
fares(void *context, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report)
{
	const size_t used = strlen(model.heard);
	FILE *const f = tmpfile();

	(void)context;
	if (f == NULL)
		return;
	board_say_fares(f, program, was, report);
	rewind(f);
	(void)fread(model.heard + used, 1, sizeof(model.heard) - used - 1, f);
	fclose(f);
}

/* ---- the cases' own steps -------------------------------------------------- */

/* Puts a program in the slot, with the header that the writer makes of it. */
static void
fill_slot(const uint8_t *bytes, size_t size)
{
	smlm_slot_header_fields_t header = { .magic = SMLM_SLOT_MAGIC,
	    .format = SMLM_SLOT_FORMAT, .length = (uint32_t)size };

	memset(model.slot, SMLM_SLOT_ERASED_BYTE, sizeof(model.slot));
	smlm_sha256(bytes, size, header.digest);
	smlm_slot_put_header(model.slot, &header);
	memcpy(model.slot + ERASE_BYTES, bytes, size);
}

/* A KB2040 that runs SMLMicro with an earlier program in its slot. */
static void
begin(void)
{
	for (size_t i = 0; i < sizeof(image); i++)
		image[i] = (uint8_t)(i * 31 + i / 256);
	for (size_t i = 0; i < sizeof(earlier); i++)
		earlier[i] = (uint8_t)(i * 17 + 5);
	model = (model_t){
		.now = 1000,
		.device = { .attachment = 7, .bus = 2, .address = 5,
		    .product = USB_PRODUCT_RUNNING },
		.next_product = USB_PRODUCT_RUNNING,
		.version = "picotool v2.3.1 (Darwin, Release)\n",
		.fault_at = -1,
		.joined_at = INT_MAX,
	};
	memset(model.identity, SMLM_SLOT_ERASED_BYTE, sizeof(model.identity));
	memcpy(model.identity, IDENTITY, strlen(IDENTITY));
	fill_slot(earlier, sizeof(earlier));
}

/* One command over the model; its words are then in words. */
static board_end_t
command(const uint8_t *bytes, size_t size)
{
	static const char *const files[] = { "identity.bin", "image.bin",
	    "header.bin" };
	const board_host_t host = {
		.directory = model.directory,
		.list = list,
		.tool = stand_in,
		.open_console = open_console,
		.read_console = read_console,
		.close_console = close_console,
		.ports = list_ports,
		.now_ms = now_ms,
		.sleep_ms = sleep_ms,
		.interrupted = interrupted,
		.is_read = is_read,
		.found = found,
		.fares = fares,
	};
	const board_program_t program = { .image = bytes, .size = size,
	    .project = model.project };
	board_outcome_t outcome;
	char path[128];
	FILE *f;

	snprintf(model.directory, sizeof(model.directory),
	    "/tmp/smlm-board.XXXXXX");
	if (mkdtemp(model.directory) == NULL)
		return (BOARD_NO_FILE);
	board_write_slot(&host, bytes != NULL ? &program : NULL, &outcome);
	for (size_t i = 0; i < sizeof(files) / sizeof(files[0]); i++) {
		snprintf(path, sizeof(path), "%s/%s", model.directory,
		    files[i]);
		(void)unlink(path);
	}
	(void)rmdir(model.directory);

	memset(words, 0, sizeof(words));
	f = tmpfile();
	if (f != NULL) {
		board_say(f, &outcome, "0.2");
		rewind(f);
		(void)fread(words, 1, sizeof(words) - 1, f);
		fclose(f);
	}
	return (outcome.end);
}

static board_end_t
load_image(void)
{
	return (command(image, sizeof(image)));
}

static board_end_t
stop(void)
{
	return (command(NULL, 0));
}

static bool
says(const char *text)
{
	if (strcmp(words, text) == 0)
		return (true);
	fprintf(stderr, "said: %s", words);
	return (false);
}

static bool
slot_untouched(void)
{
	return (model.changes == 0 && !model.strayed &&
	    memcmp(model.slot + ERASE_BYTES, earlier, sizeof(earlier)) == 0);
}

/* ---- the cases -------------------------------------------------------------- */

static void
test_load(smlm_unit_t *unit)
{
	char digest[DIGEST_TEXT];

	begin();
	SMLM_CHECK_EQ(unit, load_image(), BOARD_RUNS);
	SMLM_CHECK(unit, says("Running. It starts by itself whenever the board "
	    "has power.\n"));
	SMLM_CHECK(unit, model.was_found && !model.strayed);
	SMLM_CHECK_EQ(unit, model.changes, LOAD_CHANGES);
	SMLM_CHECK_EQ(unit, start_decision(digest), STARTS_WHOLE);
	SMLM_CHECK(unit, memcmp(model.slot + ERASE_BYTES, image,
	    sizeof(image)) == 0);
}

/* A board already in its loader is loaded alike, and a full slot as well. */
static void
test_load_from_loader(smlm_unit_t *unit)
{
	static uint8_t largest[BOARD_IMAGE_BYTES];

	begin();
	model.device.product = model.next_product = USB_PRODUCT_LOADER;
	SMLM_CHECK_EQ(unit, command(largest, sizeof(largest)), BOARD_RUNS);
	SMLM_CHECK(unit, !model.strayed);
}

static void
test_stop(smlm_unit_t *unit)
{
	char digest[DIGEST_TEXT];

	begin();
	SMLM_CHECK_EQ(unit, stop(), BOARD_CLEARED);
	SMLM_CHECK(unit, says("Stopped. The board has no program and starts "
	    "none at power on.\n"));
	SMLM_CHECK_EQ(unit, model.changes, 1);
	SMLM_CHECK_EQ(unit, start_decision(digest), STARTS_NONE);
}

/*
 * Whatever step is cut, before, inside or after its work, the board starts the
 * earlier program whole, the new one whole, or none; and the words claim
 * neither.  A cut leaves the unit under operation with any bytes, so while a
 * unit of the image is one no header may stand: a digest that differs is not
 * enough, as such a unit can read otherwise the next time.
 */
static void
test_cut_writes(smlm_unit_t *unit)
{
	char digest[DIGEST_TEXT];
	starts_t starts;

	for (int at = 0; at < LOAD_CHANGES; at++)
		for (int f = FAULT_BEFORE; f <= FAULT_HANG; f++) {
			begin();
			model.fault = (fault_t)f;
			model.fault_at = at;
			SMLM_CHECK_EQ(unit, load_image(), BOARD_WRITE_FAILED);
			SMLM_CHECK(unit, strstr(words, "The write did not "
			    "finish. What the board holds is not known until "
			    "it reports: run this again.\n") == words);
			SMLM_CHECK_EQ(unit, model.changes, at + 1);
			starts = start_decision(digest);
			SMLM_CHECK(unit, starts != STARTS_DAMAGED);

			/* The next command finds the board and loads it. */
			model.fault_at = -1;
			SMLM_CHECK_EQ(unit, load_image(), BOARD_RUNS);
		}
}

static void
test_cut_stop(smlm_unit_t *unit)
{
	begin();
	model.fault = FAULT_HANG;
	model.fault_at = 0;
	SMLM_CHECK_EQ(unit, stop(), BOARD_WRITE_FAILED);
	SMLM_CHECK(unit, says("The write did not finish. The program may still "
	    "start at power on. Run smlm stop again.\n"
	    "picotool did not end in time and was stopped.\n"));
}

/* The request into the loader that hangs once it was obeyed is no failure. */
static void
test_hung_request(smlm_unit_t *unit)
{
	begin();
	model.hangs_obeyed = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_RUNS);
	SMLM_CHECK(unit, model.now < 1000 + 10000);

	begin();
	model.keeps_running = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NO_LOADER);
	SMLM_CHECK(unit, says("The board did not go into its loader. Hold "
	    "BOOTSEL, plug it in, and run this again.\n"
	    "picotool said: ERROR: \\x1b[31mno\n"));
	SMLM_CHECK(unit, slot_untouched());
}

static void
test_board_count(smlm_unit_t *unit)
{
	begin();
	model.listed_from = INT64_MAX;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NOT_ONE);
	SMLM_CHECK(unit, says("No board found. Plug one in with a cable that "
	    "carries data. If it does not run SMLMicro yet, hold BOOTSEL "
	    "while you plug it in.\n"));

	begin();
	model.others = 1;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NOT_ONE);
	SMLM_CHECK(unit, says("2 boards found. Unplug all but one.\n"));
	SMLM_CHECK_EQ(unit, model.commands, 0);

	/* The count holds before each command, whatever came before. */
	begin();
	model.joined_at = 0;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NOT_ONE);
	SMLM_CHECK(unit, slot_untouched());
	begin();
	model.joined_at = 2;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NOT_ONE);
	SMLM_CHECK_EQ(unit, model.changes, 2);
	SMLM_CHECK(unit, says("2 boards found. Unplug all but one. What the "
	    "board holds is not known until it reports: run this again.\n"));

	begin();
	model.swapped = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_EXCHANGED);
	SMLM_CHECK(unit, says("The board was unplugged or restarted in "
	    "between. Nothing was written.\nIf the board is still in its "
	    "loader, unplug it and plug it in.\n"));
	SMLM_CHECK(unit, slot_untouched());

	begin();
	model.unsettled = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_UNLISTED);
	SMLM_CHECK_EQ(unit, model.commands, 0);
}

static void
test_foreign_board(smlm_unit_t *unit)
{
	begin();
	memset(model.identity, 0x5a, sizeof(model.identity));
	SMLM_CHECK_EQ(unit, load_image(), BOARD_FOREIGN);
	SMLM_CHECK(unit, says("This board does not run SMLMicro yet. Hold "
	    "BOOTSEL, plug it in, and drag the file for your board, such as "
	    "smlmicro-0.2-kb2040.uf2, onto the drive that appears.\n"));
	SMLM_CHECK(unit, slot_untouched() && !model.was_found);
	/* It ran, so it runs again. */
	SMLM_CHECK_EQ(unit, model.next_product, USB_PRODUCT_RUNNING);

	begin();
	memset(model.identity, SMLM_SLOT_ERASED_BYTE, sizeof(model.identity));
	model.device.product = model.next_product = USB_PRODUCT_LOADER;
	SMLM_CHECK_EQ(unit, stop(), BOARD_EMPTY_LOADER);
	SMLM_CHECK(unit, says("The board is in its loader and holds no "
	    "SMLMicro. Drag the file for your board, such as "
	    "smlmicro-0.2-kb2040.uf2, onto its drive, RPI-RP2.\n"));
	SMLM_CHECK(unit, slot_untouched());
	SMLM_CHECK_EQ(unit, model.next_product, USB_PRODUCT_LOADER);

	/* A device of the vendor's that is no RP2040 of ours: not a command. */
	begin();
	model.device.product = model.next_product = 0x0005;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_FOREIGN);
	SMLM_CHECK_EQ(unit, model.commands, 0);

	begin();
	model.unreadable = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_UNREAD);
	SMLM_CHECK(unit, says("The board could not be read. Nothing was "
	    "written.\npicotool said: ERROR: \\x1b[31mno\n"));
	SMLM_CHECK(unit, slot_untouched());
	SMLM_CHECK_EQ(unit, model.next_product, USB_PRODUCT_RUNNING);
}

static void
test_other_format(smlm_unit_t *unit)
{
	static const char other[] = "smlmicro 00000002 0.1 KB2040\n";

	begin();
	memcpy(model.identity, other, sizeof(other) - 1);
	SMLM_CHECK_EQ(unit, load_image(), BOARD_OTHER_FORMAT);
	SMLM_CHECK(unit, says("The board runs SMLMicro 0.1 and this smlm "
	    "builds for 0.2. Drag the file for your board, such as "
	    "smlmicro-0.2-kb2040.uf2, onto the board, or use smlm 0.1.\n"));
	SMLM_CHECK(unit, slot_untouched());
	SMLM_CHECK_EQ(unit, model.next_product, USB_PRODUCT_RUNNING);
}

static void
test_no_picotool(smlm_unit_t *unit)
{
	begin();
	model.version = NULL;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NO_PICOTOOL);
	SMLM_CHECK(unit, strstr(words, "picotool is missing. Get it with: ") ==
	    words);

	begin();
	model.version = "picotool v2.2.9 (Darwin)\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_OLD_PICOTOOL);
	SMLM_CHECK_EQ(unit, model.commands, 0);
}

static void
test_interrupted(smlm_unit_t *unit)
{
	begin();
	model.interrupt_at = 1300;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_INTERRUPTED);
	SMLM_CHECK(unit, says("Interrupted. Nothing was written.\n"));
	SMLM_CHECK(unit, slot_untouched());

	begin();
	model.interrupt_at = 3000;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_INTERRUPTED);
	SMLM_CHECK(unit, says("Interrupted. What the board holds is not known "
	    "until it reports: run this again.\n"));

	/* Whenever it comes, no command begins after it. */
	for (int64_t at = 1000; at < 4000; at += 50) {
		begin();
		model.interrupt_at = at;
		SMLM_CHECK(unit, load_image() == BOARD_INTERRUPTED ||
		    model.changes == LOAD_CHANGES);
		SMLM_CHECK(unit, !model.strayed);
		SMLM_CHECK(unit, model.changes > 0 ||
		    strncmp(words, "Interrupted. Nothing was written.\n",
		    34) == 0);
		SMLM_CHECK(unit, model.changes > 0 || !model.was_found ||
		    strstr(words, "\nIf the board is still in its loader, "
		    "unplug it and plug it in.\n") != NULL);
	}
}

/* ---- a project's program that runs ----------------------------------------- */

static project_need_t	stay_needs[] = {
	{ .line = 2, .kind_untrusted = "Pin.output", .field_untrusted = "led",
	    .asked_untrusted = "D7" },
	{ .line = 3, .kind_untrusted = "Pin.output", .field_untrusted = "lamp",
	    .asked_untrusted = "D8" },
};
static project_class_t	stay_classes[] = {
	{ .slots = 1, .name_untrusted = "main" },
	{ .slots = 2, .name_untrusted = "worker" },
};
static const project_t	stay_project = { .file_untrusted = "blink.toml",
	.needs = stay_needs, .need_count = 2, .classes = stay_classes,
	.class_count = 2 };

#define	STAY_RUNNING	"Running. led is D7, lamp is D8. It starts by itself "	\
	"whenever the board has power.\n"					\
	"Ctrl-C ends this command and leaves the program running.\n"

static bool
heard(const char *text)
{
	if (strcmp(model.heard, text) == 0)
		return (true);
	fprintf(stderr, "heard: %s", model.heard);
	return (false);
}

/* The person interrupts: nothing is sent, and the program stays as written. */
static void
test_left_running(smlm_unit_t *unit)
{
	char digest[DIGEST_TEXT];
	int commands;

	begin();
	SMLM_CHECK_EQ(unit, load_image(), BOARD_RUNS);
	commands = model.commands;

	begin();
	model.project = &stay_project;
	model.interrupt_at = 60000;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_LEFT);
	SMLM_CHECK(unit, says("\nThe program runs on. To stop it: smlm stop\n"));
	SMLM_CHECK(unit, heard(STAY_RUNNING));
	SMLM_CHECK_EQ(unit, model.changes, LOAD_CHANGES);
	SMLM_CHECK_EQ(unit, model.commands, commands);
	SMLM_CHECK_EQ(unit, start_decision(digest), STARTS_WHOLE);
	SMLM_CHECK(unit, !model.strayed);
}

/* A later report's faults are said once each, and the last ends the command. */
static void
test_stay_faults(smlm_unit_t *unit)
{
	begin();
	model.project = &stay_project;
	model.interrupt_at = 60000;
	model.says = "\n" IDENTITY "present @\napp running\n"
	    "process 00000000 00000000 live 00000000\n"
	    "process 00000001 00000001 live 00000001\n"
	    "faulted divide_by_zero 00000010\nend\n";
	model.later = "\n" IDENTITY "present @\napp running\n"
	    "process 00000000 00000000 live 00000000\n"
	    "process 00000001 00000001 stopped 00000001\n"
	    "faulted heap_limit 00000020\nend\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_LEFT);
	SMLM_CHECK(unit, heard(STAY_RUNNING
	    "The process worker stopped: it divided by zero (DivideByZero), at "
	    "code offset 16. It starts again; 1 so far.\n" NO_LINES
	    "The process worker stopped: it ran out of heap (HeapLimit), at "
	    "code offset 32.\n" NO_LINES));

	/* A fault heard while the process waits is not said again once it runs. */
	begin();
	model.project = &stay_project;
	model.interrupt_at = 60000;
	model.says = "\n" IDENTITY "present @\napp running\n"
	    "process 00000000 00000000 live 00000000\n"
	    "process 00000001 00000001 restarting 00000000\n"
	    "faulted divide_by_zero 00000010\nend\n";
	model.later = "\n" IDENTITY "present @\napp running\n"
	    "process 00000000 00000000 live 00000000\n"
	    "process 00000001 00000001 live 00000001\n"
	    "faulted divide_by_zero 00000010\nend\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_LEFT);
	SMLM_CHECK(unit, heard(STAY_RUNNING
	    "The process worker stopped: it divided by zero (DivideByZero), at "
	    "code offset 16. It starts again; 0 so far.\n" NO_LINES));

	begin();
	model.project = &stay_project;
	model.later = "\n" IDENTITY "present @\napp stopped\n"
	    "process 00000000 00000000 stopped 00000000\n"
	    "faulted divide_by_zero 00000010\nend\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_PROGRAM_ENDED);
	SMLM_CHECK(unit, heard(STAY_RUNNING));
	SMLM_CHECK(unit, says("The process main stopped: it divided by zero "
	    "(DivideByZero), at code offset 16.\n" NO_LINES
	    "The program stopped. The board is ready: fix the program and run "
	    "it again.\n"));

	begin();
	model.project = &stay_project;
	model.later = "\n" IDENTITY "present @\napp stopped\n"
	    "process 00000000 00000000 stopped 00000000\nreturned\nend\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_PROGRAM_ENDED);
	SMLM_CHECK(unit, says("The program came to its end. The board is "
	    "ready.\n"));
}

/* A board that goes away ends the command with a line, and with no command. */
static void
test_unplugged(smlm_unit_t *unit)
{
	begin();
	model.project = &stay_project;
	model.gone_at = 60000;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_UNPLUGGED);
	SMLM_CHECK(unit, says("The board was unplugged. The program starts again "
	    "when the board has power.\n"));
	SMLM_CHECK_EQ(unit, model.changes, LOAD_CHANGES);

	begin();
	model.project = &stay_project;
	model.gone_at = 60000;
	model.falls_back = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_FELL_BACK);
	SMLM_CHECK(unit, says("The board went into its loader. If nobody pressed "
	    "a button, SMLMicro itself failed: please report it. Run this "
	    "again.\n"));
	SMLM_CHECK_EQ(unit, model.changes, LOAD_CHANGES);

	/* An interrupt that finds no board does not say that the program runs. */
	begin();
	model.project = &stay_project;
	model.gone_at = 60000;
	model.interrupt_at = 60050;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_UNPLUGGED);

	/* Nobody reads the words any more: the command ends, not the program. */
	begin();
	model.project = &stay_project;
	model.unread_at = 60000;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_LEFT);
	SMLM_CHECK_EQ(unit, model.changes, LOAD_CHANGES);
}

#define	STAY_FAULT	"\n" IDENTITY "present @\napp running\n"		\
	"process 00000000 00000000 stopped 00000000\n"			\
	"faulted divide_by_zero 00000010\nend\n"
#define	STAY_FAULTED	"The process main stopped: it divided by zero "		\
	"(DivideByZero), at code offset 16.\n" NO_LINES

/*
 * A reset is no end: the board is heard again, and the same fault is a new one.
 * What comes back may also be another board.
 */
static void
test_reset(smlm_unit_t *unit)
{
	begin();
	model.project = &stay_project;
	model.says = STAY_FAULT;
	model.gone_at = 60000;
	model.is_reset = true;
	model.interrupt_at = 90000;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_LEFT);
	SMLM_CHECK_EQ(unit, model.openings, 3);
	SMLM_CHECK(unit, heard(STAY_RUNNING STAY_FAULTED STAY_FAULTED));

	begin();
	model.project = &stay_project;
	model.later = "\nsmlmicro 00000002 0.3 KB2040\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_OTHER_FORMAT);
	SMLM_CHECK_EQ(unit, model.changes, LOAD_CHANGES);

	begin();
	model.project = &stay_project;
	model.later = "\n" IDENTITY "none\nend\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NO_PROGRAM);
}

/*
 * A report that is garbled, cut or of nothing is not believed; the console is
 * opened anew, and the firmware's next report counts.
 */
static void
test_garbled_report(smlm_unit_t *unit)
{
	static const char *const garbled[] = {
		"", "app running\nend\n",
		IDENTITY "present @\napp running\n",
		IDENTITY "present @\napp runn\x1b[2Jing\nend\n",
		IDENTITY "app running\nend\n",
		IDENTITY "present 00\napp running\nend\n",
	};

	for (size_t i = 0; i < sizeof(garbled) / sizeof(garbled[0]); i++) {
		begin();
		model.first_says = garbled[i];
		SMLM_CHECK_EQ(unit, load_image(), BOARD_RUNS);
		SMLM_CHECK_EQ(unit, model.openings, 2);

		begin();
		model.says = garbled[i];
		SMLM_CHECK_EQ(unit, load_image(), BOARD_SILENT);
		SMLM_CHECK(unit, says("The board was written and restarted, "
		    "and has not reported. What the board holds is not known "
		    "until it reports: run this again.\n"));
	}
}

/* Each thing that a whole report can say of the program written. */
static void
test_reports(smlm_unit_t *unit)
{
	static const struct {
		const char	*report;
		board_end_t	 end;
		const char	*words;
	} cases[] = {
		{ IDENTITY "none\nend\n", BOARD_NO_PROGRAM,
		    "The board has no program. Run it again.\n" },
		{ IDENTITY "foreign\nend\n", BOARD_UNREADABLE_SLOT,
		    "The board holds no program that this SMLMicro can read. "
		    "Run it again.\n" },
		{ IDENTITY "present @\ndamaged\nend\n", BOARD_DAMAGED,
		    "The program on the board is damaged. Run it again.\n" },
		{ IDENTITY "present 00000000000000000000000000000000"
		    "00000000000000000000000000000000\napp running\nend\n",
		    BOARD_OTHER_PROGRAM,
		    "The board holds another program than the one written. "
		    "Run it again.\n" },
		{ IDENTITY "present @\nrefused device_absent\nneed 00000001\n"
		    "name D\\2\nname D3\nend\n", BOARD_REFUSED,
		    "The board refused the program: device_absent, need 1. "
		    "It has: D\\\\2 D3\nThe board runs no program until this "
		    "is put right.\n" },
		{ IDENTITY "present @\napp admitted\nend\n",
		    BOARD_NOT_STARTED,
		    "The board holds the program and has not said that it "
		    "runs.\n" },
		{ IDENTITY "present @\napp escalated\n"
		    "process 00000000 00000001 stopped 00000004\n"
		    "faulted Div 0000001c\nend\n", BOARD_PROGRAM_ENDED,
		    "The process 0 stopped: it ended by the fault Div, at "
		    "code offset 28.\n" NO_LINES
		    "The program stopped. The board is ready: fix the program "
		    "and run it again.\n" },
		{ "smlmicro 00000002 0.3 KB2040\n", BOARD_OTHER_FORMAT,
		    "The board runs SMLMicro 0.3 and this smlm builds for 0.2. "
		    "Drag the file for your board, such as "
		    "smlmicro-0.2-kb2040.uf2, onto the board, or use smlm "
		    "0.3.\n" },
	};

	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		begin();
		model.says = cases[i].report;
		SMLM_CHECK_EQ(unit, load_image(), cases[i].end);
		SMLM_CHECK(unit, says(cases[i].words));
	}

	/* An admitted program that then runs. */
	begin();
	model.says = IDENTITY "present @\napp admitted\nend\n"
	    IDENTITY "present @\napp running\nend\n";
	SMLM_CHECK_EQ(unit, load_image(), BOARD_RUNS);

	begin();
	model.says = IDENTITY "present 00000000000000000000000000000000"
	    "00000000000000000000000000000000\napp running\nend\n";
	SMLM_CHECK_EQ(unit, stop(), BOARD_STILL_HOLDS);
	SMLM_CHECK(unit, says("The board still holds a program. The program "
	    "may still start at power on. Run smlm stop again.\n"));
}

static void
test_back_in_loader(smlm_unit_t *unit)
{
	begin();
	model.never_starts = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_BACK_IN_LOADER);
	SMLM_CHECK(unit, says("The board went back to its loader instead of "
	    "starting. If no button was held, SMLMicro itself failed: please "
	    "report it.\n"));
	begin();
	model.never_starts = true;
	SMLM_CHECK_EQ(unit, stop(), BOARD_BACK_IN_LOADER);
	SMLM_CHECK(unit, strstr(words, "report it.\nThe program may still "
	    "start at power on. Run smlm stop again.\n") != NULL);
	begin();
	model.says = "smlmicro 00000002 0.3 KB2040\n";
	SMLM_CHECK_EQ(unit, stop(), BOARD_OTHER_FORMAT);
	SMLM_CHECK(unit, strstr(words, "use smlm 0.3.\nThe program may still "
	    "start at power on. Run smlm stop again.\n") != NULL);

	begin();
	model.no_console = true;
	SMLM_CHECK_EQ(unit, load_image(), BOARD_NO_CONSOLE);
}

/* The board's own text goes through the escaping funnel. */
static void
test_found_words(smlm_unit_t *unit)
{
	smlm_slot_identity_t identity = { .format = 1 };
	FILE *const f = tmpfile();

	SMLM_CHECK(unit, f != NULL);
	strcpy(identity.board.untrusted, "KB\\2040");
	strcpy(identity.version.untrusted, "0.1\x1b");
	board_say_found(f, &identity, false);
	rewind(f);
	memset(words, 0, sizeof(words));
	(void)fread(words, 1, sizeof(words) - 1, f);
	fclose(f);
	SMLM_CHECK(unit, says("Found a KB\\\\2040 running SMLMicro "
	    "0.1\\x1b.\n"));
}

/* Every command that changes a board lies in the slot, or is not made. */
static void
test_command_ranges(smlm_unit_t *unit)
{
	static const picotool_act_t writes[] = { PICOTOOL_WRITE_IMAGE,
	    PICOTOOL_WRITE_HEADER };
	const usb_device_t device = { .bus = 2, .address = 5 };
	picotool_command_t c;
	char path[PICOTOOL_TEXT];

	SMLM_CHECK(unit, picotool_command(&c, PICOTOOL_ERASE_HEADER, &device,
	    NULL, 0));
	SMLM_CHECK(unit, c.count == 9);
	SMLM_CHECK(unit, strcmp(c.argv[1], "erase") == 0 &&
	    strcmp(c.argv[2], "-r") == 0 &&
	    strcmp(c.argv[3], "0x10100000") == 0 &&
	    strcmp(c.argv[4], "0x10101000") == 0 && c.argv[9] == NULL);
	SMLM_CHECK(unit, picotool_command(&c, PICOTOOL_WRITE_IMAGE, &device,
	    "/x", SMLM_SLOT_RP2040_CAPACITY));
	SMLM_CHECK(unit, strcmp(after(c.argv, "-o"), "0x10101000") == 0);

	SMLM_CHECK(unit, !picotool_command(&c, PICOTOOL_WRITE_IMAGE, &device,
	    "/x", SMLM_SLOT_RP2040_CAPACITY + 1));
	SMLM_CHECK(unit, !picotool_command(&c, PICOTOOL_WRITE_HEADER, &device,
	    "/x", ERASE_BYTES + 1));
	memset(path, 'x', sizeof(path) - 1);
	path[sizeof(path) - 1] = '\0';
	for (size_t i = 0; i < 2; i++) {
		SMLM_CHECK(unit, !picotool_command(&c, writes[i], &device,
		    "/x", 0));
		SMLM_CHECK(unit, !picotool_command(&c, writes[i], &device,
		    "/x", SIZE_MAX));
		SMLM_CHECK(unit, !picotool_command(&c, writes[i], &device,
		    path, 1));
	}
}

static const smlm_unit_case_t	cases[] = {
	SMLM_UNIT_CASE(test_load),
	SMLM_UNIT_CASE(test_load_from_loader),
	SMLM_UNIT_CASE(test_stop),
	SMLM_UNIT_CASE(test_cut_writes),
	SMLM_UNIT_CASE(test_cut_stop),
	SMLM_UNIT_CASE(test_hung_request),
	SMLM_UNIT_CASE(test_board_count),
	SMLM_UNIT_CASE(test_foreign_board),
	SMLM_UNIT_CASE(test_other_format),
	SMLM_UNIT_CASE(test_no_picotool),
	SMLM_UNIT_CASE(test_interrupted),
	SMLM_UNIT_CASE(test_left_running),
	SMLM_UNIT_CASE(test_stay_faults),
	SMLM_UNIT_CASE(test_unplugged),
	SMLM_UNIT_CASE(test_reset),
	SMLM_UNIT_CASE(test_garbled_report),
	SMLM_UNIT_CASE(test_reports),
	SMLM_UNIT_CASE(test_back_in_loader),
	SMLM_UNIT_CASE(test_found_words),
	SMLM_UNIT_CASE(test_command_ranges),
};

int
main(int argc, char **argv)
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
