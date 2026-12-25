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
 * smlm_post_isr(), smlm_request_stop() and smlm_device_ready() may be called
 * from an interrupt handler; every other function that operates on an engine
 * is called from the one thread that owns it.
 *
 * The header is plain C99 and C11 for hosts whose toolchain is older than the
 * runtime's.  No enumeration type crosses the interface: a code is a uint32_t
 * under a typedef, and its names are enumeration constants.  Each structure's
 * size and member offsets are asserted below, so a host whose flags change a
 * layout fails to compile.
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
	/* smlm_load(): the bindings, or their agreement with the image. */
	SMLM_ERR_CATALOG,
	/* smlm_stop(): no loaded app has the number. */
	SMLM_ERR_NO_APP,
};

/* No entry, no value, no need, where a number says which. */
#define SMLM_NONE		UINT32_MAX

/*
 * Why a load refused a device, in the order in which the rules are judged:
 * those on the policy's bindings by themselves, those on them beside the needs
 * of the image, those on each need, and the one on the needs of an app together.
 */
enum {
	SMLM_RULE_NONE = 0,
	/* A binding states no field, no entry, or what its entry does not admit. */
	SMLM_RULE_BINDING_REFUSED,
	SMLM_RULE_FIRMWARE_UNIT_BOUND,
	SMLM_RULE_PIN_BOUND_TWICE,
	SMLM_RULE_PLACES_EXCEEDED,
	SMLM_RULE_IDENTITY_BOUND_TWICE,
	SMLM_RULE_BINDING_WITHOUT_NEED,
	SMLM_RULE_BINDING_OF_ANOTHER_KIND,
	/* The need is a setting, of a kind that admits none. */
	SMLM_RULE_SETTING_NOT_ADMITTED,
	/* No binding is of the need, and the image asks for nothing. */
	SMLM_RULE_NEED_UNBOUND,
	/* No entry has the name and the kind, or policy lets no request name it. */
	SMLM_RULE_REQUEST_FINDS_NO_ENTRY,
	SMLM_RULE_REQUESTED_VALUE_REFUSED,
	SMLM_RULE_REQUESTED_END_REFUSED,
	SMLM_RULE_FIRMWARE_UNIT_REQUESTED,
	SMLM_RULE_REQUESTED_PIN_IN_USE,
	SMLM_RULE_REQUESTED_PLACES_TAKEN,
	SMLM_RULE_REQUESTED_IDENTITY_IN_USE,
	/* The check of the entry's unit refuses the need, bound as it is. */
	SMLM_RULE_UNIT_CHECK_REFUSED,
	SMLM_RULE_COUNT
};

/* Who has what a refused app was to hold. */
enum {
	SMLM_HOLDER_NONE = 0,
	SMLM_HOLDER_FIRMWARE,
	/* An app that was loaded before. */
	SMLM_HOLDER_APP,
	/* The refused app itself, by a need before or a binding of its policy. */
	SMLM_HOLDER_THIS_APP,
};

/*
 * The kind of RAM an arena is: an SMLM_MEMORY_ constant.  FAST is for process
 * blocks that should sit in the core's fastest data memory, though this
 * runtime reads no image that asks for one there, so no load takes from it.
 * NORMAL holds the engine's tables and the other process blocks, DMA the pool
 * blocks and transfer records that devices reach.  Numbering starts at 1, so
 * that a zeroed arena descriptor names no class.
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
typedef struct smlm_operation smlm_operation_t;
typedef struct smlm_parameter smlm_parameter_t;
typedef struct smlm_kind smlm_kind_t;
typedef struct smlm_ready smlm_ready_t;
typedef struct smlm_device smlm_device_t;
typedef struct smlm_range smlm_range_t;
typedef struct smlm_unit smlm_unit_t;
typedef struct smlm_board smlm_board_t;

/* A range of RAM the host lends the engine, at most one per memory class. */
struct smlm_arena {
	void			*base;
	size_t			 bytes;
	smlm_memory_class	 memory_class;
};

