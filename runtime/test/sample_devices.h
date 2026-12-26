/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of kinds of the tests, with the needs that name them: a pin, a bus
 * whose calls have every count of words that a call may have, beside a take, a
 * kind of one operation at the dearest price, and a note, told apart by a
 * string of bytes, which may be a setting.
 */

#ifndef SMLM_SAMPLE_DEVICES_H
#define SMLM_SAMPLE_DEVICES_H

#include "container_samples.h"
#include "smlm_isa.h"
#include "smlmicro.h"

enum { PIN, BUS, SLOW, NOTE, SAMPLE_KINDS };

/* The operations of the bus. */
enum { BUS_ALL, BUS_READ, BUS_POKE, BUS_TAKE, BUS_PREFIX, BUS_FILL, BUS_OPERATIONS };

#define	PIN_BYTES	{ 'p', 'i', 'n', 0, 1, 2, 3, 4 }
#define	BUS_BYTES	{ 'b', 'u', 's', 0, 1, 2, 3, 4 }
#define	SLOW_BYTES	{ 'p', 'i', 'n', 0, 1, 2, 3, 5 }
#define	NOTE_BYTES	{ 'n', 'o', 't', 'e', 1, 2, 3, 4 }

static const smlm_operation_t pin_operations[] = {
	{ .arguments = 1, .results = 0, .units = 1 } };
static const smlm_operation_t bus_operations[] = {
	{ .arguments = 3, .results = 2, .units = 5 },
	{ .arguments = 0, .results = 2, .units = 0 },
	{ .arguments = 0, .results = 0, .units = 2 },
	{ .arguments = 0, .results = 2, .form = SMLM_FORM_TAKE, .units = 2 },
	{ .arguments = 3, .results = 1, .form = SMLM_FORM_TAKE_PREFIX,
	    .units = 13 },
	{ .arguments = 1, .results = 1, .form = SMLM_FORM_FILL, .units = 4 } };
static const smlm_operation_t slow_operations[] = {
	{ .arguments = 1, .results = 1, .units = SMLM_ISA_DEVICE_UNITS_MAX } };

static const smlm_parameter_t bus_parameters[] = {
	{ .least = 8, .greatest = 119, .identity = 1 },
	{ .least = -1, .greatest = -1 } };
static const smlm_parameter_t note_parameters[] = {
	{ .least = 1, .greatest = 20 },
	{ .least = 0, .greatest = 16, .identity = 1,
	    .sort = SMLM_SORT_STRING } };

static const smlm_kind_t sample_kinds[SAMPLE_KINDS] = {
	[PIN] = { .operations = pin_operations, .operation_count = 1,
	    .end_count = 4, .identification = PIN_BYTES },
	[BUS] = { .operations = bus_operations,
	    .operation_count = BUS_OPERATIONS, .parameters = bus_parameters,
	    .parameter_count = 2, .end_count = 1,
	    .identification = BUS_BYTES },
	[SLOW] = { .operations = slow_operations, .operation_count = 1,
	    .end_count = 1, .identification = SLOW_BYTES },
	[NOTE] = { .operations = pin_operations, .operation_count = 1,
	    .parameters = note_parameters, .parameter_count = 2,
	    .end_count = 1, .identification = NOTE_BYTES, .setting = 1 } };

/* The numbers of every end policy that a kind here has at most. */
static const uint8_t sample_ends[] = { 1, 2, 3, 4 };

/* A driver that lends nothing. */
static inline uint64_t
sample_open(void *state, uint32_t first, uint32_t second, uint32_t third,
    smlm_lent_t *lent)
{
	(void)state;
	(void)first;
	(void)second;
	(void)third;
	(void)lent;
	return (1);
}

static inline void
sample_close(void *state, uint32_t taken)
{
	(void)state;
	(void)taken;
}

static inline void
sample_discard(void *state)
{
	(void)state;
}

/* The functions of the bus's operations that are no calls. */
#ifndef SAMPLE_SCOPES
#define	SAMPLE_SCOPES	{ .open = sample_open, .close = sample_close }
#endif
#ifndef SAMPLE_FILL
#define	SAMPLE_FILL	{ sample_open, sample_close, sample_discard }
#endif
static const smlm_scope_t sample_scopes[BUS_OPERATIONS] = {
	[BUS_TAKE] = SAMPLE_SCOPES,
	[BUS_PREFIX] = SAMPLE_SCOPES,
	[BUS_FILL] = SAMPLE_FILL };

/*
 * An entry of a board's table, on the first unit and with no place, which admits
 * the first end policies of its kind, as many as admitted says; a parameter is
 * what the caller adds, as it does the places.
 */
#define	SAMPLE_DEVICE(row, printed, driver, configures, resets, at, admitted) \
	.kind = &sample_kinds[(row)], .name = (printed),		\
	    .calls = (driver), .configure = (configures),		\
	    .reset = (resets), .state = (at), .ends = sample_ends,	\
	    .scopes = sample_scopes,					\
	    .end_count = (admitted)

/* What a bus's entry admits, all that its kind does, and one bus's values. */
static const smlm_range_t bus_admits[] = { { 8, 119 }, { -1, -1 } };
static const int64_t bus_values[] = { 8, -1 };

/* What a note's entry admits: less than the kind does. */
static const smlm_range_t note_admits[] = { { 1, 20 }, { 1, 5 } };

/* The binding of the need field of the class to an entry, and to a bus. */
#define	BIND(need, class, entry)					\
	{ .field = (need), .owner = (class), .device = (entry), .end = 1 }
#define	BIND_BUS(need, class, entry)					\
	{ .field = (need), .owner = (class), .device = (entry),	\
	    .parameters = bus_values, .parameter_count = 2, .end = 1 }

#endif /* !SMLM_SAMPLE_DEVICES_H */
