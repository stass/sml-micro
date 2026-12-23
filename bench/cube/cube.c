/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * cube: a turning cube, drawn as the lines of its visible faces.
 *
 * Usage: cube [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 22875, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration draws FRAMES frames and takes a checksum of the cells the
 * lines cover.
 */

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 22875, FRAMES = 100 };

/*
 * The screen: SIDE by SIDE cells, each with the number of the last frame
 * that drew on it.
 */
enum { SIDE = 64 };

typedef struct screen {
	int cells[SIDE * SIDE];
	int frame;
	int lit;	/* cells drawn on in this frame */
} screen_t;

/*
 * A transformation of space: a 4 by 4 matrix, its rows one after the other,
 * for column vectors whose fourth coordinate is 1.
 */
typedef struct matrix {
	double entries[16];
} matrix_t;

typedef struct point {
	double x, y, z;
} point_t;

typedef struct cell {
	int x, y;
} cell_t;

static matrix_t
multiply(const matrix_t *a, const matrix_t *b)
{
	matrix_t product;

	for (int row = 0; row < 4; row++) {
		for (int column = 0; column < 4; column++) {
			double sum = 0.0;

			for (int k = 0; k < 4; k++)
				sum += a->entries[row * 4 + k] *
				    b->entries[column + 4 * k];
			product.entries[row * 4 + column] = sum;
		}
	}
	return product;
}

static matrix_t
turn_x(double angle)
{
	double c = cos(angle), s = sin(angle);

	return (matrix_t){{1.0, 0.0, 0.0, 0.0, 0.0, c, -s, 0.0,
	    0.0, s, c, 0.0, 0.0, 0.0, 0.0, 1.0}};
}

static matrix_t
turn_y(double angle)
{
	double c = cos(angle), s = sin(angle);

	return (matrix_t){{c, 0.0, s, 0.0, 0.0, 1.0, 0.0, 0.0,
	    -s, 0.0, c, 0.0, 0.0, 0.0, 0.0, 1.0}};
}

static matrix_t
turn_z(double angle)
{
	double c = cos(angle), s = sin(angle);

	return (matrix_t){{c, -s, 0.0, 0.0, s, c, 0.0, 0.0,
	    0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0}};
}

static matrix_t
shift(double x, double y, double z)
{
	return (matrix_t){{1.0, 0.0, 0.0, x, 0.0, 1.0, 0.0, y,
	    0.0, 0.0, 1.0, z, 0.0, 0.0, 0.0, 1.0}};
}

static point_t
transform(const matrix_t *m, point_t p)
{
	double out[3];

	for (int row = 0; row < 3; row++) {
		const double *entries = &m->entries[row * 4];

		out[row] = entries[0] * p.x + entries[1] * p.y +
		    entries[2] * p.z + entries[3];
	}
	return (point_t){out[0], out[1], out[2]};
}

/*
 * The cube's corners, and its faces as the corners around each,
 * counterclockwise for a viewer outside the cube.
 */
enum { CORNERS = 8, FACES = 6 };

static const point_t corners[CORNERS] = {
	{-1.0, -1.0, -1.0}, {1.0, -1.0, -1.0}, {1.0, 1.0, -1.0},
	{-1.0, 1.0, -1.0}, {-1.0, -1.0, 1.0}, {1.0, -1.0, 1.0},
	{1.0, 1.0, 1.0}, {-1.0, 1.0, 1.0},
};

static const int faces[FACES][4] = {
	{4, 5, 6, 7}, {1, 0, 3, 2}, {5, 1, 2, 6},
	{0, 4, 7, 3}, {7, 6, 2, 3}, {0, 1, 5, 4},
};

/* The cell a point falls on, for a viewer on the z axis. */
static cell_t
project(point_t p)
{
	double scale = (double)SIDE * 1.8 / (6.0 - p.z);
	double middle = SIDE / 2 + 0.5;

	return (cell_t){(int)floor(middle + p.x * scale),
	    (int)floor(middle + p.y * scale)};
}

/* Whether three points of the screen turn counterclockwise. */
static bool
facing(cell_t a, cell_t b, cell_t c)
{
	return (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y) > 0;
}

static void
plot(screen_t *screen, int x, int y)
{
	int *cell = &screen->cells[y * SIDE + x];

	if (*cell != screen->frame) {
		*cell = screen->frame;
		screen->lit++;
	}
}

/* Bresenham's line from one cell to another, both drawn. */
static void
line(screen_t *screen, cell_t from, cell_t to)
{
	int dx = abs(to.x - from.x);
	int dy = -abs(to.y - from.y);
	int step_x = from.x < to.x ? 1 : -1;
	int step_y = from.y < to.y ? 1 : -1;
	int error = dx + dy;
	int x = from.x, y = from.y;

	plot(screen, x, y);
	while (x != to.x || y != to.y) {
		bool right = 2 * error >= dy;
		bool down = 2 * error <= dx;

		if (right) {
			x += step_x;
			error += dy;
		}
		if (down) {
			y += step_y;
			error += dx;
		}
		plot(screen, x, y);
	}
}

static int
draw_frame(screen_t *screen, const matrix_t *attitude, int sum)
{
	matrix_t away = shift(0.0, 0.0, -1.0);
	matrix_t place = multiply(&away, attitude);
	cell_t points[CORNERS];

	screen->frame++;
	screen->lit = 0;
	for (int i = 0; i < CORNERS; i++)
		points[i] = project(transform(&place, corners[i]));
	for (int i = 0; i < FACES; i++) {
		cell_t a = points[faces[i][0]], b = points[faces[i][1]];
		cell_t c = points[faces[i][2]], d = points[faces[i][3]];

		if (!facing(a, b, c))
			continue;
		line(screen, a, b);
		line(screen, b, c);
		line(screen, c, d);
		line(screen, d, a);
	}
	return ((sum * 31 + screen->lit) * 31 + points[0].y * SIDE +
	    points[0].x) % 65521;
}

/*
 * The angles each frame turns by are read from volatile variables, so that
 * the compiler cannot compute their sines and cosines.
 */
static int
benchmark(void)
{
	static volatile double angles[] = {0.05, 0.08, 0.03};
	screen_t *screen = calloc(1, sizeof(*screen));
	matrix_t attitude = shift(0.0, 0.0, 0.0);
	int sum = 0;

	if (screen == NULL)
		abort();
	for (int i = 0; i < FRAMES; i++) {
		matrix_t x = turn_x(angles[0]);
		matrix_t y = turn_y(angles[1]);
		matrix_t z = turn_z(angles[2]);

		attitude = multiply(&z, &attitude);
		attitude = multiply(&y, &attitude);
		attitude = multiply(&x, &attitude);
		sum = draw_frame(screen, &attitude, sum);
	}
	free(screen);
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
		fprintf(stderr, "usage: cube [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
