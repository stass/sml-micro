/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The record of what is bound: bound.h.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdckdint.h>
#include <stdint.h>

#include "bound.h"
#include "devices.h"
#include "load.h"
#include "smlm_image.h"
#include "smlmicro.h"

static_assert(SMLM_NAME_BYTES_MAX == SMLM_IMAGE_GREATEST_DEVICE_NAME,
    "a request can hold every name of a board's table");
static_assert(SMLM_IMAGE_GREATEST_NEEDS <= UINT8_MAX,
    "a row counts the devices of its process in a byte");

/* A device as the rules compare it, whichever part of the record has it. */
typedef struct {
	const smlm_device_t	*entry;
	const int64_t		*parameters;
	const uint8_t		*strings;
	const uint8_t		*field;
	uint32_t		 field_bytes;
	uint32_t		 holder;	/* an SMLM_HOLDER_ constant */
	uint32_t		 app;
	uint32_t		 need;
	bool			 setting;
} bound_t;

/*
 * A walk over the parameters of a device that are of its identity: the one it
 * is at, and where the string of that starts, or of the next that is one.
 */
typedef struct {
	const bound_t	*of;
	uint32_t	 index;
	uint32_t	 string;
} identity_t;

/* What is in force at a unit: the devices that count and those of the load. */
typedef struct {
	const smlm_binding_load_t	*load;
	uint32_t			 unit;
} in_force_t;

/* The rules on what is in use, in the order in which they are judged. */
typedef enum {
	FREE,
	FIRMWARE_UNIT,
	PIN_IN_USE,
	PLACES_TAKEN,
	IDENTITY_IN_USE,
} use_t;

static void		 copy_name(smlm_name_t *to, const uint8_t *from,
    uint32_t bytes);
static bool		 same_name(const smlm_name_t *asked, const char *name);
static bool		 share_pin(const smlm_unit_t *a, const smlm_unit_t *b);
static bool		 firmware_uses(const smlm_board_t *board,
    const smlm_unit_t *unit);
static bool		 at_identity(identity_t *walk);
static bool		 same_identity(const bound_t *a, const bound_t *b);
static bool		 has_strings(const smlm_kind_t *kind);
static uint32_t		 device_values(const smlm_device_t *entry);
static void		 copy_strings(const smlm_kind_t *kind, int64_t values[],
    const uint8_t *from);
static bool		 bound_at(const smlm_binding_load_t *load,
    uint32_t bindings, uint32_t at, bound_t *out);
static uint32_t		 bound_count(const smlm_binding_load_t *load,
    uint32_t bindings);
static uint32_t		 places_taken(const smlm_binding_load_t *load,
    uint32_t bindings, const smlm_device_t *entry);
static use_t		 use_of(const smlm_binding_load_t *load,
    uint32_t bindings, const bound_t *candidate, bound_t *holder);
static bool		 unit_room(const smlm_board_t *board, uint32_t unit,
    uint32_t *rows, uint32_t *values);
static bool		 same_first_pin(const smlm_unit_t *a,
    const smlm_unit_t *b);
static bool		 leads(const smlm_board_t *board, uint32_t unit);
static bool		 pin_room(const smlm_board_t *board, uint32_t first,
    uint32_t *rows, uint32_t *values);
static bool		 may_name(const smlm_policy_t *policy, uint32_t device);
static const smlm_device_t *asked_entry(const smlm_binding_load_t *load,
    const smlm_kind_t *kind, smlm_device_refusal_t *refusal);
static const smlm_binding_t *binding_of(const smlm_policy_t *policy,
    const smlm_ask_t *ask);
static void		 take_row(smlm_binding_load_t *load, const smlm_ask_t *ask,
    const bound_t *candidate, uint32_t place, uint32_t end, uint32_t binding);
static bool		 bind_by_policy(smlm_binding_load_t *load,
    const smlm_ask_t *ask, const smlm_binding_t *b,
    smlm_device_refusal_t *refusal);
static int64_t		 value_at(const smlm_ask_t *ask, uint32_t index);
static uint32_t		 asked_values(const smlm_ask_t *ask,
    const smlm_device_t *entry, int64_t values[]);
static uint32_t		 row_in_force(const in_force_t *of, uint32_t index);
static uint32_t		 count_in_force(const in_force_t *of);
static void		 binding_in_force(const void *of, uint32_t index,
    smlm_unit_binding_t *out);
static bool		 bind_by_request(smlm_binding_load_t *load,
    const smlm_ask_t *ask, int64_t values[], smlm_device_refusal_t *refusal);
static void		 refuse(smlm_device_refusal_t *refusal, uint32_t rule,
    const smlm_board_t *board, const smlm_device_t *entry,
    const bound_t *holder);

