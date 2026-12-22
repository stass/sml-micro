/*
 * A fluid simulation by the Navier-Stokes equations, ported from Octane's
 * navier-stokes.js.
 *
 * Copyright 2013 the V8 project authors. All rights reserved.
 * Copyright 2009 Oliver Hunt <http://nerget.com>
 *
 * Permission is hereby granted, free of charge, to any person
 * obtaining a copy of this software and associated documentation
 * files (the "Software"), to deal in the Software without
 * restriction, including without limitation the rights to use,
 * copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following
 * conditions:
 *
 * The above copyright notice and this permission notice shall be
 * included in all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
 * EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
 * OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
 * NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
 * HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
 * WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
 * OTHER DEALINGS IN THE SOFTWARE.
 *
 * Usage: navier_stokes [ITERATIONS]. Simulates FRAMES steps from a fluid at
 * rest, ITERATIONS times (default 1), prints the check value 913, or the
 * first result that differs from it, and exits 0 only when every run gave the
 * check value, which is a checksum of the densities.
 */

#include <errno.h>
#include <limits.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

/* A fused multiply-add would round otherwise than the SMLMicro program. */
#pragma STDC FP_CONTRACT OFF

enum { CHECK = 913 };

/*
 * The grid is SIZE by SIZE cells inside a border of one cell; a relaxation
 * goes over it RELAXATIONS times. One iteration of the benchmark is FRAMES
 * steps in time.
 */
enum { SIZE = 20, RELAXATIONS = 20, FRAMES = 7 };

enum { ROW_SIZE = SIZE + 2, CELLS = ROW_SIZE * ROW_SIZE };

static const double time_step = 0.1;

/*
 * The density of the fluid and the two parts of its velocity, in rows one
 * after the other, and what the step before left of each.
 */
typedef struct {
	double *density, *density_old;
	double *u, *u_old;
	double *v, *v_old;
} fluid_t;

/*
 * What a field is, for its values on the border: the horizontal velocity
 * changes sign across the left and right edges, the vertical one across the
 * top and bottom edges.
 */
typedef enum { SCALAR, HORIZONTAL, VERTICAL } quantity_t;

static double *
new_field(void)
{
	double *x = calloc(CELLS, sizeof(x[0]));

	if (x == NULL)
		abort();
	return x;
}

static void
clear(double *x)
{
	for (int i = 0; i < CELLS; i++)
		x[i] = 0.0;
}

/*
 * Sets the border from the cells next to it, and a corner to the mean of its
 * two neighbors.
 */
static void
set_boundary(quantity_t quantity, double *x)
{
	enum { LAST = (SIZE + 1) * ROW_SIZE };

	if (quantity == VERTICAL) {
		for (int i = 1; i <= SIZE; i++) {
			x[i] = -x[i + ROW_SIZE];
			x[i + LAST] = -x[i + SIZE * ROW_SIZE];
		}
	} else {
		for (int i = 1; i <= SIZE; i++) {
			x[i] = x[i + ROW_SIZE];
			x[i + LAST] = x[i + SIZE * ROW_SIZE];
		}
	}
	if (quantity == HORIZONTAL) {
		for (int j = 1; j <= SIZE; j++) {
			x[j * ROW_SIZE] = -x[1 + j * ROW_SIZE];
			x[SIZE + 1 + j * ROW_SIZE] = -x[SIZE + j * ROW_SIZE];
		}
	} else {
		for (int j = 1; j <= SIZE; j++) {
			x[j * ROW_SIZE] = x[1 + j * ROW_SIZE];
			x[SIZE + 1 + j * ROW_SIZE] = x[SIZE + j * ROW_SIZE];
		}
	}
	x[0] = 0.5 * (x[1] + x[ROW_SIZE]);
	x[LAST] = 0.5 * (x[1 + LAST] + x[SIZE * ROW_SIZE]);
	x[SIZE + 1] = 0.5 * (x[SIZE] + x[SIZE + 1 + ROW_SIZE]);
	x[SIZE + 1 + LAST] =
	    0.5 * (x[SIZE + LAST] + x[SIZE + 1 + SIZE * ROW_SIZE]);
}

static void
add_fields(double *x, const double *source)
{
	for (int i = 0; i < CELLS; i++)
		x[i] += time_step * source[i];
}

/* The fluid does not diffuse, so the solver of that step only copies. */
static void
diffuse(quantity_t quantity, double *x, const double *old)
{
	for (int j = 1; j <= SIZE; j++) {
		for (int i = j * ROW_SIZE + 1; i <= j * ROW_SIZE + SIZE; i++)
			x[i] = old[i];
	}
	set_boundary(quantity, x);
}

/*
 * Solves for x where each cell is its value in source plus the sum of its
 * four neighbors, all divided by 4, by relaxation.
 */
static void
solve(double *x, const double *source)
{
	for (int k = 0; k < RELAXATIONS; k++) {
		for (int j = 1; j <= SIZE; j++) {
			int row = j * ROW_SIZE;
			double left = x[row];

			for (int i = row + 1; i <= row + SIZE; i++) {
				left = (source[i] + (left + x[i + 1] +
				    x[i - ROW_SIZE] + x[i + ROW_SIZE])) * 0.25;
				x[i] = left;
			}
		}
		set_boundary(SCALAR, x);
	}
}

