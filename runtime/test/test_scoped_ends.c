/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The ends of a holder inside scoped calls: a program written by hand asks
 * the driver of its first device what to do next, so that a test decides
 * where it stands when it ends, in callbacks inside callbacks, in a region or
 * in a build among them.  The executions that the model of the devices
 * exports are replayed, with a part of one bus for each of two apps and
 * native code on it too, the bus being that of the ports over hardware that
 * the test plays; and one life of a program is ended at each of its steps, by
 * a fault of its own, by its host's stop and by a host that gives up the
 * engine.
 *
 * A frame is a fill where a trace is replayed.  In the life it is a
 * take_prefix, whose callback returns the count that a fault of the closing
 * instruction needs.
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "assembly.h"
#include "bus.h"
#include "container_samples.h"
#include "defs.h"
#include "engine.h"
#include "object.h"
#include "peers.h"
#include "sample_devices.h"
#include "smlm_device_traces.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlm_sched.h"
#include "smlmicro.h"
#include "unit.h"

#define	COUNT(a)	((uint32_t)(sizeof(a) / sizeof((a)[0])))
#define	GRANT		5000u
/* More than any program here begins again. */
#define	RESTARTS	8u
/* Longer than the wait of any restart here. */
#define	SECOND_US	1000000u

/* ------------------------------------------------------------- program */

/* What a program is told to do next. */
typedef enum {
	WAIT,		/* ask again */
	FRAME,		/* a frame's scope of the first device */
	REPLY,		/* a reply's */
	OTHER_FRAME,	/* a frame's scope of the second device */
	FILL,		/* a fill of the first device */
	OTHER_FILL,	/* and of the second */
	RETURN,		/* from the function that asks, with the value beside */
	END,		/* fault */
	ENTER,		/* a region */
	LEAVE,
	BUILD,		/* begin one of a byte in the region */
	SEAL,		/* and finish it */
	KEEP,		/* a box in the region alone names a new object */
	COLLECT,	/* fill the heap over and over */
	READ,		/* the byte of the kept object */
	STEPS
} step_t;

/* The operations of the bus: the question, and the scopes of a frame, whose
   callback returns how many of the lent bytes it used, of a reply, and of a fill,
   whose callback returns zero for one that is sent. */
enum { NEXT = BUS_ALL, OPEN_FRAME = BUS_PREFIX, OPEN_REPLY = BUS_TAKE,
	OPEN_FILL = BUS_FILL };

/* The shapes: the callback's closure, and a box of one reference. */
enum { CALLBACK = SMLM_IMAGE_BUILTIN_SHAPES, BOX };

/*
 * The slots of a frame: what a question is told and answered; the view of a
 * byte; the box; the reference to the loan, which a callback finds in TOLD and
 * holds here over its collections; and the scoped call, last, since the
 * callback's frame begins inside it.  The filling of the heap borrows the slots
 * of the view and of the call.
 */
enum { WORD, TOLD, VALUE, OWNER, OFFSET, BITS, KEPT, LOAN, SCOPE,
	LAST_SLOT = SCOPE + 4 };
enum { LEFT = OFFSET, ONE = BITS, DROPPED = SCOPE };

/* What the live object of a collection holds. */
#define	MARK_BYTE	0x5Au

/*
 * More of the shortest object than the heap has room for, several times over,
 * and the scratch that a life fills to its last byte: two loans, a box and
 * the sealed byte with its header and length.
 */
#define	DROPS		40u
#define	HEAP		128u
#define	STACK		512u
#define	SCRATCH		36u

/* The heap is collected where the closure finds no room in it. */
static void
make_closure(smlm_asm_t *p, uint32_t slot)
{
	smlm_op_reserve(p, SMLM_IMAGE_OBJECT_HEADER_WORDS + 1);
	smlm_op_alloc(p, slot, 0, CALLBACK);
}

static void
scoped_call(smlm_asm_t *p, uint32_t word, uint32_t operation, smlm_label_t next)
{
	smlm_op_li(p, WORD, word);
	make_closure(p, SCOPE + 1);
	for (uint32_t i = 2; i < 5; i++)
		smlm_op_li(p, SCOPE + i, 0);
	smlm_op_open(p, SCOPE, WORD, 0, operation);
	smlm_op_callc(p, SCOPE);
	smlm_op_close(p, SCOPE, 0, operation);
	smlm_op_mov(p, TOLD, SCOPE);
	smlm_op_jmp(p, next);
}

