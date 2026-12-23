/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * bytecode: the loop of a small interpreter, a stack machine whose
 * instructions are integers in an array.
 *
 * Usage: bytecode [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 1457, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration runs one program of the machine, which adds up the lengths of
 * the Collatz sequences that start at 1 to STARTS.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 1457, STARTS = 60 };

/*
 * An instruction is its operation times 256 and an operand from 0 to 255: a
 * number, a variable or the position of an instruction.
 */
typedef enum {
	PUSH,		/* the operand */
	LOAD,		/* the variable */
	STORE,		/* into the variable */
	ADD, MULTIPLY, DIVIDE, REMAINDER,
	LESS,		/* 1 or 0 */
	JUMP,
	JUMP_IF_ZERO,
	RETURN		/* the top of the stack */
} operation_t;

#define DO(operation, operand)	((operation) * 256 + (operand))

/*
 * The variables: the start, its sequence's current number, the total, and
 * the last start.
 */
enum { START, N, TOTAL, LAST, VARIABLES };

static const int program[] = {
	DO(PUSH, STARTS), DO(STORE, LAST),
	DO(PUSH, 1), DO(STORE, START),
	/* 4: the next start, until the last */
	DO(LOAD, LAST), DO(LOAD, START), DO(LESS, 0), DO(JUMP_IF_ZERO, 10),
	DO(LOAD, TOTAL), DO(RETURN, 0),
	/* 10 */
	DO(LOAD, START), DO(STORE, N),
	/* 12: the next number, until 1 */
	DO(PUSH, 1), DO(LOAD, N), DO(LESS, 0), DO(JUMP_IF_ZERO, 35),
	DO(LOAD, TOTAL), DO(PUSH, 1), DO(ADD, 0), DO(STORE, TOTAL),
	DO(LOAD, N), DO(PUSH, 2), DO(REMAINDER, 0), DO(JUMP_IF_ZERO, 30),
	/* 24: 3 n + 1 for an odd number */
	DO(LOAD, N), DO(PUSH, 3), DO(MULTIPLY, 0), DO(PUSH, 1), DO(ADD, 0),
	DO(JUMP, 33),
	/* 30: the half of an even number */
	DO(LOAD, N), DO(PUSH, 2), DO(DIVIDE, 0),
	/* 33 */
	DO(STORE, N), DO(JUMP, 12),
	/* 35: the sequence is over */
	DO(LOAD, START), DO(PUSH, 1), DO(ADD, 0), DO(STORE, START),
	DO(JUMP, 4),
};

/* Runs a program: stack holds the values below top, whose last is on top. */
static int
run(const int *code)
{
	int stack[16] = {0};
	int variables[VARIABLES] = {0};
	int pc = 0;
	int top = 0;

	for (;;) {
		int instruction = code[pc++];
		int operand = instruction % 256;

		switch ((operation_t)(instruction / 256)) {
		case PUSH:
			stack[top++] = operand;
			break;
		case LOAD:
			stack[top++] = variables[operand];
			break;
		case STORE:
			variables[operand] = stack[--top];
			break;
		case ADD:
			top--;
			stack[top - 1] += stack[top];
			break;
		case MULTIPLY:
			top--;
			stack[top - 1] *= stack[top];
			break;
		case DIVIDE:
			top--;
			stack[top - 1] /= stack[top];
			break;
		case REMAINDER:
			top--;
			stack[top - 1] %= stack[top];
			break;
		case LESS:
			top--;
			stack[top - 1] = stack[top - 1] < stack[top];
			break;
		case JUMP:
			pc = operand;
			break;
		case JUMP_IF_ZERO:
			if (stack[--top] == 0)
				pc = operand;
			break;
		case RETURN:
			return stack[top - 1];
		}
	}
}

/*
 * The program is reached through a volatile pointer, so that the compiler
 * cannot make one run serve every iteration.
 */
static int
benchmark(void)
{
	static const int *volatile code = program;

	return run(code);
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
		fprintf(stderr, "usage: bytecode [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
