/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The C interface between an SMLMicro engine and the firmware that hosts it.
 *
 * The host owns the RAM of the arenas and the bytes of every image for the
 * engine's lifetime; the runtime never allocates memory of its own.  Only
 * smlm_post_isr() and smlm_request_stop() may be called from an interrupt
 * handler; every other function that operates on an engine is called from
 * the one thread that owns it.
 *
 * The header is plain C99 and C11 for hosts whose toolchain is older than
 * the runtime's.  No enumeration type crosses the interface: a code is a
 * uint32_t under a typedef, and its names are enumeration constants.  Each
 * structure's size and member offsets are asserted below, so a host whose
 * flags change a layout fails to compile.
 *
 * A type whose contents a design gate has not settled yet is declared
 * incomplete, and its comment names that gate.
 */

#ifndef SMLMICRO_H
#define SMLMICRO_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The outcome of a call that can fail: SMLM_OK or an SMLM_ERR_ constant. */
typedef uint32_t smlm_err;

enum {
	SMLM_OK = 0,
	/* The call belongs to the interface; this build does not offer it. */
	SMLM_ERR_UNSUPPORTED,
	/* smlm_init(): the configuration, or cfg or out is null. */
	SMLM_ERR_CONFIG,
	/* smlm_init(): the port is null or incomplete, or its tick rate. */
	SMLM_ERR_PORT,
	/* smlm_init(): the set of arenas' memory classes. */
	SMLM_ERR_ARENA_CLASS,
	/* smlm_init(): an arena's base is null or misaligned. */
	SMLM_ERR_ARENA_ALIGN,
	/*
	 * smlm_init(): an arena shares a byte with something else, or wraps.
	 * smlm_load(): the image shares a byte with an arena, or wraps.
	 */
	SMLM_ERR_ARENA_OVERLAP,
	/* smlm_init(): an arena is smaller than smlm_required() gives. */
	SMLM_ERR_ARENA_SIZE,
	/* smlm_load(): the image is null, or its container or code refused. */
	SMLM_ERR_IMAGE,
	/* smlm_load(): every app slot holds an app. */
	SMLM_ERR_APPS,
	/* smlm_load(): the app needs more of a class than its share has left. */
	SMLM_ERR_MEMORY,
};

/*
 * The kind of RAM an arena is: an SMLM_MEMORY_ constant.  FAST holds process
 * blocks that should sit in the core's fastest data memory, NORMAL the
 * engine's tables and the other process blocks, DMA the pool blocks and
 * transfer records that devices reach.  Numbering starts at 1, so that a
 * zeroed arena descriptor names no class.
 */
typedef uint32_t smlm_memory_class;

enum {
	SMLM_MEMORY_FAST = 1,
	SMLM_MEMORY_NORMAL,
	SMLM_MEMORY_DMA,
};

/* Why smlm_run() returned: an SMLM_RUN_ constant, in the order tested. */
enum {
	/* The engine's clock value has reached 2^62 - 1; nothing runs again. */
	SMLM_RUN_ENDED = 1,
	/* A poll found the stop flag set. */
	SMLM_RUN_STOP,
	/* The engine's clock value is at or past the run's deadline. */
	SMLM_RUN_DEADLINE,
	/* Nothing is runnable. */
	SMLM_RUN_IDLE,
	/* The unit that would run next costs more than is left of the grant. */
	SMLM_RUN_GRANT,
};

/* The bits of smlm_config_t's options. */
enum {
	/* Each hand-out of fuel is the cost of one unit. */
	SMLM_OPTION_SINGLE_STEP = 1u << 0,
	/* Admitted code is charged per step, never per block. */
	SMLM_OPTION_NO_BLOCK_CHARGING = 1u << 1,
};

/* No deadline, no wake time. */
#define SMLM_NEVER		UINT64_MAX

/* Every arena's base is a multiple of this; every smlm_required() too. */
#define SMLM_ARENA_ALIGN	8