/* A coordinate inside the grid, half a cell from its border at least. */
static double
clamp(double p)
{
	if (p < 0.5)
		return 0.5;
	return p > SIZE + 0.5 ? SIZE + 0.5 : p;
}

/*
 * Moves old along the velocity (u, v) for one step into x: each cell gets
 * what was where its content comes from, weighted over the four cells around
 * that point.
 */
static void
advect(quantity_t quantity, double *x, const double *old, const double *u,
    const double *v)
{
	const double distance = time_step * SIZE;

	for (int j = 1; j <= SIZE; j++) {
		for (int i = 1; i <= SIZE; i++) {
			int cell = i + j * ROW_SIZE;
			double px = clamp(i - distance * u[cell]);
			double py = clamp(j - distance * v[cell]);
			int i0 = (int)px, j0 = (int)py;
			double s1 = px - i0, s0 = 1.0 - s1;
			double t1 = py - j0, t0 = 1.0 - t1;
			const double *corner = &old[i0 + j0 * ROW_SIZE];

			x[cell] =
			    s0 * (t0 * corner[0] + t1 * corner[ROW_SIZE]) +
			    s1 * (t0 * corner[1] + t1 * corner[ROW_SIZE + 1]);
		}
	}
	set_boundary(quantity, x);
}

/*
 * Takes out of the velocity (u, v) the part that makes fluid come from or go
 * to nowhere; pressure and divergence are space to work in.
 */
static void
project(double *u, double *v, double *pressure, double *divergence)
{
	const double h = -0.5 / SIZE, half = 0.5 * SIZE;

	for (int j = 1; j <= SIZE; j++) {
		int row = j * ROW_SIZE;

		for (int i = row + 1; i <= row + SIZE; i++) {
			divergence[i] = h * (u[i + 1] - u[i - 1] +
			    v[i + ROW_SIZE] - v[i - ROW_SIZE]);
			pressure[i] = 0.0;
		}
	}
	set_boundary(SCALAR, divergence);
	set_boundary(SCALAR, pressure);
	solve(pressure, divergence);
	for (int j = 1; j <= SIZE; j++) {
		int row = j * ROW_SIZE;

		for (int i = row + 1; i <= row + SIZE; i++) {
			u[i] -= half * (pressure[i + 1] - pressure[i - 1]);
			v[i] -= half *
			    (pressure[i + ROW_SIZE] - pressure[i - ROW_SIZE]);
		}
	}
	set_boundary(HORIZONTAL, u);
	set_boundary(VERTICAL, v);
}

static void
step_velocity(const fluid_t *f)
{
	add_fields(f->u, f->u_old);
	add_fields(f->v, f->v_old);
	diffuse(HORIZONTAL, f->u_old, f->u);
	diffuse(VERTICAL, f->v_old, f->v);
	project(f->u_old, f->v_old, f->u, f->v);
	advect(HORIZONTAL, f->u, f->u_old, f->u_old, f->v_old);
	advect(VERTICAL, f->v, f->v_old, f->u_old, f->v_old);
	project(f->u, f->v, f->u_old, f->v_old);
}

static void
step_density(const fluid_t *f)
{
	add_fields(f->density, f->density_old);
	diffuse(SCALAR, f->density_old, f->density);
	advect(SCALAR, f->density, f->density_old, f->u, f->v);
}

static void
put(const fluid_t *f, int x, int y, double velocity, double density)
{
	int i = (x + 1) + (y + 1) * ROW_SIZE;

	f->u_old[i] = velocity;
	f->v_old[i] = velocity;
	f->density_old[i] = density;
}

/* Lets fluid in along three diagonals. */
static void
add_points(const fluid_t *f)
{
	enum { N = SIZE / 2 };

	for (int i = 1; i <= N; i++) {
		put(f, i, i, N, 5.0);
		put(f, i, N - i, -N, 20.0);
		put(f, SIZE - i, N + i, -N, 30.0);
	}
}

/*
 * Runs the frames. Points are added in the first, then after 5 frames
 * without, then after 6 and so on.
 */
static void
run(const fluid_t *f)
{
	int wait = 0, pause = 5;

	for (int frame = 0; frame < FRAMES; frame++) {
		clear(f->density_old);
		clear(f->u_old);
		clear(f->v_old);
		if (wait == 0) {
			add_points(f);
			wait = pause++;
		} else {
			wait--;
		}
		step_velocity(f);
		step_density(f);
	}
}

/* The sum of ten times the density of each cell, each cut to an integer. */
static int
benchmark(void)
{
	fluid_t f = {
		.density = new_field(), .density_old = new_field(),
		.u = new_field(), .u_old = new_field(),
		.v = new_field(), .v_old = new_field(),
	};
	int sum = 0;

	run(&f);
	for (int i = 0; i < CELLS; i++)
		sum += (int)(f.density[i] * 10.0);
	free(f.density);
	free(f.density_old);
	free(f.u);
	free(f.u_old);
	free(f.v);
	free(f.v_old);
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
		fprintf(stderr, "usage: navier_stokes [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