/* Leaves a new object of one byte that a box in the scratch alone names. */
static void
keep(smlm_asm_t *p)
{
	smlm_op_li(p, OWNER, 8);
	smlm_op_build(p, OWNER, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	smlm_op_li(p, OWNER, MARK_BYTE);
	smlm_op_put(p, OWNER, 7);
	smlm_op_seal(p, OWNER);
	smlm_op_allocr(p, KEPT, OWNER, BOX);
	smlm_op_li(p, OWNER, 0);
}

static void
collect(smlm_asm_t *p)
{
	const smlm_label_t more = smlm_asm_label(p);

	smlm_op_li(p, LEFT, DROPS);
	smlm_op_li(p, ONE, 1);
	smlm_asm_place(p, more);
	make_closure(p, DROPPED);
	smlm_op_sub(p, LEFT, ONE);
	smlm_op_jnz(p, LEFT, more);
}

static void
read_kept(smlm_asm_t *p)
{
	smlm_op_ldf(p, OWNER, KEPT, BOX, 0);
	smlm_op_li(p, OFFSET, 0);
	smlm_op_li(p, BITS, 8);
	smlm_op_ldw(p, TOLD, OWNER, 8, 0);
}

/*
 * The one function, which the process enters and which is the callback of each
 * of its scoped calls: it asks for the next step, with what came of the one
 * before in the question's first argument, and carries it out.
 */
static void
asks(smlm_asm_t *p)
{
	const smlm_label_t idle = smlm_asm_label(p), next = smlm_asm_label(p);
	smlm_label_t at[STEPS];

	for (step_t s = FRAME; s < STEPS; s++)
		at[s] = smlm_asm_label(p);
	smlm_op_mov(p, LOAN, TOLD);
	smlm_asm_place(p, idle);
	smlm_op_li(p, TOLD, 0);
	smlm_asm_place(p, next);
	smlm_op_li(p, WORD, 0);
	smlm_op_device(p, TOLD, WORD, 0, NEXT);
	for (step_t s = FRAME; s < STEPS; s++)
		smlm_op_jeqi(p, TOLD, s, at[s]);
	smlm_op_jmp(p, idle);

	smlm_asm_place(p, at[FRAME]);
	scoped_call(p, 0, OPEN_FRAME, next);
	smlm_asm_place(p, at[REPLY]);
	scoped_call(p, 0, OPEN_REPLY, next);
	smlm_asm_place(p, at[OTHER_FRAME]);
	scoped_call(p, 1, OPEN_FRAME, next);
	smlm_asm_place(p, at[FILL]);
	scoped_call(p, 0, OPEN_FILL, next);
	smlm_asm_place(p, at[OTHER_FILL]);
	scoped_call(p, 1, OPEN_FILL, next);
	smlm_asm_place(p, at[RETURN]);
	smlm_op_ret(p, VALUE, 1);
	smlm_asm_place(p, at[END]);
	smlm_op_fault(p, SMLM_ISA_FAULT_OVERFLOW);
	smlm_asm_place(p, at[ENTER]);
	smlm_op_li(p, OWNER, SCRATCH);
	smlm_op_enter(p, OWNER);
	smlm_op_jmp(p, idle);
	smlm_asm_place(p, at[LEAVE]);
	smlm_op_leave(p);
	smlm_op_jmp(p, idle);
	smlm_asm_place(p, at[BUILD]);
	smlm_op_li(p, OWNER, 8);
	smlm_op_buildr(p, OWNER, SMLM_IMAGE_BUILTIN_SHAPE_BYTE_STRING);
	smlm_op_jmp(p, idle);
	smlm_asm_place(p, at[SEAL]);
	smlm_op_put(p, OWNER, 7);
	smlm_op_seal(p, OWNER);
	smlm_op_jmp(p, idle);
	smlm_asm_place(p, at[KEEP]);
	keep(p);
	smlm_op_jmp(p, idle);
	smlm_asm_place(p, at[COLLECT]);
	collect(p);
	smlm_op_jmp(p, idle);
	smlm_asm_place(p, at[READ]);
	read_kept(p);
	smlm_op_jmp(p, next);
}

static uint32_t
field(smlm_image_word_field_t name, uint32_t value)
{
	smlm_image_word_field_info_t info = { .shift = 0 };

	(void)smlm_image_word_field_lookup(name, &info);
	return (value << info.shift);
}

static void
put_words(uint8_t *at, const uint32_t *words, uint32_t count)
{
	for (uint32_t i = 0; i < 4 * count; i++)
		at[i] = (uint8_t)(words[i / 4] >> 8 * (i % 4));
}

/*
 * The image of one process, which holds a second device where stream says so
 * and begins again after its end.
 */
static size_t
image_of(bool stream, uint8_t out[SMLM_SAMPLE_MAX])
{
	static const smlm_sample_need_t needs[] = {
		{ .kind = BUS_BYTES, .field = "a" },
		{ .kind = BUS_BYTES, .field = "b" } };
	const uint32_t function = field(SMLM_IMAGE_WORD_FIELD_LAST_SLOT,
	    LAST_SLOT);
	const smlm_class_t class = { .entry = 0, .stack_bytes = STACK,
	    .heap_space_bytes = HEAP, .scratch_bytes = SCRATCH,
	    SMLM_STARTS(1), .needs = stream ? 2 : 1 };
	uint8_t table[sizeof(function)];
	/* Their count, the function's closure, the box and its references. */
	const uint32_t shapes[] = { 2,
	    field(SMLM_IMAGE_WORD_FIELD_KIND, SMLM_IMAGE_SHAPE_KIND_CLOSURE),
	    field(SMLM_IMAGE_WORD_FIELD_LINK, 0),
	    field(SMLM_IMAGE_WORD_FIELD_KIND, SMLM_IMAGE_SHAPE_KIND_CONSTRUCTOR),
	    field(SMLM_IMAGE_WORD_FIELD_SLOTS, 1), 1 };
	uint8_t section[sizeof(shapes)];
	smlm_asm_t code = { .size = 0 };

	asks(&code);
	put_words(table, &function, 1);
	put_words(section, shapes, COUNT(shapes));
	return (smlm_sample_lending_app(code.bytes, smlm_asm_finish(&code),
	    table, sizeof(table), &class, 1, NULL, 0, needs, RESTARTS,
	    section, sizeof(section), out));
}

/* ------------------------------------------------------------- drivers */

/* The devices, the apps and the clients of the bus, by the model's numbers. */
enum { FIRST = 1, SECOND = 2, NATIVE = 3, STREAM = 4, NUMBERS };

/* What a driver has lent. */
typedef enum { NOTHING, A_FRAME, A_REPLY } lent_t;

typedef struct {
	uint32_t	number;
	lent_t		lent;
	uint32_t	closed;		/* times */
	uint32_t	taken;		/* by the last close */
	uint32_t	resets;
} driver_t;

static driver_t drivers[NUMBERS];

/* What a program is told, its slot's next step; VALUE's word is *value. */
typedef step_t	script_t(uint32_t slot, uint32_t *value);

static script_t *script;
static smlm_unit_t *judge;

/* A check in a driver's function or a script, which goes on where it fails. */
#define	EXPECT(cond) do {						\
	if (!(cond))							\
		smlm_unit_fail(judge, __FILE__, __LINE__, #cond);	\
} while (0)

static uint32_t told[STREAM];	/* an app -> what its last step should tell */
static uint32_t crossings;	/* of the engine to any driver */
static uint32_t asked;

/* The bytes that a driver lends, and the stream's room. */
static const uint8_t bytes[] = { 1, 2, 3, 4, 5 };
static uint8_t stream_room[sizeof(bytes)];

/* The trace that is replayed, or NULL, and the line that comes next. */
static const smlm_device_trace_t *trace;
static uint32_t line;

/* The next line, which says that action was about subject: its value. */
static uint32_t
expect(smlm_device_action_t action, uint32_t subject)
{
	if (line == trace->count || trace->lines[line].action != action ||
	    trace->lines[line].subject != subject) {
		smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
		return (0);
	}
	return (trace->lines[line++].value);
}

/*
 * The bus that a trace has: its clients, whose numbers are one more than
 * their places; the time, which moves with each acceptance, so that no two
 * deadlines are the same; the time that an expiry of each client was due; and
 * what the hardware and native code are asked and told.
 */
enum { CLIENTS = 3, BOUND = 1000 };

static smlm_bus_client_t clients[CLIENTS];
static smlm_bus_t bus;
static uint8_t spans[CLIENTS][sizeof(bytes)];
static smlm_ready_t flags[CLIENTS];
static uint64_t bus_time, due[CLIENTS], bus_alarm;
static uint32_t at_work;	/* the client whose operation is to report, or 0 */
static bool aborted;
static bool native_told;

static smlm_bus_client_t *
client_of(uint32_t number)
{
	return (&clients[number - 1]);
}

/* The hardware is started only once its last report has come. */
static void
start_transfer(smlm_bus_t *b SMLM_UNUSED, const smlm_bus_client_t *client)
{
	EXPECT(at_work == 0);
	at_work = client->part;
	aborted = false;
}

static void
abort_transfer(smlm_bus_t *b SMLM_UNUSED)
{
	EXPECT(at_work != 0 && !aborted);
	aborted = true;
}

static void
bus_alarms(smlm_bus_t *b SMLM_UNUSED, uint64_t at)
{
	bus_alarm = at;
}

/* The test calls the bus from one context alone. */
static uint32_t
lock(smlm_bus_t *b SMLM_UNUSED)
{
	return (0);
}

static void
unlock(smlm_bus_t *b SMLM_UNUSED, uint32_t before SMLM_UNUSED)
{
}

static void
tell_native(smlm_bus_client_t *client, uint32_t answer SMLM_UNUSED)
{
	EXPECT(client == client_of(NATIVE));
	native_told = true;
}

static void
bus_open(void)
{
	static const smlm_bus_driver_t driver = { .start = start_transfer,
	    .abort = abort_transfer, .alarm = bus_alarms,
	    .lock = lock, .unlock = unlock };

	for (uint32_t c = FIRST; c <= CLIENTS; c++)
		*client_of(c) = (smlm_bus_client_t){ .bus = &bus,
		    .bytes = spans[c - 1], .ready = &flags[c - 1],
		    .told = c == NATIVE ? tell_native : NULL,
		    .size = sizeof(bytes), .part = c };
	bus = (smlm_bus_t){ .driver = &driver, .clients = clients,
	    .client_count = CLIENTS, .turn_bound = BOUND,
	    .answer_bound = BOUND };
	memset(flags, 0, sizeof(flags));
	bus_time = at_work = 0;
	bus_alarm = SMLM_NEVER;
	native_told = false;
}

/* What the bus answers where the model's device answers so. */
static uint32_t
bus_answer(uint32_t answer)
{
	switch (answer) {
	case SMLM_DEVICE_ROOM:
	case SMLM_DEVICE_REPLY:
		return (SMLM_BUS_LENT);
	case SMLM_DEVICE_TIMEOUT:
		return (SMLM_BUS_TIMEOUT);
	case SMLM_DEVICE_EMPTY:
		return (SMLM_BUS_EMPTY);
	case SMLM_DEVICE_BUSY:
	default:
		return (SMLM_BUS_BUSY);
	}
}

/* The opening of a device of the bus, which answers what the trace says. */
static void
open_on_bus(uint32_t device, lent_t what, uint32_t answer, smlm_lent_t *lent)
{
	smlm_bus_client_t *c = client_of(device);

	*lent = (smlm_lent_t){ .length = 0 };
	EXPECT((what == A_FRAME ? smlm_bus_lend_room(c, sizeof(bytes), lent) :
	    smlm_bus_lend_reply(c, lent)) == bus_answer(answer));
}

static uint32_t
slot_of(uint32_t device)
{
	return (device == STREAM ? FIRST : device);
}

/* The scopes that the process in slot has open, as the drivers have it. */
static uint32_t
open_in(uint32_t slot)
{
	uint32_t n = 0;

	for (uint32_t d = FIRST; d < NUMBERS; d++)
		n += drivers[d].lent != NOTHING && slot_of(d) == slot;
	return (n);
}

static uint64_t
next(void *state, uint32_t outcome, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED)
{
	const driver_t *d = state;
	uint32_t value = 0;
	step_t step;

	crossings++;
	asked++;
	EXPECT(outcome == told[d->number]);
	told[d->number] = 0;
	step = script(d->number, &value);
	return ((uint64_t)value << 32 | step);
}

/* A span is lent whole or not at all, and none beside another. */
static uint64_t
lend(driver_t *d, lent_t what, smlm_device_action_t action, smlm_lent_t *lent)
{
	const uint32_t answer = trace == NULL ? SMLM_DEVICE_ROOM :
	    expect(action, d->number);

	crossings++;
	*lent = (smlm_lent_t){ .bytes = bytes, .room = stream_room,
	    .length = sizeof(bytes) };
	if (trace != NULL && d->number != STREAM)
		open_on_bus(d->number, what, answer, lent);
	if (answer > SMLM_DEVICE_REPLY) {
		told[slot_of(d->number)] = answer;
		return (answer);
	}
	EXPECT(d->lent == NOTHING);
	EXPECT(lent->length == sizeof(bytes));
	d->lent = what;
	return (0);
}

static uint64_t
open_frame(void *state, uint32_t first SMLM_UNUSED, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED, smlm_lent_t *lent)
{
	return (lend(state, A_FRAME, SMLM_DEVICE_OPENFILL, lent));
}

static uint64_t
open_reply(void *state, uint32_t first SMLM_UNUSED, uint32_t second SMLM_UNUSED,
    uint32_t third SMLM_UNUSED, smlm_lent_t *lent)
{
	return (lend(state, A_REPLY, SMLM_DEVICE_OPENTAKE, lent));
}

static void
take_back(driver_t *d, lent_t what, uint32_t taken)
{
	crossings++;
	EXPECT(d->lent == what);
	d->lent = NOTHING;
	d->closed++;
	d->taken = taken;
}

static void
close_frame(void *state, uint32_t used)
{
	take_back(state, A_FRAME, used);
}

/* The callback of a fill has written nothing, and an empty frame is sent. */
static void
close_fill(void *state, uint32_t written)
{
	driver_t *d = state;

	take_back(d, A_FRAME, written);
	EXPECT(written == 0);
	EXPECT(expect(SMLM_DEVICE_CLOSEFILL, d->number) != 0);
	if (d->number != STREAM)
		smlm_bus_accept(client_of(d->number), written, bus_time++);
}

static void
discard_fill(void *state)
{
	driver_t *d = state;

	take_back(d, A_FRAME, 0);
	EXPECT(expect(SMLM_DEVICE_CLOSEFILL, d->number) == 0);
	if (d->number != STREAM)
		smlm_bus_discard(client_of(d->number));
}

static void
close_reply(void *state, uint32_t taken)
{
	driver_t *d = state;

	take_back(d, A_REPLY, taken);
	EXPECT(taken == sizeof(bytes));
	if (trace == NULL)
		return;
	(void)expect(SMLM_DEVICE_CLOSETAKE, d->number);
	smlm_bus_taken(client_of(d->number), taken);
}

static void
reset(void *state)
{
	driver_t *d = state;

	crossings++;
	d->resets++;
	d->lent = NOTHING;
	told[slot_of(d->number)] = 0;
	if (trace == NULL)
		return;
	(void)expect(SMLM_DEVICE_RESET, d->number);
	if (d->number != STREAM)
		smlm_bus_reset(client_of(d->number));
}

static void
configure(void *state SMLM_UNUSED, const int64_t values[] SMLM_UNUSED,
    const uint8_t strings[] SMLM_UNUSED, uint32_t end SMLM_UNUSED)
{
}

/* The operations of the bus that no program here names are the same again. */
static smlm_device_call_t *const calls[BUS_OPERATIONS] = { [NEXT] = next,
	[BUS_READ] = next, [BUS_POKE] = next };
static const smlm_scope_t scopes[BUS_OPERATIONS] = {
	[OPEN_FRAME] = { .open = open_frame, .close = close_frame },
	[OPEN_REPLY] = { .open = open_reply, .close = close_reply },
	[OPEN_FILL] = { open_frame, close_fill, discard_fill } };

#define	DEVICE(at, printed)						\
	{ .kind = &sample_kinds[BUS], .name = (printed), .calls = calls,	\
	    .scopes = scopes, .configure = configure, .reset = reset,	\
	    .state = &drivers[(at)], .ends = sample_ends, .end_count = 1,	\
	    .admits = bus_admits, .place_bytes = sizeof(driver_t)

/* The bus's entry, with a place for each of its parts, and the stream's. */
enum { THE_BUS, THE_STREAM };

static const smlm_device_t devices[] = {
	[THE_BUS] = DEVICE(FIRST, "D1"), .places = 2, .unit = THE_BUS },
	[THE_STREAM] = DEVICE(STREAM, "D3"), .places = 1, .unit = THE_STREAM } };