/* Whether kind has a parameter that is a string of bytes. */
static bool
has_strings(const smlm_kind_t *kind)
{
	for (uint32_t i = 0; i < kind->parameter_count; i++)
		if (kind->parameters[i].sort == SMLM_SORT_STRING)
			return (true);
	return (false);
}

/*
 * The values that the record keeps for a device of entry: its parameters, and
 * as many as hold its strings at their greatest lengths.  Both are bounded by
 * the table's checks, far below 2^16.
 */
static uint32_t
device_values(const smlm_device_t *entry)
{
	const smlm_kind_t *kind = entry->kind;
	const uint32_t size = sizeof(int64_t);
	uint32_t bytes = 0;

	for (uint32_t i = 0; i < kind->parameter_count; i++)
		if (kind->parameters[i].sort == SMLM_SORT_STRING)
			bytes += (uint32_t)entry->admits[i].greatest;
	return (kind->parameter_count + (bytes + size - 1) / size);
}

/*
 * Copies the strings of a device of kind behind its values, which the entry
 * admits, so there is room.
 */
static void
copy_strings(const smlm_kind_t *kind, int64_t values[], const uint8_t *from)
{
	uint8_t *to = (uint8_t *)&values[kind->parameter_count];
	uint32_t bytes = 0;

	for (uint32_t i = 0; i < kind->parameter_count; i++)
		if (kind->parameters[i].sort == SMLM_SORT_STRING)
			bytes += (uint32_t)values[i];
	for (uint32_t i = 0; i < bytes; i++)
		to[i] = from[i];
}

const uint8_t *
smlm_held_strings(const smlm_held_t *held)
{
	const smlm_kind_t *kind = held->entry->kind;

	return (has_strings(kind) ?
	    (const uint8_t *)&held->parameters[kind->parameter_count] : NULL);
}

/*
 * The rows and the values of every place under the unit; false for more than a
 * count holds.
 */
static bool
unit_room(const smlm_board_t *board, uint32_t unit, uint32_t *rows,
    uint32_t *values)
{
	const smlm_device_t *device;
	uint32_t taken;

	*rows = 0;
	*values = 0;
	for (uint32_t i = 0; i < board->device_count; i++) {
		device = &board->devices[i];
		if (device->unit == unit &&
		    (ckd_add(rows, *rows, device->places) ||
		    ckd_mul(&taken, device->places, device_values(device)) ||
		    ckd_add(values, *values, taken)))
			return (false);
	}
	return (true);
}

/* Whether both units have a pin, and the same one first. */
static bool
same_first_pin(const smlm_unit_t *a, const smlm_unit_t *b)
{
#ifdef SMLM_BOUND_SEED_NO_PIN
	/* Seeded fault: units without a pin exclude each other too. */
	if (a->pin_count == 0 && b->pin_count == 0)
		return (true);
#endif
	return (a->pin_count != 0 && b->pin_count != 0 &&
	    a->pins[0] == b->pins[0]);
}

/* Whether no unit before this one has its first pin. */
static bool
leads(const smlm_board_t *board, uint32_t unit)
{
	for (uint32_t i = 0; i < unit; i++)
		if (same_first_pin(&board->units[i], &board->units[unit]))
			return (false);
	return (true);
}

/*
 * The most rows, and the most values, that one unit needs of those with the first
 * pin of the unit first, itself among them; it is the first of them.
 */
static bool
pin_room(const smlm_board_t *board, uint32_t first, uint32_t *rows,
    uint32_t *values)
{
	uint32_t unit_rows, unit_values;

	if (!unit_room(board, first, rows, values))
		return (false);
	for (uint32_t i = first + 1; i < board->unit_count; i++) {
		if (!same_first_pin(&board->units[i], &board->units[first]))
			continue;
		if (!unit_room(board, i, &unit_rows, &unit_values))
			return (false);
		if (unit_rows > *rows)
			*rows = unit_rows;
		if (unit_values > *values)
			*values = unit_values;
	}
	return (true);
}

/*
 * A pin has one unit, so of the units that share their first pin one alone is
 * bound.  A unit without a pin shares none.
 */
bool
smlm_bound_room(const smlm_board_t *board, uint32_t *rows, uint32_t *values)
{
	uint32_t most = 0, one, pin_rows, pin_values;

	*rows = 0;
	*values = 0;
	if (board == NULL)
		return (true);
	for (uint32_t i = 0; i < board->device_count; i++) {
		one = device_values(&board->devices[i]);
		if (one > most)
			most = one;
	}
	for (uint32_t i = 0; i < board->unit_count; i++) {
		if (!leads(board, i))
			continue;
		if (!pin_room(board, i, &pin_rows, &pin_values) ||
		    ckd_add(rows, *rows, pin_rows) ||
		    ckd_add(values, *values, pin_values))
			return (false);
	}
	return (!ckd_add(values, *values, most));
}