/* The bytes of a kind's identification, as an image states it. */
#define SMLM_KIND_IDENTIFICATION	8

/* The greatest units of an operation, with which a call still fits one step. */
#define SMLM_OPERATION_UNITS_MAX	13

/*
 * How an operation of a kind runs, a smlm_form of its row: one call of the
 * driver's function; or a scope, in which the driver lends a callback bytes to
 * read, of which the close takes the whole outcome (TAKE) or as many as the
 * callback says (TAKE_PREFIX), or room to write (FILL).  An image that runs an
 * operation in another way than its form's is refused.
 */
typedef enum smlm_form {
	SMLM_FORM_CALL,
	SMLM_FORM_TAKE,
	SMLM_FORM_TAKE_PREFIX,
	SMLM_FORM_FILL,
	SMLM_FORM_COUNT
} smlm_form_t;

/*
 * An operation of a kind of device: the words of its arguments, at most 3, and
 * of its results, at most 2, its form, a smlm_form_t, and the fuel units that
 * the driver's part takes, at most SMLM_OPERATION_UNITS_MAX, which a call adds
 * to the price of the crossing.  Of an operation of another form than a call they
 * are the units of each of its two functions, and it has a result, in which its
 * driver refuses to lend.
 */
struct smlm_operation {
	uint8_t		arguments;
	uint8_t		results;
	uint8_t		form;
	uint8_t		units;
};

/*
 * What a parameter of a kind is, an smlm_sort of its row: a number, or a short
 * string of bytes.  Wherever values stand in a row, one for each parameter of a
 * kind in their order, that of a string is its length, and the bytes stand
 * apart: those of every string of the row, one string after another in the same
 * order, with nothing between them.  So the first string starts where they do,
 * and each other where the one before it ends.  No byte marks an end, and a
 * string may hold any byte.
 */
typedef enum smlm_sort {
	SMLM_SORT_NUMBER,
	SMLM_SORT_STRING,
	SMLM_SORT_COUNT
} smlm_sort_t;

/* The most bytes of a parameter that is a string. */
#define SMLM_STRING_BYTES_MAX	255

/*
 * A parameter of a kind: the numbers from least to greatest are its values, a
 * word of a closed list being its place there and a bool 0 or 1, and each fits
 * 32 bits, signed or not; of a string they are its lengths, from 0 to
 * SMLM_STRING_BYTES_MAX.  And whether it is of the kind's identity, so that no
 * two devices of one unit agree on every parameter that is, a string by its
 * length and its bytes.  This build refuses a kind with a string.
 */
struct smlm_parameter {
	int64_t		least;
	int64_t		greatest;	/* at least least */
	uint32_t	identity;	/* 0 or 1 */
	uint32_t	sort;		/* an smlm_sort_t */
};

/*
 * A kind of device: its operations, its parameters and its end policies, each
 * named by its place in the kind, and the identification by which an image
 * states the kind.  An end policy is its number alone here, from 1 to end_count:
 * no end policy is 0, so one that was left out is refused.  setting says that a
 * need of the kind may be a setting: a device that belongs to an app and to no
 * process of it, which is configured and reset with the others, and whose
 * operations nothing calls.  This build refuses a kind that says so.
 */
struct smlm_kind {
	const smlm_operation_t	*operations;
	const smlm_parameter_t	*parameters;		/* null without one */
	uint32_t		 operation_count;	/* 1 to 256 */
	uint32_t		 parameter_count;	/* at most 256 */
	uint32_t		 end_count;		/* 1 to 255 */
	uint8_t			 identification[SMLM_KIND_IDENTIFICATION];
	uint32_t		 setting;		/* 0 or 1 */
};

/*
 * A driver's function for an operation: state is the device's, and the words
 * after it the arguments, zero for one that the operation does not have.  The
 * low half of the answer is the first result and the high half the second; what
 * the operation does not have is not looked at.  The engine calls it on its own
 * thread, one call at a time.  It calls no function of the engine and reads
 * nothing of it, and it never waits, but for a time that the chip fixes and the
 * function counts itself, within the operation's price.
 */