static const uint16_t pins[] = { 0, 1 };
static const smlm_unit_t units[] = {
	[THE_BUS] = { .pins = &pins[0], .pin_count = 1 },
	[THE_STREAM] = { .pins = &pins[1], .pin_count = 1 } };
static const smlm_board_t board = { .devices = devices, .units = units,
	.device_count = COUNT(devices), .unit_count = COUNT(units),
	.pin_count = COUNT(pins) };

/* ---------------------------------------------------------------- host */

static uint64_t the_clock;

static uint64_t
now(void *ctx SMLM_UNUSED)
{
	return (the_clock);
}

static void
alarm(void *ctx SMLM_UNUSED, uint64_t at SMLM_UNUSED)
{
}

/*
 * An engine of one app or two, each of the one image, and the storage that it
 * lies in, which a later one may have.
 */
typedef struct {
	smlm_engine_t	*e;
	smlm_arena_t	 arena;
	uint8_t		 image[SMLM_SAMPLE_MAX];
	size_t		 size;
	uint32_t	 apps;
	bool		 stream;
} host_t;

/* Starts an engine in the host's storage as an earlier one left it. */
static void
begin(host_t *h)
{
	static const smlm_port_t port = { .now = now, .alarm = alarm,
	    .tick_hz = SECOND_US };
	/* Each app has a part of its own at the bus. */
	static const int64_t second_part[] = { 9, -1 };
	const smlm_config_t cfg = { .apps = 2, .normal_bytes = 1u << 15,
	    .kinds = sample_kinds, .kind_count = SAMPLE_KINDS, .board = &board };
	smlm_binding_t bindings[] = { BIND_BUS("a", 0, THE_BUS),
	    BIND_BUS("b", 0, THE_STREAM) };

	if (h->arena.base == NULL) {
		h->arena.memory_class = SMLM_MEMORY_NORMAL;
		SMLM_CHECK_EQ(judge, smlm_size_arenas(&h->arena, 1, &cfg),
		    SMLM_OK);
		h->arena.base = smlm_unit_alloc(h->arena.bytes);
	}
	the_clock = 0;
	SMLM_CHECK_EQ(judge, smlm_init(&h->e, &h->arena, 1, &cfg, &port),
	    SMLM_OK);
	for (uint32_t app = 0; app < h->apps; app++) {
		if (app == 1)
			bindings[0].parameters = second_part;
		SMLM_CHECK_EQ(judge, smlm_load(h->e, &(smlm_image_t){
		    .bytes = h->image, .size = h->size },
		    &(smlm_policy_t){ .bindings = bindings,
		    .binding_count = h->stream ? 2 : 1 }, NULL), SMLM_OK);
	}
	SMLM_CHECK_EQ(judge, smlm_start(h->e), SMLM_OK);
}