/* The start of a name that is longer than a copy holds, whose bytes say so. */
static void
copy_name(smlm_name_t *to, const uint8_t *from, uint32_t bytes)
{
	*to = (smlm_name_t){ .bytes = bytes <= SMLM_NAME_BYTES_MAX ? bytes :
	    SMLM_NAME_BYTES_MAX + 1 };
	for (uint32_t i = 0; i < bytes && i < SMLM_NAME_BYTES_MAX; i++)
		to->untrusted[i] = (char)from[i];
}

/* Whether the bytes asked for are those of name, which a zero byte ends. */
static bool
same_name(const smlm_name_t *asked, const char *name)
{
	uint32_t i;

	if (asked->bytes > SMLM_NAME_BYTES_MAX)
		return (false);
	for (i = 0; i < asked->bytes; i++)
		if (name[i] == '\0' || name[i] != asked->untrusted[i])
			return (false);
	return (name[i] == '\0');
}

static bool
share_pin(const smlm_unit_t *a, const smlm_unit_t *b)
{
	for (uint32_t i = 0; i < a->pin_count; i++)
		for (uint32_t j = 0; j < b->pin_count; j++)
			if (a->pins[i] == b->pins[j])
				return (true);
	return (false);
}

/* Whether unit is the firmware's own or has a pin of one that is. */
static bool
firmware_uses(const smlm_board_t *board, const smlm_unit_t *unit)
{
#ifdef SMLM_BOUND_SEED_FIRMWARE_UNIT
	/* Seeded fault: an app holds what the firmware uses. */
	return (board == NULL || unit == NULL);
#endif
	if (unit->firmware != 0)
		return (true);
	for (uint32_t i = 0; i < board->unit_count; i++)
		if (board->units[i].firmware != 0 &&
		    share_pin(&board->units[i], unit))
			return (true);
	return (false);
}

/*
 * Moves walk to the parameter of the identity that it is at or that comes next;
 * false where none does.
 */
static bool
at_identity(identity_t *walk)
{
	const smlm_kind_t *kind = walk->of->entry->kind;
	const int64_t *values = walk->of->parameters;

	while (walk->index < kind->parameter_count &&
	    kind->parameters[walk->index].identity == 0) {
		if (kind->parameters[walk->index].sort == SMLM_SORT_STRING)
			walk->string += (uint32_t)values[walk->index];
		walk->index++;
	}
	return (walk->index < kind->parameter_count);
}

/*
 * Whether two devices of one unit have one identity: the values of the
 * parameters that their kinds take it from, in their order, a string by its
 * length and its bytes.  A kind without such a parameter has none, and its
 * devices are told apart by their entries.
 */
static bool
same_identity(const bound_t *a, const bound_t *b)
{
	identity_t x = { .of = a }, y = { .of = b };
	uint32_t bytes, compared = 0, sort;
	bool more;

	for (;;) {
		more = at_identity(&x);
		if (at_identity(&y) != more)
			return (false);
		if (!more)
			return (compared != 0);
		sort = a->entry->kind->parameters[x.index].sort;
		if (sort != b->entry->kind->parameters[y.index].sort ||
		    a->parameters[x.index] != b->parameters[y.index])
			return (false);
		if (sort == SMLM_SORT_STRING) {
			bytes = (uint32_t)a->parameters[x.index];
#ifndef SMLM_BOUND_SEED_IDENTITY_OF_LENGTH
			/* Seeded fault: without this, the lengths alone are. */
			if (__builtin_memcmp(a->strings + x.string,
			    b->strings + y.string, bytes) != 0)
				return (false);
#endif
			x.string += bytes;
			y.string += bytes;
		}
		x.index++;
		y.index++;
		compared++;
	}
}

/*
 * How many there are to compare a device with: the rows that count, the first
 * bindings of the policy, and the rows of this load.
 */
static uint32_t
bound_count(const smlm_binding_load_t *load, uint32_t bindings)
{
	return (load->bound->count + bindings + load->rows);
}

/*
 * The one of them at at, or false for a row of this load that a binding of the
 * policy bound, which stands among the bindings already.
 */