/*
 * The bytes a port's trace sink keeps for the one record the engine hands
 * it after the sink refuses one: the overflow record,
 * whose size spec/trace gives and the runtime asserts equals this.  A sink
 * refuses a record that would leave less than the reserve, takes the one
 * record that follows into it, and refuses every record after that.
 */
#define SMLM_TRACE_SINK_RESERVE	16

typedef struct smlm_arena smlm_arena_t;
typedef struct smlm_config smlm_config_t;
typedef struct smlm_port smlm_port_t;
typedef struct smlm_result smlm_result_t;

/* A range of RAM the host lends the engine, at most one per memory class. */
struct smlm_arena {
	void			*base;
	size_t			 bytes;
	smlm_memory_class	 memory_class;
};

/*
 * What the host configures.  The engine copies it at smlm_init(), so it
 * need not outlive the call.
 */
struct smlm_config {
	uint64_t	period;		/* ticks in a period, below 2^62; 0: none */
	uint32_t	fast_bytes;	/* exact room in FAST */
	uint32_t	normal_bytes;	/* ... in NORMAL */
	uint32_t	dma_bytes;	/* ... in DMA */
	uint32_t	apps;		/* app slots, at least 1 */
	uint32_t	queues;		/* producer rings */
	uint32_t	queue_records;	/* records in each ring, a power of two */
	uint32_t	service_cap;	/* fuel per period for service turns; 0: none */
	uint32_t	options;	/* SMLM_OPTION_ bits */
};

/*
 * How the engine reaches its host.  now() returns a tick count that never
 * decreases; alarm(at) arranges for smlm_request_stop() once the clock
 * reaches at, and SMLM_NEVER disarms it.  trace() and poll() serve trace
 * builds and may be null; trace() keeps SMLM_TRACE_SINK_RESERVE bytes.
 * poll() is called before each poll of the stop flag, inside a turn too, with
 * the fuel that the run has spent; it may request a stop, and must not read
 * the engine or its apps, whose state inside a turn is out of date.
 * The engine copies the structure at smlm_init() and keeps ctx without ever
 * following it.
 */
struct smlm_port {
	void		*ctx;
	uint64_t	(*now)(void *ctx);
	void		(*alarm)(void *ctx, uint64_t at);
	bool		(*trace)(void *ctx, const void *bytes, size_t count);
	void		(*poll)(void *ctx, uint32_t spent);
	uint32_t	tick_hz;	/* 1,000 to 1,000,000,000 */
};

/* What smlm_run() returns. */
struct smlm_result {
	uint64_t	wake;		/* 0: runnable; else a tick count or SMLM_NEVER */
	uint32_t	reason;		/* an SMLM_RUN_ constant */
	uint32_t	spent;		/* at most the grant */
	uint32_t	needed;		/* 0 unless the reason is SMLM_RUN_GRANT */
	uint32_t	unused;		/* 0; no padding depends on the target */
};

/*
 * An app's image as the loader receives it: its bytes, which the host owns,
 * places outside every arena and leaves unchanged until the engine ends,
 * and their count.  The loader receives nothing else.
 */
typedef struct smlm_image smlm_image_t;

struct smlm_image {
	const void	*bytes;
	size_t		 size;
};

/*
 * A fixed-size event record that an interrupt handler posts with
 * smlm_post_isr().  The event is a stopgap
 * of two words, a kind and a value, with no padding on any target.
 */
typedef struct smlm_event smlm_event_t;

struct smlm_event {
	uint32_t	kind;
	uint32_t	value;
};

/*
 * The layouts above, for the target the header is compiled for, in a form
 * C99 checks: a false condition gives an array of negative size.  A function
 * pointer is assumed as wide as an object pointer, and that is asserted too.
 */
#define SMLM_LAYOUT_CHECK(name, cond)					\
	typedef char smlm_layout_check_##name[(cond) ? 1 : -1]
