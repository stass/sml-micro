/*
 * stream-sieve, ported from the SML/NJ benchmark suite's
 * programs/stream-sieve.
 *
 * COPYRIGHT (c) 2026 The Fellowship of SML/NJ (https://smlnj.org)
 * All rights reserved.
 *
 * Copyright (c) 2024, Standard ML of New Jersey
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * 1. Redistributions of source code must retain the above copyright notice, this
 *    list of conditions and the following disclaimer.
 *
 * 2. Redistributions in binary form must reproduce the above copyright notice,
 *    this list of conditions and the following disclaimer in the documentation
 *    and/or other materials provided with the distribution.
 *
 * 3. Neither the name of the copyright holder nor the names of its
 *    contributors may be used to endorse or promote products derived from
 *    this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
 * DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
 * FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
 * SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
 * CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
 * OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
 * OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 *
 * Usage: stream-sieve [ITERATIONS]. Runs the benchmark ITERATIONS times
 * (default 1), prints the check value 877, or the first result that differs
 * from it, and exits 0 only when every run gave the check value. One
 * iteration finds the prime with 150 primes below it, by a sieve of lazy
 * streams.
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>

enum { CHECK = 877 };

/*
 * A stream: its first element and a closure, a function with the values it
 * captured, that computes the rest. The rest is computed anew each time it
 * is asked for, as in the original.
 */
typedef struct stream {
	int first;
	const struct stream *(*rest)(const struct stream *);
	int n;				/* sift's divisor */
	const struct stream *source;	/* the stream sifted or sieved */
} stream_t;

/*
 * The streams of a run, taken from blocks in order and released together at
 * its end: closures share streams, so no one stream owns another.
 */
enum { BLOCK_STREAMS = 4096 };

typedef struct block {
	struct block *next;
	stream_t streams[BLOCK_STREAMS];
} block_t;

static block_t *blocks;
static size_t used = BLOCK_STREAMS;

static const stream_t *
make(stream_t value)
{
	stream_t *stream;

	if (used == BLOCK_STREAMS) {
		block_t *block = malloc(sizeof(*block));

		if (block == NULL)
			abort();
		block->next = blocks;
		blocks = block;
		used = 0;
	}
	stream = &blocks->streams[used++];
	*stream = value;
	return stream;
}

static void
release_streams(void)
{
	while (blocks != NULL) {
		block_t *next = blocks->next;

		free(blocks);
		blocks = next;
	}
	used = BLOCK_STREAMS;
}

static const stream_t *
rest(const stream_t *s)
{
	return s->rest(s);
}

static const stream_t *count_from(int n);

static const stream_t *
count_rest(const stream_t *s)
{
	return count_from(s->first + 1);
}

static const stream_t *
count_from(int n)
{
	return make((stream_t){ .first = n, .rest = count_rest });
}

static const stream_t *sift(int n, const stream_t *s);

static const stream_t *
sift_rest(const stream_t *s)
{
	return sift(s->n, s->source);
}

static const stream_t *
sift(int n, const stream_t *s)
{
	for (;;) {
		int k = s->first;

		s = rest(s);
		if (k % n != 0)
			return make((stream_t){ k, sift_rest, n, s });
	}
}

static const stream_t *sieve(const stream_t *s);

static const stream_t *
sieve_rest(const stream_t *s)
{
	return sieve(sift(s->first, s->source));
}

/* Sieve of Eratosthenes. */
static const stream_t *
sieve(const stream_t *s)
{
	return make((stream_t){ .first = s->first, .rest = sieve_rest,
	    .source = rest(s) });
}

static int
benchmark(void)
{
	const stream_t *s = sieve(count_from(2));
	int prime;

	for (int i = 0; i < 150; i++)
		s = rest(s);
	prime = s->first;
	release_streams();
	return prime;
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
		fprintf(stderr, "usage: stream-sieve [ITERATIONS]\n");
		return 2;
	}
	for (int i = 0; i < iterations && result == CHECK; i++)
		result = benchmark();
	printf("%d\n", result);
	return result == CHECK ? 0 : 1;
}