static bool
bound_at(const smlm_binding_load_t *load, uint32_t bindings, uint32_t at,
    bound_t *out)
{
	const smlm_bound_t *bound = load->bound;
	const smlm_binding_t *binding;
	const smlm_held_t *row;
	uint32_t need;

	if (at >= bound->count && at - bound->count < bindings) {
		binding = &load->policy->bindings[at - bound->count];
		*out = (bound_t){ .entry = &bound->board->devices[binding->device],
		    .parameters = binding->parameters,
		    .strings = binding->strings,
		    .setting = binding->owner == SMLM_OWNER_APP,
		    .field = (const uint8_t *)binding->field,
		    .field_bytes = smlm_name_bytes(binding->field),
		    .holder = SMLM_HOLDER_THIS_APP, .need = SMLM_NONE };
		return (true);
	}
	if (at >= bound->count) {
		need = at - bound->count - bindings;
		row = &bound->rows[bound->count + need];
		if (row->binding != 0)
			return (false);
	} else {
		row = &bound->rows[at];
		need = 0;
		while (need < at && bound->rows[at - need - 1].app == row->app)
			need++;
	}
	*out = (bound_t){ .entry = row->entry, .parameters = row->parameters,
	    .strings = smlm_held_strings(row),
	    .setting = smlm_held_setting(row),
	    .field = row->field, .field_bytes = row->field_bytes, .need = need,
	    .holder = at < bound->count ? SMLM_HOLDER_APP : SMLM_HOLDER_THIS_APP,
	    .app = at < bound->count ? row->app : 0 };
	return (true);
}

/*
 * The places of entry that are taken.  Nothing gives one back but a load that
 * is refused whole, and they are taken in their order, so this is the number of
 * the first that is free.
 */
static uint32_t
places_taken(const smlm_binding_load_t *load, uint32_t bindings,
    const smlm_device_t *entry)
{
	uint32_t taken = 0;
	bound_t other;

	for (uint32_t i = 0; i < bound_count(load, bindings); i++)
		if (bound_at(load, bindings, i, &other) && other.entry == entry)
			taken++;
	return (taken);
}

/*
 * What keeps candidate from being bound beside the record with the first
 * bindings of the policy, with *holder one of those that do.
 */
static use_t
use_of(const smlm_binding_load_t *load, uint32_t bindings,
    const bound_t *candidate, bound_t *holder)
{
	const smlm_board_t *board = load->bound->board;
	const smlm_unit_t *unit = &board->units[candidate->entry->unit];
	const uint32_t count = bound_count(load, bindings);
	bound_t other;

	if (firmware_uses(board, unit)) {
		*holder = (bound_t){ .holder = SMLM_HOLDER_FIRMWARE };
		return (FIRMWARE_UNIT);
	}
#ifndef SMLM_BOUND_SEED_PIN_OF_TWO_UNITS
	/* Seeded fault: without this, two units have one pin. */
	for (uint32_t i = 0; i < count; i++)
		if (bound_at(load, bindings, i, &other) &&
		    other.entry->unit != candidate->entry->unit &&
		    share_pin(&board->units[other.entry->unit], unit)) {
			*holder = other;
			return (PIN_IN_USE);
		}
#endif
#ifndef SMLM_BOUND_SEED_PLACE_OF_TWO
	/* Seeded fault: without this, two needs hold one device. */
	if (places_taken(load, bindings, candidate->entry) >=
	    candidate->entry->places)
		for (uint32_t i = 0; i < count; i++)
			if (bound_at(load, bindings, i, &other) &&
			    other.entry == candidate->entry) {
				*holder = other;
				return (PLACES_TAKEN);
			}
#endif
#ifdef SMLM_BOUND_SEED_IDENTITY_OF_TWO
	/* Seeded fault: two devices have one address. */
	(void)same_identity;
#else
	for (uint32_t i = 0; i < count; i++)
		if (bound_at(load, bindings, i, &other) &&
		    other.entry->unit == candidate->entry->unit &&
		    same_identity(&other, candidate)) {
			*holder = other;
			return (IDENTITY_IN_USE);
		}
#endif
	return (FREE);
}

/* Completes *refusal, whose need and names are set. */
static void
refuse(smlm_device_refusal_t *refusal, uint32_t rule, const smlm_board_t *board,
    const smlm_device_t *entry, const bound_t *holder)
{
	refusal->rule = rule;
	refusal->entry = entry == NULL ? SMLM_NONE :
	    (uint32_t)(entry - board->devices);
	refusal->holder_entry = SMLM_NONE;
	if (holder == NULL)
		return;
	refusal->holder = holder->holder;
	if (holder->holder == SMLM_HOLDER_FIRMWARE)
		return;
	refusal->holder_app = holder->app;
	refusal->holder_need = holder->need;
	refusal->holder_setting = holder->setting;
	refusal->holder_entry = (uint32_t)(holder->entry - board->devices);
	copy_name(&refusal->holder_field, holder->field, holder->field_bytes);
}