#define SMLM_PTR	sizeof(void *)

SMLM_LAYOUT_CHECK(function_pointer, sizeof(void (*)(void)) == SMLM_PTR);
SMLM_LAYOUT_CHECK(size_is_pointer, sizeof(size_t) == SMLM_PTR);
SMLM_LAYOUT_CHECK(arena_bytes, offsetof(smlm_arena_t, bytes) == SMLM_PTR);
SMLM_LAYOUT_CHECK(arena_class,
    offsetof(smlm_arena_t, memory_class) == 2 * SMLM_PTR);
SMLM_LAYOUT_CHECK(arena_size, sizeof(smlm_arena_t) ==
    (2 * SMLM_PTR + 4 + SMLM_PTR - 1) / SMLM_PTR * SMLM_PTR);
SMLM_LAYOUT_CHECK(config_fast, offsetof(smlm_config_t, fast_bytes) == 8);
SMLM_LAYOUT_CHECK(config_options, offsetof(smlm_config_t, options) == 36);
SMLM_LAYOUT_CHECK(config_size, sizeof(smlm_config_t) == 40);
SMLM_LAYOUT_CHECK(port_now, offsetof(smlm_port_t, now) == SMLM_PTR);
SMLM_LAYOUT_CHECK(port_poll, offsetof(smlm_port_t, poll) == 4 * SMLM_PTR);
SMLM_LAYOUT_CHECK(port_tick_hz,
    offsetof(smlm_port_t, tick_hz) == 5 * SMLM_PTR);
SMLM_LAYOUT_CHECK(port_size, sizeof(smlm_port_t) ==
    (5 * SMLM_PTR + 4 + SMLM_PTR - 1) / SMLM_PTR * SMLM_PTR);
SMLM_LAYOUT_CHECK(result_reason, offsetof(smlm_result_t, reason) == 8);
SMLM_LAYOUT_CHECK(result_unused, offsetof(smlm_result_t, unused) == 20);
SMLM_LAYOUT_CHECK(result_size, sizeof(smlm_result_t) == 24);
SMLM_LAYOUT_CHECK(image_size, offsetof(smlm_image_t, size) == SMLM_PTR);
SMLM_LAYOUT_CHECK(image, sizeof(smlm_image_t) == 2 * SMLM_PTR);
SMLM_LAYOUT_CHECK(event_value, offsetof(smlm_event_t, value) == 4);
SMLM_LAYOUT_CHECK(event_size, sizeof(smlm_event_t) == 8);
/*
 * A trace copies an event whole, so it has no padding:
 * its size is the sum of its members', and a member added without its term
 * here fails.
 */
SMLM_LAYOUT_CHECK(event_no_padding, sizeof(smlm_event_t) ==
    sizeof(((smlm_event_t *)0)->kind) + sizeof(((smlm_event_t *)0)->value));

#undef SMLM_PTR
#undef SMLM_LAYOUT_CHECK

/* An engine; it lives in the NORMAL arena, and the host holds a pointer. */
typedef struct smlm_engine smlm_engine_t;

/* The imports and limits the host grants an app; declared only. */
typedef struct smlm_policy smlm_policy_t;

/* The identity of a loaded app; declared only. */
typedef struct smlm_app_id smlm_app_id;

/* The engine's report to the host's watchdog policy; declared only. */
typedef struct smlm_health_report smlm_health_report_t;

/*
 * Bytes the engine places in class cls for configuration cfg, a multiple of
 * SMLM_ARENA_ALIGN.  SIZE_MAX for a null cfg, a class that is not defined, a
 * configuration whose size or sum of sizes overflows.  The NORMAL figure
 * holds the engine's tables, a ring of queue_records events for each queue
 * among them.  smlm_size_arenas() gives what each arena must hold.
 */
size_t		smlm_required(const smlm_config_t *cfg, smlm_memory_class cls);