/* Opens a host whose programs follow by, with drivers not yet called. */
static void
host_open(smlm_unit_t *unit, host_t *h, uint32_t apps, bool stream,
    script_t *by)
{
	judge = unit;
	script = by;
	crossings = asked = 0;
	for (uint32_t d = 0; d < NUMBERS; d++)
		drivers[d] = (driver_t){ .number = d };
	memset(told, 0, sizeof(told));
	*h = (host_t){ .apps = apps, .stream = stream };
	h->size = image_of(stream, h->image);
	SMLM_CHECK(unit, h->size != 0);
	begin(h);
}

static const smlm_process_slot_t *
process_slot(const host_t *h)
{
	return (smlm_engine_peers(h->e, 0)->slots);
}

/* ------------------------------------------------ the model's executions */

/* Whether the process that a slot has next is one that begins again. */
static bool restarts[STREAM];

/* The step of slot's program that the next line asks for, if it is one. */
static step_t
follow(uint32_t slot, uint32_t *value)
{
	const smlm_device_line_t *l;

	if (restarts[slot]) {
		(void)expect(SMLM_DEVICE_RESTART, slot);
		restarts[slot] = false;
	}
	if (line == trace->count)
		return (WAIT);
	l = &trace->lines[line];
	switch (l->action) {
	case SMLM_DEVICE_OPENFILL:
		if (slot_of(l->subject) != slot)
			return (WAIT);
		return (l->subject == STREAM ? OTHER_FILL : FILL);
	case SMLM_DEVICE_OPENTAKE:
		return (l->subject == slot ? REPLY : WAIT);
	case SMLM_DEVICE_CLOSEFILL:
	case SMLM_DEVICE_CLOSETAKE:
		if (slot_of(l->subject) != slot)
			return (WAIT);
		*value = l->value == 0;
		return (RETURN);
	case SMLM_DEVICE_END:
		if (l->subject != slot)
			return (WAIT);
		EXPECT(open_in(slot) == expect(SMLM_DEVICE_END, slot));
		restarts[slot] = true;
		return (END);
	case SMLM_DEVICE_RESET:
		/* No process runs while one is owed. */
		smlm_unit_fail(judge, __FILE__, __LINE__, trace->name);
		return (WAIT);
	case SMLM_DEVICE_RESTART:
	case SMLM_DEVICE_GIVEUP:
	case SMLM_DEVICE_REUSE:
	case SMLM_DEVICE_NATIVESTART:
	case SMLM_DEVICE_REPORT:
	case SMLM_DEVICE_EXPIRE:
	case SMLM_DEVICE_TIMERRUNS:
	case SMLM_DEVICE_SENT:
	case SMLM_DEVICE_SETFLAG:
	default:
		return (WAIT);
	}
}