typedef uint64_t smlm_device_call_t(void *state, uint32_t first,
    uint32_t second, uint32_t third);

/* The most bytes that a driver lends at once: their bits fit a word. */
#define SMLM_LENT_BYTES_MAX	0x1FFFFFFFu

/*
 * What a driver lends a callback: length bytes, at most SMLM_LENT_BYTES_MAX,
 * at bytes to read, all received since the device's last reset; or for a FILL
 * at room to write, whose contents no program ever sees.  They are of the
 * driver's own storage, which it leaves alone until the scope is closed or the
 * device reset.  Each operation looks at its own address alone, and a FILL whose
 * driver lends without giving room ends the process.
 */
typedef struct smlm_lent {
	const uint8_t	*bytes;
	uint8_t		*room;
	uint32_t	 length;
} smlm_lent_t;

/*
 * A driver's functions for an operation that lends, each on the terms of
 * smlm_device_call_t.  open is asked to lend.  It answers as a call does, and a
 * first result that is not 0 is a refusal, as while the device has bytes lent;
 * with 0 it has filled *lent, and has them lent from then on.  A driver that
 * lends while its bytes are lent already ends the process.  One of the other two
 * ends the loan, once the callback has returned.  close is told how many of the
 * bytes count, from the first: those that the callback took, all of them for a
 * TAKE; or for a FILL those that it wrote, which the driver sends, and none
 * behind them.  The count can be 0, for which a driver of frames sends an empty
 * one.  discard, which a FILL alone needs, says that the callback failed: the
 * driver sends nothing.  Where the holder ends before either, the device's reset
 * is all that tells the driver, which then takes nothing and sends nothing.
 */
typedef uint64_t smlm_scope_open_t(void *state, uint32_t first,
    uint32_t second, uint32_t third, smlm_lent_t *lent);
typedef void smlm_scope_close_t(void *state, uint32_t count);
typedef void smlm_scope_discard_t(void *state);

typedef struct smlm_scope {
	smlm_scope_open_t	*open;
	smlm_scope_close_t	*close;
	smlm_scope_discard_t	*discard;	/* null but for a FILL */
} smlm_scope_t;

/*
 * A driver's reset of a device, all that tells it that a holder has ended: it
 * ends what the holder began or had not taken and starts the device's end
 * policy.  It answers nothing, and the device is busy until it is quiet.  The
 * engine calls it once for each holder that ends while its time lasts, on the
 * terms of a call: on its own thread, one at a time, the function never waiting
 * and neither calling nor reading the engine.  One price pays for it, whatever
 * the device.  It may come at any time, with an earlier reset of the device
 * still at work, and then changes nothing that the earlier one settled.
 */
typedef void smlm_device_reset_t(void *state);

/*
 * Hands a driver what the binding of a device states: a value for each
 * parameter of its kind, in their order, with the bytes of those that are
 * strings, null for a kind without one, all of which the driver copies if it
 * needs them after the call; and the end policy, by its number in the kind.  The
 * engine calls it once, at smlm_start() and before any process runs, and calls
 * no other function of a device that it has not configured.  It answers nothing:
 * every value is one that the device's entry admits.  From then on the device's
 * operations may be called.  Until its driver has brought the hardware to the
 * first state of the kind, which the kind says, they may answer that it is busy.
 */
typedef void smlm_device_configure_t(void *state, const int64_t parameters[],
    const uint8_t strings[], uint32_t end);

/*
 * The ready flag of a device, by which its driver signals: a word of the
 * driver's storage, zero at first, which smlm_device_ready() sets and an
 * engine's observation clears.  Nothing else reads or writes it.
 */
struct smlm_ready {
	uint32_t	signaled;
};

/* What an entry admits of a parameter: the values from least to greatest. */
struct smlm_range {
	int64_t		least;
	int64_t		greatest;	/* at least least */
};

