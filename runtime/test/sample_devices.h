/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of kinds of the tests, with the needs that name them: a pin, a bus
 * whose calls have every count of words that a call may have, beside a take, and a kind
 * of one operation at the dearest price.
 */

#ifndef SMLM_SAMPLE_DEVICES_H
#define SMLM_SAMPLE_DEVICES_H

#include "container_samples.h"
#include "smlm_isa.h"
#include "smlmicro.h"

enum { PIN, BUS, SLOW, SAMPLE_KINDS };

/* The operations of the bus. */
enum { BUS_ALL, BUS_READ, BUS_POKE, BUS_TAKE, BUS_OPERATIONS };

#define	PIN_BYTES	{ 'p', 'i', 'n', 0, 1, 2, 3, 4 }
#define	BUS_BYTES	{ 'b', 'u', 's', 0, 1, 2, 3, 4 }
#define	SLOW_BYTES	{ 'p', 'i', 'n', 0, 1, 2, 3, 5 }

static const smlm_operation_t pin_operations[] = {
	{ .arguments = 1, .results = 0, .units = 1 } };
static const smlm_operation_t bus_operations[] = {
	{ .arguments = 3, .results = 2, .units = 5 },
	{ .arguments = 0, .results = 2, .units = 0 },
	{ .arguments = 0, .results = 0, .units = 2 },
	{ .arguments = 0, .results = 2, .form = SMLM_FORM_TAKE, .units = 2 } };
static const smlm_operation_t slow_operations[] = {
	{ .arguments = 1, .results = 1, .units = SMLM_ISA_DEVICE_UNITS_MAX } };

static const smlm_parameter_t bus_parameters[] = {
	{ .least = 8, .greatest = 119, .identity = 1 },
	{ .least = -1, .greatest = -1 } };

static const smlm_kind_t sample_kinds[SAMPLE_KINDS] = {
	[PIN] = { .operations = pin_operations, .operation_count = 1,
	    .end_count = 4, .identification = PIN_BYTES },
	[BUS] = { .operations = bus_operations,
	    .operation_count = BUS_OPERATIONS, .parameters = bus_parameters,
	    .parameter_count = 2, .end_count = 1,
	    .identification = BUS_BYTES },
	[SLOW] = { .operations = slow_operations, .operation_count = 1,
	    .end_count = 1, .identification = SLOW_BYTES } };

#endif /* !SMLM_SAMPLE_DEVICES_H */
