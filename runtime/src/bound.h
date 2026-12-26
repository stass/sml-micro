/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What is bound: the engine's one record of the devices that its apps hold, and
 * the decision which device a need gets.
 *
 * A need is bound by policy's binding of it or else by the request in the image,
 * if policy lets the app ask for the entry.  Whatever a load is about to bind is
 * compared with the record: the units that the firmware uses itself, the rows of
 * the apps loaded before, every binding of the policy at hand, and what the
 * requests of this load have taken so far.  A pin has one unit, an entry no more
 * holders than places, and no two devices of one unit agree on their identity.
 * Where the devices of a unit must fit together, the board's check of the unit
 * judges them once every need of the load has its device.
 *
 * A load writes the rows of its needs behind those that count, in the order of
 * the needs.  They count from smlm_bound_commit() on, so a load that is refused
 * has taken nothing, and nothing takes a row back later: a slot's devices stay
 * its own for the engine's life.
 */

#ifndef SMLM_BOUND_H
#define SMLM_BOUND_H

#include <stdbool.h>
#include <stdint.h>

#include "smlmicro.h"

/*
 * A device that a process slot holds, or a setting: a place of an entry, with
 * what it is configured with and the need that it is bound to.  The rows of a
 * process stand together in the order of the words that name them.  No process
 * holds a setting, so nothing but the configuration and the giving up of the
 * engine reaches its row.
 *
 * The driver's bytes and room in lent are reached through this row alone, by
 * the loan descriptor or the writer record of the scope, so it stays as it is
 * while that is open: the opening of a second scope on the device faults,
 * whatever the driver answers.
 */
typedef struct smlm_held smlm_held_t;

struct smlm_held {
	/*
	 * The engine's, in the first row of a process: while the process has
	 * ended and owes resets, the first row of the one that owes them next.
	 */
	smlm_held_t		*next;
	const smlm_device_t	*entry;
	void			*state;		/* of the place */
	smlm_ready_t		*ready;		/* null: never signals */
	/* The values, and behind them the bytes of those that are strings. */
	const int64_t		*parameters;
	const uint8_t		*field;		/* or key; the image's */
	/* What the driver lent at the scope's opening; stale without one. */
	smlm_lent_t		 lent;
#ifdef SMLM_PEERS_SEED_LENT_COPIED
	/* The seeded fault: the engine copies what is lent. */
	uint8_t			 copy[16];
#endif
	uint32_t		 app;		/* by its number */
	union {
		/*
		 * While the load decides: one more than the place of the
		 * policy's binding that bound it, or 0 for a request.
		 */
		uint32_t	 binding;
		/* Once a process has it: the slot of that in the app. */
		uint32_t	 process;
	};
	uint16_t		 place;
	/* One more than the registration slot of its watch, or 0. */
	uint16_t		 watch;
	uint8_t			 end;
	/* How many rows its process has from this one on; 0 for a setting. */
	uint8_t			 devices;
	uint8_t			 field_bytes;	/* past the greatest: longer */
	bool			 policy;	/* bound by it, by no request */
};

/* Whether held, whose load has bound its needs, is a setting. */
static inline bool
smlm_held_setting(const smlm_held_t *held)
{
	return (held->devices == 0);
}

/*
 * The record: count rows and the value_count values that they name, in
 * storage with room for a row for each device that can be bound at one time, and
 * for the values of these and of one device more, while it is judged.  The
 * values of a device are its parameters and as many more as hold the bytes of
 * its strings, each at the greatest length that its entry admits.  A row
 * is written for a place that is free, or for a binding that no row has yet and
 * that was judged to have a place, on a unit whose pins no other unit has: so
 * neither is ever short.
 */
typedef struct smlm_bound {
	const smlm_board_t	*board;		/* null without one */
	smlm_held_t		*rows;
	int64_t			*values;
	uint32_t		 count;
	uint32_t		 value_count;
} smlm_bound_t;

/*
 * A load's part of the record: the rows and the values that its needs have
 * taken behind those that count, the policy that it is decided by, and the
 * number that its app has if it is loaded.
 */
typedef struct smlm_binding_load {
	smlm_bound_t		*bound;
	const smlm_policy_t	*policy;
	uint32_t		 rows;
	uint32_t		 values;
	uint32_t		 app;
} smlm_binding_load_t;

/*
 * A need as the decision takes it: the kind that it states, its owner, a class
 * or SMLM_OWNER_APP, and its field or key, and its request, if has_request: the
 * end policy, value_count values of SMLM_IMAGE_REQUEST_VALUE_SIZE bytes each,
 * the name and the strings_bytes bytes of the values that are strings.  The
 * bytes are the image's, and no decision rests on an earlier read of one: a
 * value is judged as it is copied from here.
 */
typedef struct smlm_ask {
	const smlm_kind_t	*kind;
	const uint8_t		*field;
	const uint8_t		*values;
	const uint8_t		*name;
	const uint8_t		*strings;
	uint32_t		 owner;
	uint32_t		 field_bytes;
	uint32_t		 value_count;
	uint32_t		 name_bytes;
	uint32_t		 strings_bytes;
	uint32_t		 end;
	bool			 has_request;
} smlm_ask_t;

/*
 * The rows and the values that a record of board needs, a table that is whole or
 * null; false for more than a count of 32 bits holds.
 */
bool	smlm_bound_room(const smlm_board_t *board, uint32_t *rows,
	    uint32_t *values);

/*
 * Whether the bindings of the load's policy stand by themselves, beside what is
 * bound: each names an entry that admits its values and its end policy, and none
 * takes what the firmware, a loaded app or a binding before it has.  False with
 * *refusal the first that does not, its need being the binding's place.
 */
bool	smlm_policy_stands(const smlm_binding_load_t *load,
	    smlm_device_refusal_t *refusal);

/*
 * Decides the load's next need and gives it the next row, or returns false with
 * *refusal saying why.
 */
bool	smlm_need_binds(smlm_binding_load_t *load, const smlm_ask_t *ask,
	    smlm_device_refusal_t *refusal);

/*
 * Whether every check of a unit that the load has a device of passes, over the
 * devices of the unit that count and those of the load; else false with
 * *refusal saying which need the check found at fault.
 */
bool	smlm_units_fit(const smlm_binding_load_t *load,
	    smlm_device_refusal_t *refusal);

/* The bytes of the strings of held, or null where its kind has none. */
const uint8_t	*smlm_held_strings(const smlm_held_t *held);

/*
 * Says in *refusal that the need that ask states, by its number, breaks rule,
 * by itself and for no entry.
 */
void	smlm_need_refused(const smlm_ask_t *ask, uint32_t need, uint32_t rule,
	    smlm_device_refusal_t *refusal);

/* Whether binding is of the need that ask states. */
bool	smlm_binding_names(const smlm_binding_t *binding, const smlm_ask_t *ask);

/* Says in *refusal that a binding of the policy, by its place, breaks rule. */
void	smlm_binding_refused(const smlm_binding_load_t *load, uint32_t binding,
	    uint32_t rule, smlm_device_refusal_t *refusal);

/* Makes the rows that the load took count. */
void	smlm_bound_commit(const smlm_binding_load_t *load);

/* Clears what a refused load wrote behind the rows that count. */
void	smlm_bound_drop(const smlm_binding_load_t *load);

#endif /* !SMLM_BOUND_H */