bool
smlm_policy_stands(const smlm_binding_load_t *load,
    smlm_device_refusal_t *refusal)
{
	static const uint32_t rules[] = {
		[FIRMWARE_UNIT] = SMLM_RULE_FIRMWARE_UNIT_BOUND,
		[PIN_IN_USE] = SMLM_RULE_PIN_BOUND_TWICE,
		[PLACES_TAKEN] = SMLM_RULE_PLACES_EXCEEDED,
		[IDENTITY_IN_USE] = SMLM_RULE_IDENTITY_BOUND_TWICE,
	};
	const smlm_board_t *board = load->bound->board;
	const smlm_policy_t *policy = load->policy;
	const uint32_t entries = board == NULL ? 0 : board->device_count;
	const smlm_binding_t *b;
	bound_t candidate, holder;
	use_t use;

	*refusal = (smlm_device_refusal_t){ .rule = SMLM_RULE_NONE };
	if ((policy->bindings == NULL && policy->binding_count != 0) ||
	    (policy->entries == NULL && policy->entry_count != 0 &&
	    policy->entry_count != SMLM_EVERY_ENTRY)) {
		refuse(refusal, SMLM_RULE_BINDING_REFUSED, board, NULL, NULL);
		return (false);
	}
	for (uint32_t i = 0; i < policy->binding_count; i++) {
		b = &policy->bindings[i];
		refusal->need = i;
		refusal->setting = b->owner == SMLM_OWNER_APP;
		candidate = (bound_t){ .entry = b->device < entries ?
		    &board->devices[b->device] : NULL,
		    .parameters = b->parameters, .strings = b->strings };
		if (b->field != NULL)
			copy_name(&refusal->field, (const uint8_t *)b->field,
			    smlm_name_bytes(b->field));
		if (b->field == NULL || candidate.entry == NULL ||
		    b->parameter_count != candidate.entry->kind->parameter_count ||
		    (b->parameters == NULL && b->parameter_count != 0) ||
		    (b->strings == NULL &&
		    has_strings(candidate.entry->kind)) ||
		    smlm_device_value_refused(candidate.entry, b->parameters) !=
		    SMLM_NONE || !smlm_device_ends(candidate.entry, b->end)) {
			refuse(refusal, SMLM_RULE_BINDING_REFUSED, board,
			    candidate.entry, NULL);
			return (false);
		}
		use = use_of(load, i, &candidate, &holder);
		if (use != FREE) {
			refuse(refusal, rules[use], board, candidate.entry,
			    &holder);
			return (false);
		}
	}
	return (true);
}

/* Whether policy lets the app's requests name the entry of number device. */
static bool
may_name(const smlm_policy_t *policy, uint32_t device)
{
	if (policy->entry_count == SMLM_EVERY_ENTRY)
		return (true);
#ifdef SMLM_BOUND_SEED_NAMES_ANY_ENTRY
	/* Seeded fault: a request is looked up in the whole table. */
	return (true);
#endif
	for (uint32_t i = 0; i < policy->entry_count; i++)
		if (policy->entries[i] == device)
			return (true);
	return (false);
}

/*
 * The entry of the name that refusal holds, of kind, or NULL with *refusal
 * complete: its entry is then one that the board has and the app may not name.
 */
static const smlm_device_t *
asked_entry(const smlm_binding_load_t *load, const smlm_kind_t *kind,
    smlm_device_refusal_t *refusal)
{
	const smlm_board_t *board = load->bound->board;
	const uint32_t entries = board == NULL ? 0 : board->device_count;
	const smlm_device_t *entry = NULL;

	/* A name stands once with one kind. */
	for (uint32_t i = 0; i < entries; i++)
		if (board->devices[i].kind == kind &&
		    same_name(&refusal->asked, board->devices[i].name))
			entry = &board->devices[i];
	if (entry != NULL &&
	    may_name(load->policy, (uint32_t)(entry - board->devices)))
		return (entry);
	refuse(refusal, SMLM_RULE_REQUEST_FINDS_NO_ENTRY, board, entry, NULL);
	return (NULL);
}

bool
smlm_binding_names(const smlm_binding_t *binding, const smlm_ask_t *ask)
{
	uint32_t at;

#ifndef SMLM_BOUND_SEED_ANY_OWNER
	/* Seeded fault: without this, it is of every need of its name. */
	if (binding->owner != ask->owner)
		return (false);
#endif
	/* A zero byte inside the need's name never matches. */
	for (at = 0; at < ask->field_bytes; at++)
		if (binding->field[at] == '\0' ||
		    (uint8_t)binding->field[at] != ask->field[at])
			return (false);
	return (binding->field[at] == '\0');
}

/* What policy binds to the need asked, or NULL. */
static const smlm_binding_t *
binding_of(const smlm_policy_t *policy, const smlm_ask_t *ask)
{
	for (uint32_t i = 0; i < policy->binding_count; i++)
		if (smlm_binding_names(&policy->bindings[i], ask))
			return (&policy->bindings[i]);
	return (NULL);
}