/* The greatest bytes of a printed name, without the zero byte that ends it. */
#define SMLM_NAME_BYTES_MAX	31

/*
 * An entry of a board's table: one use of one thing that the board has.  Its
 * kind is an entry of the configuration's table of kinds; calls has a function
 * for each operation of the kind, in their order, null for one that is no call;
 * scopes has at its place the functions of one that lends, and is null
 * where no operation of the kind does; state is the driver's own,
 * which the engine passes on and never follows.  The name is what the board
 * prints beside the thing: 1 to SMLM_NAME_BYTES_MAX printable ASCII characters,
 * no space among them, and a zero byte.  A name stands once with one kind.
 * admits has a range within the kind's own for each parameter, and ends the
 * numbers of the end policies that a holder may state.  places is how many
 * holders the entry can have at once.  A place's state is place_bytes behind
 * the one before it, state being the first's; with place_bytes 0 they share it.
 * ready has a flag for each place, or is null for a driver that never signals.
 * The engine keeps some words of RAM for each place that can be bound at one
 * time: units that share their first pin count once, as the largest of them.
 */
struct smlm_device {
	const smlm_kind_t		*kind;
	smlm_device_call_t *const	*calls;
	smlm_device_reset_t		*reset;
	void				*state;
	smlm_device_configure_t		*configure;
	smlm_ready_t			*ready;
	const char			*name;
	const smlm_range_t		*admits;	/* null without one */
	const uint8_t			*ends;
	const smlm_scope_t		*scopes;	/* null without one */
	uint32_t			 end_count;	/* 1 to 255 */
	uint32_t			 unit;		/* by its place */
	uint32_t			 places;	/* 1 to 65535 */
	uint32_t			 place_bytes;
};

/*
 * A binding at one of a unit's entries, as the unit's check is handed it: the
 * entry, the values with the bytes of their strings and the end policy; the app
 * that has it, by its number from 0 in the order of the loads, the app being
 * judged having the greatest; and whether policy made it or a request, and
 * whether it is a setting.
 */
typedef struct smlm_unit_binding {
	const smlm_device_t	*entry;
	const int64_t		*parameters;	/* null without one */
	const uint8_t		*strings;	/* null without one */
	uint32_t		 end;
	uint32_t		 app;
	uint32_t		 policy;	/* 0 or 1 */
	uint32_t		 setting;	/* 0 or 1 */
} smlm_unit_binding_t;

/*
 * The bindings at the entries of one unit, whatever their kinds, of the apps
 * that are loaded and of the one being judged, which has at least the last, in
 * the order of the loads and within an app of its needs.  What policy keeps for
 * an app that is not loaded is none of them.  at fills *out with the one at
 * index, below count, and its pointers last as long as the check runs.
 */
typedef struct smlm_unit_bindings {
	void	(*at)(const void *of, uint32_t index, smlm_unit_binding_t *out);
	const void	*of;
	uint32_t	 count;
	uint32_t	 unused;	/* 0; no padding depends on the target */
} smlm_unit_bindings_t;

/*
 * Judges whether the devices of a unit fit together, once every need of an app
 * that has one there is bound and before the app is loaded.  It answers 0 where
 * they do; or a number of its own that says what is wrong, which the refusal
 * holds as check, with *index the binding at fault, one of the app being judged,
 * and that app is refused.  It is a function of the bindings alone: it calls no
 * driver and nothing of the engine but bindings->at.
 */
typedef uint32_t smlm_unit_check_t(const smlm_unit_bindings_t *bindings,
    uint32_t *index);

/*
 * What occupies pins: one pin in one direction, or a bus with all its parts.
 * A pin is a number that the board gives anything that one unit at a time can
 * have, a pad or a DMA channel; the board's functions that contend for it state
 * the same number, and one that is wired to a pad states the pad first.  A unit
 * that the firmware uses itself admits no binding, nor does another unit that has
 * one of its pins, and its entries are listed so that a refusal can say whose the
 * pin is.  Where the devices of the unit must also fit together, check judges
 * them; this build refuses a table with one.
 */