static void
native_starts(void)
{
	smlm_bus_client_t *c = client_of(NATIVE);
	smlm_lent_t room;

	EXPECT(smlm_bus_lend_room(c, sizeof(bytes), &room) == SMLM_BUS_LENT);
	smlm_bus_accept(c, 1, bus_time++);
}

/* The hardware is done with the client's operation, answered before or not. */
static void
transfer_ends(uint32_t client, bool running)
{
	EXPECT(at_work == client);
	EXPECT(aborted == !running);
	at_work = 0;
	smlm_bus_report(&bus, 0, sizeof(bytes), bus_time);
}

/* The time of the client's operation passes, for which the timer was set. */
static void
time_passes(uint32_t client)
{
	bus_time = client_of(client)->deadline;
	due[client - 1] = bus_time;
	EXPECT(bus_alarm == bus_time);
}

/* The timer's handler, perhaps long after, answers the client or nobody. */
static void
timer_runs(uint32_t client, bool hit)
{
	smlm_bus_state_t before[CLIENTS];

	for (uint32_t i = 0; i < CLIENTS; i++)
		before[i] = clients[i].state;
	smlm_bus_expired(&bus, due[client - 1]);
	for (uint32_t i = 0; i < CLIENTS; i++)
		EXPECT((clients[i].state != before[i]) ==
		    (hit && i == client - 1));
}