/*
 * Sets the bytes of each of the count arenas to what smlm_init() requires
 * of it for configuration cfg when the host supplies exactly these arenas:
 * without a FAST arena the NORMAL arena holds FAST's figure too.  Reads each
 * arena's memory_class only and leaves its base alone.  Refuses, changing
 * nothing, a configuration smlm_init() refuses with SMLM_ERR_CONFIG and a set
 * of classes it refuses with SMLM_ERR_ARENA_CLASS, with that code.
 */
smlm_err	smlm_size_arenas(smlm_arena_t arenas[], size_t count,
    const smlm_config_t *cfg);

/*
 * Initializes an engine in the given arenas and stores it in *out.  Checks
 * in the order (CONFIG, PORT,
 * ARENA_CLASS, ARENA_ALIGN, ARENA_OVERLAP, ARENA_SIZE) and returns the
 * first refusal, having written nothing to the arenas and left *out
 * unchanged.  With queues, queue_records is a power of two.  The arenas
 * must be quiet: nothing but the calling
 * thread can read or write them.  From the return the engine owns them.
 */
smlm_err	smlm_init(smlm_engine_t **out, const smlm_arena_t arenas[],
    size_t count, const smlm_config_t *cfg, const smlm_port_t *port);

/* Checks an image without an engine, using only the scratch memory given. */
smlm_err	smlm_verify(const void *image, size_t bytes, void *scratch,
    size_t scratch_bytes);

/*
 * Validates an app's image against policy and reserves everything it needs;
 * starts nothing.  A load that fails gives back everything it took.  An
 * app's process, if its image has a process class, gets its stack and its
 * object memory in the sizes the class states, and what does not fit the
 * NORMAL share is SMLM_ERR_MEMORY.  This build takes one image and no policy:
 * policy is null, and an image that needs a part this build does not load, such as
 * message schemas or a second process class, is SMLM_ERR_UNSUPPORTED, as is
 * a load after smlm_start(); it gives an app no identity, so *out is not
 * written.
 */
smlm_err	smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id *out);

/*
 * Activates the loaded apps; no process runs before this call, and a
 * second call does nothing.
 */
smlm_err	smlm_start(smlm_engine_t *e);

/*
 * Runs the engine on at most fuel units of the host's grant, until the
 * deadline on the port's clock, a stop request or nothing being runnable,
 * and says why it returned.  Every return consumes a pending stop request.
 */
smlm_result_t	smlm_run(smlm_engine_t *e, uint32_t fuel, uint64_t deadline);

/*
 * Asks for a return to the host by setting the stop flag.  Once the request is
 * visible to the engine's thread, a run in progress returns at its next poll,
 * inside a turn or between two, and a later run at its first; a run that
 * returns for another reason before that consumes the request all the same.
 */
void		smlm_request_stop(smlm_engine_t *e);

/*
 * Copies the record event points to into the ring of queue and publishes
 * it; false, with no record written, when the ring is full, which counts a
 * loss, or when queue is not below the configuration's queues.  event must
 * point to a record.  The calls for one queue must
 * never overlap: one producer at a time, which the port serializes across
 * cores and interrupt priorities.  An engine's next observation admits
 * what was published before it.
 */
bool		smlm_post_isr(smlm_engine_t *e, uint32_t queue,
    const smlm_event_t *event);

/* Halts an app; a separate event reports when its stop is complete. */
smlm_err	smlm_stop(smlm_engine_t *e, smlm_app_id app);

/* Fills *out with the engine's current health facts. */
void		smlm_health(const smlm_engine_t *e, smlm_health_report_t *out);

/*
 * Writes a bounded, self-describing snapshot of the engine's state into
 * buffer and returns the bytes written.
 */
size_t		smlm_snapshot(const smlm_engine_t *e, void *buffer, size_t bytes);

#ifdef __cplusplus
}
#endif

#endif