struct smlm_unit {
	const uint16_t		*pins;		/* null without one */
	uint32_t		 pin_count;
	uint32_t		 firmware;	/* 0 or 1 */
	smlm_unit_check_t	*check;		/* null without one */
};

/*
 * A board's table: everything of the board that an app can be given.  Listing a
 * thing touches nothing: the engine calls no function of an entry that no
 * loaded app holds.
 */
struct smlm_board {
	const smlm_device_t	*devices;	/* null without one */
	const smlm_unit_t	*units;		/* null without one */
	uint32_t		 device_count;
	uint32_t		 unit_count;
	uint32_t		 pin_count;	/* every pin is below it */
};

/*
 * What the host configures.  The engine copies it at smlm_init(), so it
 * need not outlive the call; the table of kinds and the board's it keeps by
 * reference: they and what they name lie outside every arena and stay as they
 * are, as does each device's state, until the engine has ended and no driver
 * has work left at its hardware.  A table serves one engine.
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
	const smlm_kind_t	*kinds;		/* null without one */
	const smlm_board_t	*board;		/* null without one */
	uint32_t	kind_count;
	uint32_t	unused;		/* 0; no padding depends on the target */
};

/*
 * How the engine reaches its host.  now() returns a tick count that never
 * decreases; alarm(at) arranges for smlm_request_stop() once the clock
 * reaches at, and SMLM_NEVER disarms it.  trace() and poll() serve trace
 * builds and may be null; trace() keeps SMLM_TRACE_SINK_RESERVE bytes.
 * poll() is called before each poll of the stop flag, inside a turn too, with
 * the fuel that the run has spent, and may request a stop.  now(), trace() and
 * poll() must not read the engine or its apps: a process may be running, and
 * the state it has saved is then out of date.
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
 * The device that policy binds to a need: the need's owner, a class by its number
 * among the image's or SMLM_OWNER_APP for a setting; the field of the class's
 * record that holds the device, or the setting's key, by its name, which ends
 * with a zero byte; the device, by its place in the board's table; and what its
 * driver is handed, a value for each parameter of its kind with the bytes of
 * those that are strings, and an end policy, all of which the device's entry
 * admits.  An end policy is never 0.
 */
#define SMLM_OWNER_APP	UINT32_MAX

typedef struct smlm_binding smlm_binding_t;

struct smlm_binding {
	const char	*field;
	const int64_t	*parameters;	/* null without one */
	const uint8_t	*strings;	/* null without one */
	uint32_t	 parameter_count;
	uint32_t	 end;
	uint32_t	 owner;
	uint32_t	 device;
};

/*
 * What the host grants an app: bindings, each a device for a need of its image,
 * which stand whatever the image asks for; and the entries of the board's table,
 * by their places, that a request of the image may name for a need without a
 * binding.  With an entry_count of SMLM_EVERY_ENTRY and no entries, a request may
 * name any.  The load reads it, and it need not outlive the call.
 */
#define SMLM_EVERY_ENTRY	UINT32_MAX

typedef struct smlm_policy smlm_policy_t;

struct smlm_policy {
	const smlm_binding_t	*bindings;	/* null without one */
	const uint32_t		*entries;	/* null without one */
	uint32_t		 binding_count;
	uint32_t		 entry_count;
};

/*
 * A name as a refusal copies it: its bytes, more than SMLM_NAME_BYTES_MAX for one
 * that was cut at that many.  It may be an image's, and then nothing is known of
 * the characters: it goes to a terminal only escaped.
 */
typedef struct smlm_name smlm_name_t;

struct smlm_name {
	uint32_t	bytes;
	char		untrusted[SMLM_NAME_BYTES_MAX + 1];
};

