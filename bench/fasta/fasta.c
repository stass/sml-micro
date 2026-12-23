/*
 * fasta, ported from SunSpider's string-fasta, which Ian Osgood contributed
 * to the Computer Language Shootout, now the Benchmarks Game.
 *
 * Copyright (c) 2004-2008 Brent Fulgham, 2005-2025 Isaac Gouy
 * All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are
 * met:
 *
 * - Redistributions of source code must retain the above copyright notice,
 *   this list of conditions and the following disclaimer.
 * - Redistributions in binary form must reproduce the above copyright
 *   notice, this list of conditions and the following disclaimer in the
 *   documentation and/or other materials provided with the distribution.
 * - Neither the name "The Computer Language Benchmarks Game" nor the name
 *   "The Benchmarks Game" nor the name "The Computer Language Shootout
 *   Benchmarks" nor the names of its contributors may be used to endorse
 *   or promote products derived from this software without specific prior
 *   written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS
 * IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
 * THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
 * PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT OWNER OR
 * CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
 * EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
 * PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
 * PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF
 * LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
 * NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
 * SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */

/*
 * Usage: fasta [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 50611, or the first result that
 * differs from it, and exits 0 only when every run gave the check
 * value.
 * One iteration cuts one sequence of letters into lines, draws two more at
 * random from tables of frequencies, and takes a checksum of the lines.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* COUNT is the size of the program, 7 in the source. */
enum { CHECK = 50611, COUNT = 1, LINE_SIZE = 60 };

static const char alu[] =
    "GGCCGGGCGCGGTGGCTCACGCCTGTAATCCCAGCACTTTGG"
    "GAGGCCGAGGCGGGCGGATCACCTGAGGTCAGGAGTTCGAGA"
    "CCAGCCTGGCCAACATGGTGAAACCCCGTCTCTACTAAAAAT"
    "ACAAAAATTAGCCGGGCGTGGTGGCGCGCGCCTGTAATCCCA"
    "GCTACTCGGGAGGCTGAGGCAGGAGAATCGCTTGAACCCGGG"
    "AGGCGGAGGTTGCAGTGAGCCGAGATCGCGCCACTGCACTCC"
    "AGCCTGGGCGACAGAGCGAGACTCCGTCTCAAAAA";

/* A letter of a random sequence with its frequency. */
typedef struct letter {
	char name;
	double frequency;
} letter_t;

static const letter_t iub[] = {
	{'a', 0.27}, {'c', 0.12}, {'g', 0.12}, {'t', 0.27}, {'B', 0.02},
	{'D', 0.02}, {'H', 0.02}, {'K', 0.02}, {'M', 0.02}, {'N', 0.02},
	{'R', 0.02}, {'S', 0.02}, {'V', 0.02}, {'W', 0.02}, {'Y', 0.02},
};

static const letter_t homo_sapiens[] = {
	{'a', 0.3029549426680}, {'c', 0.1979883004921},
	{'g', 0.1975473066391}, {'t', 0.3015094502008},
};

enum { LETTERS_MAX = sizeof(iub) / sizeof(iub[0]) };

/* A random number from 0 up to 1, of the generator whose state is *last. */
static double
next_random(int *last)
{
	*last = (*last * 3877 + 29573) % 139968;
	return *last / 139968.0;
}

/* A checksum of a line's size and of its first and last letters. */
static int
mix(int sum, const char *line, int size)
{
	return ((sum * 31 + size) * 31 + line[0] + line[size - 1]) % 65521;
}

/* The first n letters of text over and over, in lines. */
static int
repeated(int n, const char *text, int size, int sum)
{
	int start = 0;

	while (n > 0) {
		int length = n < LINE_SIZE ? n : LINE_SIZE;
		int stop = start + length;
		char joined[LINE_SIZE];
		const char *line = &text[start];

		if (stop >= size) {
			memcpy(joined, line, (size_t)(size - start));
			stop -= size;
			memcpy(&joined[length - stop], text, (size_t)stop);
			line = joined;
		}
		sum = mix(sum, line, length);
		start = stop;
		n -= length;
	}
	return sum;
}

/* n random letters, in lines. */
static int
drawn(int n, const letter_t *letters, int kinds, int *last, int sum)
{
	double sums[LETTERS_MAX];
	double total = 0.0;

	for (int i = 0; i < kinds; i++) {
		total += letters[i].frequency;
		sums[i] = total;
	}
	while (n > 0) {
		int length = n < LINE_SIZE ? n : LINE_SIZE;
		char line[LINE_SIZE];

		/* The first letter whose sum is above r, or the last one. */
		for (int i = 0; i < length; i++) {
			double r = next_random(last);
			int kind = 0;

			while (kind < kinds - 1 && r >= sums[kind])
				kind++;
			line[i] = letters[kind].name;
		}
		sum = mix(sum, line, length);
		n -= length;
	}
	return sum;
}

/*
 * The size is read from a volatile variable, so that the compiler cannot
 * make one run serve every iteration.
 */
static int
benchmark(void)
{
	static volatile int size = COUNT;
	int count = size;
	int last = 42;
	int sum = 0;

	sum = repeated(2 * count * 100000, alu, (int)sizeof(alu) - 1, sum);
	sum = drawn(3 * count * 1000, iub, sizeof(iub) / sizeof(iub[0]), &last,
	    sum);
	return drawn(5 * count * 1000, homo_sapiens,
	    sizeof(homo_sapiens) / sizeof(homo_sapiens[0]), &last, sum);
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
		fprintf(stderr, "usage: fasta [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
