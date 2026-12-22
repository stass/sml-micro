/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * charger: a battery charger's state machine, over a simulated cell.
 *
 * Usage: charger [ITERATIONS]. Runs the benchmark ITERATIONS times (default
 * 1), prints the check value 56230, or the first result that differs from
 * it, and exits 0 only when every run gave the check value. One iteration
 * runs 4,000 ticks and takes a checksum of the state and the voltage at
 * each.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 56230 };

/*
 * A charger for one lithium cell. A tick is a second; voltages are in
 * millivolts, currents in milliamperes and temperatures in degrees Celsius.
 */

/* The states a checksum numbers, each fault one of its own. */
typedef enum {
	UNPLUGGED, PRECHARGE, CONSTANT_CURRENT, CONSTANT_VOLTAGE, FULL,
	TOO_HOT, TOO_COLD, TIMEOUT, OVERVOLTAGE
} kind_t;

typedef struct state {
	kind_t kind;
	/*
	 * PRECHARGE and CONSTANT_CURRENT: the tick it began.
	 * CONSTANT_VOLTAGE: the ticks the current has been low.
	 * A fault: the ticks until it is tried again.
	 */
	int ticks;
} state_t;

typedef struct reading {
	bool plugged;
	int voltage, current, temperature;
} reading_t;

/* The current a state asks for, at the cell's voltage without a current. */
static int
setpoint(kind_t kind, int voltage)
{
	switch (kind) {
	case PRECHARGE:
		return 50;
	case CONSTANT_CURRENT:
		return 500;
	case CONSTANT_VOLTAGE:
		return voltage < 4220 ? (4220 - voltage) * 5 : 0;
	default:
		return 0;
	}
}

static state_t
begin(int tick, int voltage)
{
	return (state_t){ voltage < 3000 ? PRECHARGE : CONSTANT_CURRENT, tick };
}

/* The state after a tick with its reading. */
static state_t
step(int tick, state_t state, const reading_t *r)
{
	bool hot = r->temperature > 45;
	bool cold = r->temperature < 0;
	state_t outside = { hot ? TOO_HOT : TOO_COLD, 60 };

	if (!r->plugged)
		return (state_t){ UNPLUGGED, 0 };
	switch (state.kind) {
	case UNPLUGGED:
		return begin(tick, r->voltage);
	case FULL:
		return r->voltage < 4050 ?
		    (state_t){ CONSTANT_CURRENT, tick } : state;
	case TOO_HOT:
	case TOO_COLD:
	case TIMEOUT:
	case OVERVOLTAGE:
		if (state.ticks > 0)
			return (state_t){ state.kind, state.ticks - 1 };
		return hot || cold ? outside : begin(tick, r->voltage);
	default:
		break;
	}
	if (hot || cold)
		return outside;
	if (r->voltage > 4300)
		return (state_t){ OVERVOLTAGE, 600 };
	switch (state.kind) {
	case PRECHARGE:
		if (r->voltage >= 3000)
			return (state_t){ CONSTANT_CURRENT, tick };
		return tick - state.ticks > 1200 ?
		    (state_t){ TIMEOUT, 300 } : state;
	case CONSTANT_CURRENT:
		if (r->voltage >= 4200)
			return (state_t){ CONSTANT_VOLTAGE, 0 };
		return tick - state.ticks > 3600 ?
		    (state_t){ TIMEOUT, 300 } : state;
	default:
		if (r->current >= 60)
			return (state_t){ CONSTANT_VOLTAGE, 0 };
		return state.ticks == 30 ? (state_t){ FULL, 0 } :
		    (state_t){ CONSTANT_VOLTAGE, state.ticks + 1 };
	}
}

/*
 * A switch input whose change counts once it has read the same three times
 * running.
 */
typedef struct debounced {
	bool level;
	int count;
} debounced_t;

static void
debounce(debounced_t *d, bool raw)
{
	if (raw == d->level)
		d->count = 0;
	else if (d->count == 2)
		*d = (debounced_t){ raw, 0 };
	else
		d->count++;
}

/*
 * The cell's voltage, from its charge in milliampere seconds and the
 * current that flows.
 */
static int
cell_voltage(int charge, int current)
{
	int rest;

	if (charge < 40000)
		rest = 2700 + charge / 100;
	else if (charge < 1000000)
		rest = 3100 + (charge - 40000) / 960;
	else
		rest = 4100 + (charge - 1000000) / 2000;
	return rest + current / 10;
}

/*
 * The world outside: a plug that bounces, is loose for some ticks and is
 * out for a minute, a warm spell, and a load that drains the cell while the
 * charger is unplugged.
 */
static bool
plug_at(int tick)
{
	if (tick < 10)
		return tick % 2 == 1;
	if (tick >= 2500 && tick < 2560)
		return tick % 7 == 0;
	return tick != 700 && tick != 1500 && tick != 1501;
}

static int
temperature_at(int tick)
{
	return tick >= 900 && tick < 1000 ? 47 : 20 + tick % 5;
}

/* The number of ticks, read anew by every iteration. */
static volatile int ticks = 4000;

/*
 * Charges a nearly empty cell; the answer is a checksum of the state and
 * the voltage at each tick.
 */
static int
benchmark(void)
{
	state_t state = { UNPLUGGED, 0 };
	debounced_t plug = { false, 0 };
	int charge = 10000;
	int sum = 0;

	for (int tick = 0, end = ticks; tick < end; tick++) {
		reading_t r;

		debounce(&plug, plug_at(tick));
		r.plugged = plug.level;
		r.current = setpoint(state.kind, cell_voltage(charge, 0));
		r.voltage = cell_voltage(charge, r.current);
		r.temperature = temperature_at(tick);
		state = step(tick, state, &r);
		charge += r.current - (plug.level ? 0 : 200);
		if (charge < 0)
			charge = 0;
		sum = (sum * 31 + (int)state.kind * 4096 + r.voltage) % 65521;
	}
	return sum;
}

/*
 * The iteration count: the one argument, a decimal from 1 to INT_MAX, or
 * 1 without one; 0 for anything else, which main refuses.
 */
static int
count_argument(int argc, char *argv[])
{
	char *end;
	long n;

	if (argc == 1)
		return 1;
	if (argc != 2)
		return 0;
	errno = 0;
	n = strtol(argv[1], &end, 10);
	if (errno != 0 || end == argv[1] || *end != '\0' || n < 1 ||
	    n > INT_MAX)
		return 0;
	return (int)n;
}

int
main(int argc, char *argv[])
{
	int iterations = count_argument(argc, argv);
	int result = CHECK;

	if (iterations == 0) {
		fprintf(stderr, "usage: charger [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