/* The device has signaled, or native code was told. */
static void
signal_comes(uint32_t client)
{
	if (client == NATIVE) {
		EXPECT(native_told);
		native_told = false;
	} else if (client != STREAM) {
		EXPECT(flags[client - 1].signaled != 0);
		flags[client - 1].signaled = 0;
	}
}

/*
 * What the host, the hardware, the clock or native code does where the next
 * line is theirs, or false.  The host gives up the engine as it stands and
 * resets the devices, and begins another in the same storage once the bus is
 * quiet.
 */
static bool
others_act(host_t *h)
{
	const smlm_device_line_t *l = &trace->lines[line];

	switch (l->action) {
	case SMLM_DEVICE_GIVEUP:
		line++;
		smlm_reset_devices(h->e);
		return (true);
	case SMLM_DEVICE_REUSE:
		EXPECT(smlm_bus_quiet(&bus));
		begin(h);
		break;
	case SMLM_DEVICE_NATIVESTART:
		native_starts();
		break;
	case SMLM_DEVICE_REPORT:
		transfer_ends(l->subject, l->value != 0);
		break;
	case SMLM_DEVICE_EXPIRE:
		time_passes(l->subject);
		break;
	case SMLM_DEVICE_TIMERRUNS:
		timer_runs(l->subject, l->value != 0);
		break;
	case SMLM_DEVICE_SETFLAG:
		signal_comes(l->subject);
		break;
	case SMLM_DEVICE_SENT:
		break;
	case SMLM_DEVICE_RESTART:
		/* The wait of a restart passes, and the line is its program's. */
		the_clock += SECOND_US;
		return (false);
	case SMLM_DEVICE_OPENFILL:
	case SMLM_DEVICE_CLOSEFILL:
	case SMLM_DEVICE_OPENTAKE:
	case SMLM_DEVICE_CLOSETAKE:
	case SMLM_DEVICE_END:
	case SMLM_DEVICE_RESET:
	default:
		return (false);
	}
	line++;
	return (true);
}