/* Gives the next row of the load to candidate at place, with its end policy. */
static void
take_row(smlm_binding_load_t *load, const smlm_ask_t *ask,
    const bound_t *candidate, uint32_t place, uint32_t end, uint32_t binding)
{
	const smlm_device_t *entry = candidate->entry;
	smlm_bound_t *bound = load->bound;

	bound->rows[bound->count + load->rows++] = (smlm_held_t){
		.entry = entry,
		/* The table's checks bound the product. */
		.state = place == 0 ? entry->state :
		    (uint8_t *)entry->state + (size_t)place * entry->place_bytes,
		.ready = entry->ready == NULL ? NULL : &entry->ready[place],
		.parameters = candidate->parameters,
		.field = ask->field,
		.place = (uint16_t)place,
		.end = (uint8_t)end,
		.field_bytes = (uint8_t)(ask->field_bytes <= SMLM_NAME_BYTES_MAX ?
		    ask->field_bytes : SMLM_NAME_BYTES_MAX + 1),
		.binding = binding,
		.app = load->app,
		.policy = binding != 0,
	};
	load->values += device_values(entry);
}

/* Binds the need asked by b, which stands already and is not judged again. */
static bool
bind_by_policy(smlm_binding_load_t *load, const smlm_ask_t *ask,
    const smlm_binding_t *b, smlm_device_refusal_t *refusal)
{
	const smlm_board_t *board = load->bound->board;
	const uint32_t before = (uint32_t)(b - load->policy->bindings);
	/* Without the rows of this load, which its requests came to later. */
	const smlm_binding_load_t first = { .bound = load->bound,
	    .policy = load->policy };
	int64_t *values = &load->bound->values[load->bound->value_count +
	    load->values];
	bound_t candidate = { .entry = &board->devices[b->device],
	    .parameters = values };

	if (candidate.entry->kind != ask->kind) {
		refuse(refusal, SMLM_RULE_BINDING_OF_ANOTHER_KIND, board,
		    candidate.entry, NULL);
		return (false);
	}
#ifndef SMLM_BOUND_SEED_BINDING_SERVES_TWO
	/*
	 * Two needs have one name only in an image that has changed since it was
	 * judged.  Seeded fault: without this, both are of one place, and the
	 * record grows past the table's.
	 */
	for (uint32_t i = 0; i < load->rows; i++)
		if (load->bound->rows[load->bound->count + i].binding ==
		    before + 1) {
			refuse(refusal, SMLM_RULE_BINDING_WITHOUT_NEED, board,
			    candidate.entry, NULL);
			return (false);
		}
#endif
	for (uint32_t i = 0; i < b->parameter_count; i++)
		values[i] = b->parameters[i];
	/* The host may have changed them since, and a length bounds a copy. */
	if (smlm_device_value_refused(candidate.entry, values) != SMLM_NONE) {
		for (uint32_t i = 0; i < b->parameter_count; i++)
			values[i] = 0;
		refuse(refusal, SMLM_RULE_BINDING_REFUSED, board,
		    candidate.entry, NULL);
		return (false);
	}
	copy_strings(ask->kind, values, b->strings);
	take_row(load, ask, &candidate,
	    places_taken(&first, before, candidate.entry), b->end, before + 1);
	return (true);
}

/*
 * The value at index of a request: a signed number of 64 bits, or the length of
 * a string where the kind has one there.  No entry admits what a request states
 * of the other sort: a number in a string's place, -1 here, or a string in a
 * number's, which is past 32 bits.
 */
static int64_t
value_at(const smlm_ask_t *ask, uint32_t index)
{
	const uint8_t *at = ask->values +
	    (size_t)index * SMLM_IMAGE_REQUEST_VALUE_SIZE;
	const uint32_t low = smlm_load_le(at + SMLM_IMAGE_REQUEST_VALUE_LOW_OFFSET,
	    SMLM_IMAGE_REQUEST_VALUE_LOW_SIZE);
	const uint32_t high = smlm_load_le(at +
	    SMLM_IMAGE_REQUEST_VALUE_HIGH_OFFSET, SMLM_IMAGE_REQUEST_VALUE_HIGH_SIZE);

	if (ask->kind->parameters[index].sort == SMLM_SORT_STRING)
		return (high == SMLM_IMAGE_STRING_VALUE ? (int64_t)low : -1);
	return ((int64_t)((uint64_t)high << 32 | low));
}

/*
 * Copies what a request states to values, which have room for a device of
 * entry: its values, each judged as it was copied, and then its strings.
 * Returns the first that the entry does not admit, or SMLM_NONE.  The lengths
 * are held to the bytes that the request has, since the image may have changed.
 */
