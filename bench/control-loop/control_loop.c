/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * control-loop: the speed and current controllers of a motor, over a
 * simulated motor.
 *
 * Usage: control-loop [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 48040, or the first result that
 * differs from it, and exits 0 only when every run gave the check value. One
 * iteration runs 2,000 ticks and takes a checksum of the speed at each.
 */

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 48040 };

/* Quantities are fixed-point numbers with 16 fraction bits. */
enum { ONE = 65536 };

/* The product, rounded toward minus infinity. */
static int32_t
mul(int32_t a, int32_t b)
{
	return (int32_t)(((int64_t)a * b) >> 16);
}

/* n over a positive d, rounded toward minus infinity. */
static int32_t
floor_div(int32_t n, int32_t d)
{
	return n / d - (n % d < 0);
}

static int32_t
clamp(int32_t low, int32_t high, int32_t x)
{
	return x < low ? low : x > high ? high : x;
}

typedef struct gains {
	int32_t kp, ki, limit;
} gains_t;

/*
 * A proportional-integral controller with its output limited to -limit to
 * limit. The integral stops growing while the output is at its limit
 * (anti-windup).
 */
static int32_t
control(const gains_t *gains, int32_t error, int32_t *integral)
{
	int32_t next = *integral + mul(gains->ki, error);
	int32_t wanted = mul(gains->kp, error) + next;
	int32_t output = clamp(-gains->limit, gains->limit, wanted);

	if (output == wanted)
		*integral = next;
	return output;
}

static const gains_t speed_gains = { 2 * ONE, ONE / 64, 4 * ONE };
static const gains_t current_gains = { ONE, ONE / 8, 8 * ONE };

typedef struct motor {
	int32_t current, speed;
} motor_t;

/*
 * The motor, one tick of a millisecond: its winding's current follows the
 * voltage left after resistance and back EMF, and its shaft's speed the
 * torque left after friction and load.
 */
static void
motor_tick(motor_t *m, int32_t voltage, int32_t load)
{
	int32_t drop = mul(m->current, ONE / 2) + mul(m->speed, ONE / 20);
	int32_t torque = mul(m->current, ONE / 5) - mul(m->speed, ONE / 500) -
	    load;

	m->current += mul(voltage - drop, ONE / 4);
	m->speed += mul(torque, ONE / 2);
}

/*
 * The target speed at a tick: a ramp up, a hold, a ramp down through zero
 * and a hold in reverse.
 */
static int32_t
target(int tick)
{
	if (tick < 400)
		return ONE / 4 * tick;
	if (tick < 1000)
		return 100 * ONE;
	if (tick < 1600)
		return 100 * ONE - (tick - 1000) * (ONE / 4);
	return -50 * ONE;
}

static int32_t
load(int tick)
{
	return tick >= 600 && tick < 800 ? ONE / 2 : 0;
}

typedef struct state {
	motor_t motor;
	int32_t measured, current_target;
	int32_t speed_integral, current_integral;
} state_t;

/*
 * One tick: the speed is filtered, the speed loop runs every tenth tick and
 * sets the current loop's target, and the current loop sets the voltage.
 */
static void
step(int tick, state_t *s)
{
	int32_t voltage;

	s->measured += floor_div(s->motor.speed - s->measured, 4);
	if (tick % 10 == 0)
		s->current_target = control(&speed_gains,
		    target(tick) - s->measured, &s->speed_integral);
	voltage = control(&current_gains,
	    s->current_target - s->motor.current, &s->current_integral);
	motor_tick(&s->motor, voltage, load(tick));
}

/* The number of ticks, read anew by every iteration. */
static volatile int ticks = 2000;

/* Runs the ticks; the answer is a checksum of the speed at each. */
static int
benchmark(void)
{
	state_t state = { 0 };
	int sum = 0;

	for (int tick = 0, end = ticks; tick < end; tick++) {
		step(tick, &state);
		sum = (sum * 31 + state.motor.speed) % 65521;
		if (sum < 0)
			sum += 65521;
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
		fprintf(stderr, "usage: control-loop [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