/*
 * The model's executions: the engine makes the crossings of each, in its
 * order and no other, and the bus gives the answers that the model's programs
 * had.
 */
static void
test_model_traces(smlm_unit_t *unit)
{
	host_t h;

	for (uint32_t t = 0; t < COUNT(smlm_device_traces); t++) {
		trace = &smlm_device_traces[t];
		line = 0;
		memset(restarts, 0, sizeof(restarts));
		bus_open();
		host_open(unit, &h, trace->slots, trace->stream, follow);
		while (line < trace->count && !smlm_unit_failed(unit)) {
			const uint32_t from = line;

			(void)smlm_run(h.e, GRANT, SMLM_NEVER);
			while (line < trace->count && !smlm_unit_failed(unit) &&
			    others_act(&h))
				;
			if (line == from)
				smlm_unit_fail(unit, __FILE__, __LINE__,
				    trace->name);
		}
		trace = NULL;
		free(h.arena.base);
	}
}

/* ------------------------------------------------------ one life's ends */

/*
 * A life with a scope inside another, a region between the two that has what a
 * collection inside both must keep, and a build inside both; then a scope with
 * a collection of its own, and a region where the scopes have been; and the
 * scopes open at each question.
 */
static const struct {
	step_t		step;
	uint32_t	open;
} life[] = { { REPLY, 0 }, { ENTER, 1 }, { KEEP, 1 }, { OTHER_FRAME, 1 },
	{ COLLECT, 2 }, { BUILD, 2 }, { SEAL, 2 }, { RETURN, 2 }, { READ, 1 },
	{ LEAVE, 1 }, { RETURN, 1 }, { FRAME, 0 }, { KEEP, 1 }, { COLLECT, 1 },
	{ READ, 1 }, { RETURN, 1 }, { ENTER, 0 }, { LEAVE, 0 }, { RETURN, 0 } };

/*
 * Where the living process is, and the question that a fault answers.  With
 * by_close, where a frame's scope is open, the fault is that of its closing
 * instruction: the callback returns a count that no driver has lent.
 */
static uint32_t place, ends_at;
static bool by_close;
static const host_t *living;
static uint64_t collections;

static uint64_t
collected(void)
{
	return (smlm_objects_collections(process_slot(living)->objects).count);
}

static step_t
live(uint32_t slot, uint32_t *value)
{
	const uint32_t at = place++;

	EXPECT(at < COUNT(life));
	if (at >= COUNT(life))
		return (END);
	EXPECT(open_in(slot) == life[at].open);
	if (at == 0)
		EXPECT(smlm_process_depth(process_slot(living)->process) == 0);
	if (at > 0 && life[at - 1].step == COLLECT)
		EXPECT(collected() > collections);
	if (at == ends_at) {
		place = 0;
		ends_at = UINT32_MAX;
		crossings = 0;
		*value = UINT32_MAX;
		return (by_close && (drivers[FIRST].lent == A_FRAME ||
		    drivers[STREAM].lent == A_FRAME) ? RETURN : END);
	}
	collections = collected();
	if (life[at].step == READ)
		told[slot] = MARK_BYTE;
	*value = 2;
	return (life[at].step);
}

static void
life_open(smlm_unit_t *unit, host_t *h, uint32_t end)
{
	place = 0;
	ends_at = end;
	by_close = false;
	living = h;
	host_open(unit, h, 1, true, live);
}

/* Both devices were reset as often as times says, and neither has lent. */
static void
check_reset(smlm_unit_t *unit, uint32_t times)
{
	SMLM_CHECK_EQ(unit, drivers[FIRST].resets, times);
	SMLM_CHECK_EQ(unit, drivers[STREAM].resets, times);
	SMLM_CHECK_EQ(unit, open_in(FIRST), 0);
}