/*
 * A load's refusal over a device: the rule, an SMLM_RULE_ constant; the need, by
 * its number among the image's, with its field, or for a rule on a binding by
 * itself the binding's place in the policy; the need's kind, by its place in the
 * configuration's table, or 0 for a binding; the name that the image asked for,
 * of no bytes where a request had no part; the entry that was found, or
 * SMLM_NONE, which with SMLM_RULE_REQUEST_FINDS_NO_ENTRY is one that policy lets
 * no request name; value, the first parameter that was refused.  Of a thing in
 * use, holder says who has it, an SMLM_HOLDER_ constant: for an app its number,
 * counted from 0 in the order of the loads, its need, or SMLM_NONE for a binding
 * of the policy at hand, and that need's field; and holder_entry the entry that
 * it holds.  setting and holder_setting are 1 where the need is a setting, whose
 * key the field is then; and check is what a unit's check answered.  A member
 * that says nothing is zero.
 */
typedef struct smlm_device_refusal smlm_device_refusal_t;

struct smlm_device_refusal {
	uint32_t	rule;
	uint32_t	need;
	uint32_t	kind;
	uint32_t	entry;
	uint32_t	value;
	uint32_t	holder;
	uint32_t	holder_app;
	uint32_t	holder_need;
	uint32_t	holder_entry;
	uint32_t	setting;
	uint32_t	holder_setting;
	uint32_t	check;
	smlm_name_t	field;
	smlm_name_t	asked;
	smlm_name_t	holder_field;
};

/*
 * The engine's report to its host.  This build reports the last refusal of a
 * load alone; its rule is SMLM_RULE_NONE where the load was not refused over a
 * device.
 */
typedef struct smlm_health_report smlm_health_report_t;

struct smlm_health_report {
	smlm_device_refusal_t	refusal;
};

/* The states of an app and of a process slot. */
enum {
	/* The app is loaded, and smlm_start() has not been called. */
	SMLM_APP_ADMITTED = 1,
	SMLM_APP_RUNNING,
	/* smlm_stop() has stopped it, or each of its processes has ended. */
	SMLM_APP_STOPPED,
	/*
	 * The engine has stopped it: a process ended that was to be started
	 * again and had been as often as its class allows.
	 */
	SMLM_APP_ESCALATED,
};

enum {
	/* The process runs or waits. */
	SMLM_PROCESS_LIVE = 1,
	/* It has ended or its app is stopped: it runs no more. */
	SMLM_PROCESS_STOPPED,
	/* It has ended and is started again after a wait. */
	SMLM_PROCESS_RESTARTING,
};

/* How a process ended. */
enum {
	SMLM_END_NONE = 0,
	SMLM_END_RETURNED,
	SMLM_END_FAULTED,
	/* By a stop of its app. */
	SMLM_END_STOPPED,
};

/*
 * An app: its state, an SMLM_APP_ constant, and its processes, whose numbers are
 * those below the count, class by class in the order of its image's classes.
 * quiet, 1 or 0, says that the engine owes the app nothing: each process that
 * ended is cleaned up, and none of a stopped app has still to be ended.
 */
typedef struct smlm_app_health smlm_app_health_t;

struct smlm_app_health {
	uint32_t	state;
	uint32_t	processes;
	uint32_t	quiet;
};

/*
 * A process: its class, by its number among the image's; its state, an
 * SMLM_PROCESS_ constant; how often it was started again; and how its last
 * incarnation that ended did so, an SMLM_END_ constant, SMLM_END_NONE where none
 * has: a live process that was never started again, and one of a stopped app that
 * the engine has still to end or that never started.  A process that was started
 * again keeps the end of the one before it until its own.  Of a fault, its name,
 * a string of the runtime's own, and the place in the image's code section of the
 * instruction that faulted; else null and 0.  discarded counts the
 * messages, firings and answers that the incarnation left in its mailbox and
 * nobody will take; it grows while the process is cleaned up, in the turns of
 * its app after the end, and is final then.
 */
typedef struct smlm_process_health smlm_process_health_t;