static uint32_t
asked_values(const smlm_ask_t *ask, const smlm_device_t *entry,
    int64_t values[])
{
	const smlm_kind_t *kind = ask->kind;
	uint32_t left = ask->strings_bytes, value;

	for (uint32_t i = 0; i < kind->parameter_count; i++)
		values[i] = i < ask->value_count ? value_at(ask, i) :
		    kind->parameters[i].least;
	value = smlm_device_value_refused(entry, values);
	if (value != SMLM_NONE)
		return (value);
	for (uint32_t i = 0; i < kind->parameter_count; i++) {
		if (kind->parameters[i].sort != SMLM_SORT_STRING)
			continue;
		if (values[i] > left)
			return (i);
		left -= (uint32_t)values[i];
	}
	copy_strings(kind, values, ask->strings);
	return (SMLM_NONE);
}

/*
 * Binds the need asked by its request, whose values go to values: the record has
 * room there for those of one device more than it holds.
 */
static bool
bind_by_request(smlm_binding_load_t *load, const smlm_ask_t *ask,
    int64_t values[], smlm_device_refusal_t *refusal)
{
	static const uint32_t rules[] = {
		[FIRMWARE_UNIT] = SMLM_RULE_FIRMWARE_UNIT_REQUESTED,
		[PIN_IN_USE] = SMLM_RULE_REQUESTED_PIN_IN_USE,
		[PLACES_TAKEN] = SMLM_RULE_REQUESTED_PLACES_TAKEN,
		[IDENTITY_IN_USE] = SMLM_RULE_REQUESTED_IDENTITY_IN_USE,
	};
	const smlm_board_t *board = load->bound->board;
	const uint32_t bindings =
#ifndef SMLM_BOUND_SEED_POLICY_COMES_LATER
	    load->policy->binding_count;
#else
	    /* Seeded fault: a request is not held against policy's bindings. */
	    0;
#endif
	const smlm_kind_t *kind = ask->kind;
	uint32_t value;
	bound_t candidate, holder;
	use_t use;

	copy_name(&refusal->asked, ask->name, ask->name_bytes);
	candidate = (bound_t){ .entry = asked_entry(load, kind, refusal),
	    .parameters = values };
	if (candidate.entry == NULL)
		return (false);
#ifndef SMLM_BOUND_SEED_COUNT_OF_IMAGE
	/* Seeded fault: without this, the image says how many values there are. */
	if (ask->value_count != kind->parameter_count) {
		refusal->value = SMLM_NONE;
		refuse(refusal, SMLM_RULE_REQUESTED_VALUE_REFUSED, board,
		    candidate.entry, NULL);
		return (false);
	}
#endif
	value = asked_values(ask, candidate.entry, values);
	candidate.strings = (const uint8_t *)&values[kind->parameter_count];
	if (value != SMLM_NONE) {
		refusal->value = value;
		refuse(refusal, SMLM_RULE_REQUESTED_VALUE_REFUSED, board,
		    candidate.entry, NULL);
		return (false);
	}
	if (!smlm_device_ends(candidate.entry, ask->end)) {
		refuse(refusal, SMLM_RULE_REQUESTED_END_REFUSED, board,
		    candidate.entry, NULL);
		return (false);
	}
	use = use_of(load, bindings, &candidate, &holder);
	if (use != FREE) {
		refuse(refusal, rules[use], board, candidate.entry, &holder);
		return (false);
	}
	take_row(load, ask, &candidate,
	    places_taken(load, bindings, candidate.entry), ask->end, 0);
	return (true);
}

bool
smlm_need_binds(smlm_binding_load_t *load, const smlm_ask_t *ask,
    smlm_device_refusal_t *refusal)
{
	const smlm_binding_t *binding = binding_of(load->policy, ask);
	int64_t *values;
	uint32_t count;

	*refusal = (smlm_device_refusal_t){ .need = load->rows,
	    .setting = ask->owner == SMLM_OWNER_APP };
	copy_name(&refusal->field, ask->field, ask->field_bytes);
	if (binding != NULL)
		return (bind_by_policy(load, ask, binding, refusal));
	if (ask->has_request) {
		values = &load->bound->values[load->bound->value_count +
		    load->values];
		if (bind_by_request(load, ask, values, refusal))
			return (true);
		/*
		 * Its values are forgotten.  A kind of no entry here has none,
		 * and the record has no room for them.  Seeded fault: they are
		 * forgotten all the same, past the record's end.
		 */
#ifndef SMLM_BOUND_SEED_FORGETS_ANY_KIND
		if (refusal->entry == SMLM_NONE)
			return (false);
		count = device_values(
		    &load->bound->board->devices[refusal->entry]);
#else
		count = ask->kind->parameter_count;
#endif
		for (uint32_t i = 0; i < count; i++)
			values[i] = 0;
		return (false);
	}
	refuse(refusal, SMLM_RULE_NEED_UNBOUND, load->bound->board, NULL, NULL);
	return (false);
}