/* The closes of a whole life, each of which told what its callback returned. */
static void
check_closed(smlm_unit_t *unit)
{
	SMLM_CHECK_EQ(unit, place, COUNT(life));
	SMLM_CHECK(unit, drivers[FIRST].closed == 2 &&
	    drivers[FIRST].taken == 2);
	SMLM_CHECK(unit, drivers[STREAM].closed == 1 &&
	    drivers[STREAM].taken == 2);
}

static void
fault_at(smlm_unit_t *unit, uint32_t question, bool closing)
{
	smlm_result_t r;
	host_t h;

	life_open(unit, &h, question);
	by_close = closing;
	r = smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK(unit, r.reason == SMLM_RUN_IDLE && r.wake != SMLM_NEVER);
	SMLM_CHECK_EQ(unit, process_slot(&h)->end.result,
	    SMLM_ISA_RESULT_FAULTED);
	SMLM_CHECK_EQ(unit, asked, question + 1);
	SMLM_CHECK_EQ(unit, crossings, 2);
	SMLM_CHECK(unit, smlm_engine_mandatory(h.e, 0) ==
	    2 * SMLM_SCHED_RESET_TRANCHE);
	check_reset(unit, 1);
	for (uint32_t d = FIRST; d < NUMBERS; d++)
		drivers[d].closed = 0;

	the_clock = r.wake;
	(void)smlm_run(h.e, GRANT, SMLM_NEVER);
	SMLM_CHECK_EQ(unit, process_slot(&h)->end.result,
	    SMLM_ISA_RESULT_RETURNED);
	check_closed(unit);
	check_reset(unit, 2);
	free(h.arena.base);
}

/*
 * A process that faults at each of its questions, of itself or in a closing:
 * its end costs one call of the driver of each device and one tranche of each,
 * whatever it has open, and the process that begins in its place has no mark in
 * use and all of the scratch.
 */
static void
test_faults_at_each_question(smlm_unit_t *unit)
{
	for (uint32_t question = 0; question < COUNT(life); question++) {
		fault_at(unit, question, false);
		fault_at(unit, question, true);
	}
}

/*
 * A process stopped after each unit of its life's fuel, so between an opening
 * and its callback, inside a collection and before a close too: the drivers are
 * called for the reset of each device and for nothing else.
 */
static void
test_stopped_at_each_unit(smlm_unit_t *unit)
{
	uint32_t before, spent = 0;
	bool ended;
	host_t h;

	for (ended = false; !ended && spent < GRANT; spent++) {
		life_open(unit, &h, UINT32_MAX);
		(void)smlm_run(h.e, spent, SMLM_NEVER);
		ended = process_slot(&h)->process == NULL;
		before = crossings;
		SMLM_CHECK_EQ(unit, smlm_stop(h.e, (smlm_app_id_t){ .number = 1 }),
		    SMLM_OK);
		SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).reason,
		    SMLM_RUN_IDLE);
		SMLM_CHECK_EQ(unit, process_slot(&h)->end.result, ended ?
		    SMLM_ISA_RESULT_RETURNED : SMLM_ISA_RESULT_STOPPED);
		SMLM_CHECK_EQ(unit, crossings, before + 2);
		check_reset(unit, 1);
		free(h.arena.base);
	}
	SMLM_CHECK(unit, ended);
}

/*
 * The engine given up after each unit of the life's fuel and of the resets that
 * follow it: its host resets each device once, whatever is open or has been
 * reset, and in the engine that begins in the storage as it was left a process
 * lives the whole life.
 */
static void
test_given_up_at_each_unit(smlm_unit_t *unit)
{
	uint32_t before, spent = 0;
	host_t h;

	for (before = 0; before < 2 && spent < GRANT; spent++) {
		life_open(unit, &h, UINT32_MAX);
		(void)smlm_run(h.e, spent, SMLM_NEVER);
		before = drivers[FIRST].resets + drivers[STREAM].resets;
		drivers[FIRST].resets = drivers[STREAM].resets = 0;
		crossings = 0;
		smlm_reset_devices(h.e);
		SMLM_CHECK_EQ(unit, crossings, 2);
		check_reset(unit, 1);

		for (uint32_t d = FIRST; d < NUMBERS; d++)
			drivers[d].closed = 0;
		place = 0;
		begin(&h);
		SMLM_CHECK_EQ(unit, smlm_run(h.e, GRANT, SMLM_NEVER).reason,
		    SMLM_RUN_IDLE);
		check_closed(unit);
		check_reset(unit, 2);
		free(h.arena.base);
	}
	SMLM_CHECK_EQ(unit, before, 2);
}

static const smlm_unit_case_t cases[] = {
	SMLM_UNIT_CASE(test_model_traces),
	SMLM_UNIT_CASE(test_faults_at_each_question),
	SMLM_UNIT_CASE(test_stopped_at_each_unit),
	SMLM_UNIT_CASE(test_given_up_at_each_unit),
};

int
main(int argc, char *argv[])
{
	return (smlm_unit_main(cases, sizeof(cases) / sizeof(cases[0]), argc,
	    argv));
}