struct smlm_process_health {
	const char	*fault;
	uint32_t	 class_index;
	uint32_t	 state;
	uint32_t	 restarts;
	uint32_t	 end;
	uint32_t	 fault_at;
	uint32_t	 discarded;	/* with it, no padding on any target */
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
SMLM_LAYOUT_CHECK(config_kinds, offsetof(smlm_config_t, kinds) == 40);
SMLM_LAYOUT_CHECK(config_size, sizeof(smlm_config_t) == 48 + 2 * SMLM_PTR);
SMLM_LAYOUT_CHECK(operation_units, offsetof(smlm_operation_t, units) == 3);
SMLM_LAYOUT_CHECK(operation_size, sizeof(smlm_operation_t) == 4);
SMLM_LAYOUT_CHECK(parameter_identity,
    offsetof(smlm_parameter_t, identity) == 16);
SMLM_LAYOUT_CHECK(parameter_size, sizeof(smlm_parameter_t) == 24);
SMLM_LAYOUT_CHECK(kind_identification,
    offsetof(smlm_kind_t, identification) == 2 * SMLM_PTR + 12);
SMLM_LAYOUT_CHECK(kind_size, sizeof(smlm_kind_t) ==
    2 * SMLM_PTR + 24);
SMLM_LAYOUT_CHECK(device_state,
    offsetof(smlm_device_t, state) == 3 * SMLM_PTR);
SMLM_LAYOUT_CHECK(device_places,
    offsetof(smlm_device_t, places) == 10 * SMLM_PTR + 8);
SMLM_LAYOUT_CHECK(device_place_bytes,
    offsetof(smlm_device_t, place_bytes) == 10 * SMLM_PTR + 12);
SMLM_LAYOUT_CHECK(device_size, sizeof(smlm_device_t) ==
    (10 * SMLM_PTR + 16 + SMLM_PTR - 1) / SMLM_PTR * SMLM_PTR);
SMLM_LAYOUT_CHECK(ready_size, sizeof(smlm_ready_t) == 4);
SMLM_LAYOUT_CHECK(range_size, sizeof(smlm_range_t) == 16);
SMLM_LAYOUT_CHECK(unit_size, sizeof(smlm_unit_t) == 2 * SMLM_PTR + 8);
SMLM_LAYOUT_CHECK(unit_binding_size,
    sizeof(smlm_unit_binding_t) == 3 * SMLM_PTR + 16);
SMLM_LAYOUT_CHECK(unit_bindings_size,
    sizeof(smlm_unit_bindings_t) == 2 * SMLM_PTR + 8);
SMLM_LAYOUT_CHECK(board_size, sizeof(smlm_board_t) ==
    (2 * SMLM_PTR + 12 + SMLM_PTR - 1) / SMLM_PTR * SMLM_PTR);
SMLM_LAYOUT_CHECK(binding_device,
    offsetof(smlm_binding_t, device) == 3 * SMLM_PTR + 12);
SMLM_LAYOUT_CHECK(binding_size,
    sizeof(smlm_binding_t) == 3 * SMLM_PTR + 16);
SMLM_LAYOUT_CHECK(policy_count,
    offsetof(smlm_policy_t, binding_count) == 2 * SMLM_PTR);
SMLM_LAYOUT_CHECK(policy_size, sizeof(smlm_policy_t) == 2 * SMLM_PTR + 8);
SMLM_LAYOUT_CHECK(name_size, sizeof(smlm_name_t) == 36);
SMLM_LAYOUT_CHECK(refusal_size, sizeof(smlm_device_refusal_t) == 156);
SMLM_LAYOUT_CHECK(process_health_size,
    sizeof(smlm_process_health_t) == SMLM_PTR + 24);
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

/*
 * A loaded app, by its number: 1 for the first that was loaded, and so on.  0
 * names none.
 */
typedef struct smlm_app_id smlm_app_id_t;

struct smlm_app_id {
	uint32_t	number;
};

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
 * unchanged.  With queues, queue_records is a power of two.  A table of kinds
 * that lacks a part, states a kind twice or passes the bounds of an operation is
 * CONFIG, and so is a board's table of which any statement above does not hold:
 * no later call looks again.  The arenas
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
 * app has a process for each process class of its image, which gets its stack
 * and its object memory in the sizes the class states, and what does not fit
 * the NORMAL share is SMLM_ERR_MEMORY.  This build takes one image, and an
 * image that needs a part this build does not load is SMLM_ERR_UNSUPPORTED, as
 * is a load after smlm_start().  A load that succeeds writes the app's identity
 * to *out, unless out is null.  Each need of the image is bound to a device of
 * its kind, by policy or else by the image's request, or the load is
 * SMLM_ERR_CATALOG and smlm_health()
 * says why.  A pin has one unit among all that is bound, and a device one holder;
 * a null policy binds nothing and lets no request through.
 */
smlm_err	smlm_load(smlm_engine_t *e, const smlm_image_t *image,
    const smlm_policy_t *policy, smlm_app_id_t *out);

/*
 * Activates the loaded apps and configures their devices, each once; no process
 * runs before this call, and a second call does nothing.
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
 * Calls the reset of every device that smlm_start() configured, and of no other
 * entry of the board's table, in the engine's place.  A host that gives up an
 * engine calls it last of all, on the thread that drove the engine, while the
 * arenas still hold it; then it waits until every unit is quiet.
 */
void		smlm_reset_devices(const smlm_engine_t *e);

/*
 * A driver's signal for its device: an attempt of an operation can be useful
 * that was not before.  The driver has published what its functions will read,
 * and rings the port's doorbell behind the call.  The engine's next observation
 * finds the flag and owes the message of the device's watch, if a process has
 * set one; signals that come before that are one.  It may be called from any
 * context, by several at once, and before, during and after an engine's life.
 */
void		smlm_device_ready(smlm_ready_t *ready);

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

/*
 * Stops an app for good, between two runs, in constant work: from the return on
 * no process of it runs another instruction.  The next runs end its processes
 * and reset their devices before anything else, on the host's fuel, and then
 * clean them up in the app's turns; smlm_health_app() says when nothing is left
 * to do (quiet).  Before smlm_start() it leaves the app out of the start: its
 * processes never run, and its devices are configured as every loaded app's are
 * and no more.  A stop of an app that is stopped, or whose processes have all
 * ended, changes nothing that runs and is SMLM_OK; a number that no loaded app
 * has is SMLM_ERR_NO_APP.  The app's memory and its devices stay its own until
 * the engine ends.
 */
smlm_err	smlm_stop(smlm_engine_t *e, smlm_app_id_t app);

/* Fills *out with what the engine reports. */
void		smlm_health(const smlm_engine_t *e, smlm_health_report_t *out);

/*
 * What the engine reports of app, and of one of its processes, counted from 0;
 * false, with *out unchanged, for an app or a process that there is not.  Each
 * looks at one thing alone.
 */
bool		smlm_health_app(const smlm_engine_t *e, smlm_app_id_t app,
    smlm_app_health_t *out);
bool		smlm_health_process(const smlm_engine_t *e, smlm_app_id_t app,
    uint32_t process, smlm_process_health_t *out);

/*
 * The callers of the code whose fault ended the process: the places in the
 * image's code section where each would have gone on, the innermost first.  A
 * run of equal ones, which a recursion leaves, is given once, and the outer ones
 * past SMLM_HEALTH_CALLERS are left out.  Returns how many of callers it filled:
 * none for a process that last ended otherwise, or that there is not, and none
 * once another has begun in its place, which clears the stack they are read from.
 */
#define	SMLM_HEALTH_CALLERS	4

uint32_t	smlm_health_callers(const smlm_engine_t *e, smlm_app_id_t app,
    uint32_t process, uint32_t callers[SMLM_HEALTH_CALLERS]);

/*
 * Writes a bounded, self-describing snapshot of the engine's state into
 * buffer and returns the bytes written.
 */
size_t		smlm_snapshot(const smlm_engine_t *e, void *buffer, size_t bytes);

#ifdef __cplusplus
}
#endif

#endif