void
smlm_need_refused(const smlm_ask_t *ask, uint32_t need, uint32_t rule,
    smlm_device_refusal_t *refusal)
{
	*refusal = (smlm_device_refusal_t){ .need = need,
	    .setting = ask->owner == SMLM_OWNER_APP };
	copy_name(&refusal->field, ask->field, ask->field_bytes);
	refuse(refusal, rule, NULL, NULL, NULL);
}

/* The row of the device in force at index, below the count of them. */
static uint32_t
row_in_force(const in_force_t *of, uint32_t index)
{
	const smlm_held_t *rows = of->load->bound->rows;
	uint32_t row = 0;

	while (rows[row].entry->unit != of->unit || index-- != 0)
		row++;
	return (row);
}

static uint32_t
count_in_force(const in_force_t *of)
{
	const smlm_bound_t *bound = of->load->bound;
	uint32_t count = 0;

	for (uint32_t row = 0; row < bound->count + of->load->rows; row++)
		count += bound->rows[row].entry->unit == of->unit;
	return (count);
}

/* What a check of a unit reads its bindings by. */
static void
binding_in_force(const void *of, uint32_t index, smlm_unit_binding_t *out)
{
	const in_force_t *in_force = of;
	const smlm_held_t *held =
	    &in_force->load->bound->rows[row_in_force(in_force, index)];

	*out = (smlm_unit_binding_t){ .entry = held->entry,
	    .parameters = held->entry->kind->parameter_count == 0 ? NULL :
	    held->parameters,
	    .strings = smlm_held_strings(held), .end = held->end,
	    .app = held->app, .policy = held->policy,
	    .setting = smlm_held_setting(held) };
}

bool
smlm_units_fit(const smlm_binding_load_t *load, smlm_device_refusal_t *refusal)
{
	const smlm_bound_t *bound = load->bound;
	const smlm_board_t *board = bound->board;
	const uint32_t units = board == NULL ? 0 : board->unit_count;
	in_force_t of = { .load = load };
	smlm_unit_bindings_t bindings = { .at = binding_in_force, .of = &of };
	const smlm_held_t *held;
	uint32_t answer, index, last, row;

	for (of.unit = 0; of.unit < units; of.unit++) {
		bindings.count = count_in_force(&of);
		if (board->units[of.unit].check == NULL || bindings.count == 0)
			continue;
		/*
		 * The rows of the load are the last ones, if it has any here.
		 */
		last = row_in_force(&of, bindings.count - 1);
		if (last < bound->count)
			continue;
		index = bindings.count - 1;
		answer = board->units[of.unit].check(&bindings, &index);
		if (answer == 0)
			continue;
		/*
		 * One that names no binding of the load is taken for the last.
		 */
		row = index < bindings.count ? row_in_force(&of, index) : last;
		if (row < bound->count)
			row = last;
		held = &bound->rows[row];
		*refusal = (smlm_device_refusal_t){ .need = row - bound->count,
		    .setting = smlm_held_setting(held), .check = answer };
		copy_name(&refusal->field, held->field, held->field_bytes);
		refuse(refusal, SMLM_RULE_UNIT_CHECK_REFUSED, board,
		    held->entry, NULL);
		return (false);
	}
	return (true);
}

void
smlm_binding_refused(const smlm_binding_load_t *load, uint32_t binding,
    uint32_t rule, smlm_device_refusal_t *refusal)
{
	const smlm_binding_t *b = &load->policy->bindings[binding];
	const smlm_board_t *board = load->bound->board;

	*refusal = (smlm_device_refusal_t){ .need = binding,
	    .setting = b->owner == SMLM_OWNER_APP };
	copy_name(&refusal->field, (const uint8_t *)b->field,
	    smlm_name_bytes(b->field));
	refuse(refusal, rule, board, &board->devices[b->device], NULL);
}

void
smlm_bound_commit(const smlm_binding_load_t *load)
{
	smlm_bound_t *bound = load->bound;

	bound->count += load->rows;
	bound->value_count += load->values;
}

void
smlm_bound_drop(const smlm_binding_load_t *load)
{
	smlm_bound_t *bound = load->bound;

#ifdef SMLM_BOUND_SEED_NOT_GIVEN_BACK
	/* Seeded fault: a refused load keeps what its requests took. */
	smlm_bound_commit(load);
	return;
#endif
	for (uint32_t i = 0; i < load->rows; i++)
		bound->rows[bound->count + i] = (smlm_held_t){ .entry = NULL };
	for (uint32_t i = load->values; i-- > 0;)
		bound->values[bound->value_count + i] = 0;
}
