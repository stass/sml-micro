/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* SHA-256 (sha256.h). */

#include "sha256.h"

enum {
	BLOCK_BYTES = 64,
	LENGTH_BYTES = 8,	/* the message's length in bits, at its end */
	ROUNDS = 64,
	STATE_WORDS = 8,
	WINDOW = 16,		/* the schedule's words that the next needs */
};

/* The first 32 bits of the fractional parts of the first 64 primes' cube roots. */
static const uint32_t	round_constants[ROUNDS] = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
	0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
	0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
	0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
	0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
	0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
	0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
	0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
	0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static uint32_t
rotated(uint32_t word, unsigned count)
{
	return (word >> count | word << (32 - count));
}

static uint32_t
big_endian(const uint8_t at[static 4])
{
	return ((uint32_t)at[0] << 24 | (uint32_t)at[1] << 16 |
	    (uint32_t)at[2] << 8 | at[3]);
}

/* The schedule's word of a round, which replaces the one 16 rounds back. */
static uint32_t
next_word(uint32_t window[static WINDOW], unsigned round)
{
	const uint32_t w15 = window[(round + 1) % WINDOW];
	const uint32_t w2 = window[(round + 14) % WINDOW];
	const uint32_t s0 = rotated(w15, 7) ^ rotated(w15, 18) ^ w15 >> 3;
	const uint32_t s1 = rotated(w2, 17) ^ rotated(w2, 19) ^ w2 >> 10;

	window[round % WINDOW] += s0 + window[(round + 9) % WINDOW] + s1;
	return (window[round % WINDOW]);
}

static void
take_block(uint32_t state[static STATE_WORDS],
    const uint8_t block[static BLOCK_BYTES])
{
	uint32_t window[WINDOW], v[STATE_WORDS];

	for (unsigned i = 0; i < WINDOW; i++)
		window[i] = big_endian(block + (size_t)4 * i);
	__builtin_memcpy(v, state, sizeof(v));

	for (unsigned round = 0; round < ROUNDS; round++) {
		const uint32_t word = round < WINDOW ? window[round] :
		    next_word(window, round);
		const uint32_t e = v[4], a = v[0];
		const uint32_t s1 = rotated(e, 6) ^ rotated(e, 11) ^
		    rotated(e, 25);
		const uint32_t choice = (e & v[5]) ^ (~e & v[6]);
		const uint32_t t1 = v[7] + s1 + choice +
		    round_constants[round] + word;
		const uint32_t s0 = rotated(a, 2) ^ rotated(a, 13) ^
		    rotated(a, 22);
		const uint32_t majority = (a & v[1]) ^ (a & v[2]) ^
		    (v[1] & v[2]);

		for (unsigned i = STATE_WORDS - 1; i > 0; i--)
			v[i] = v[i - 1];
		v[4] += t1;
		v[0] = t1 + s0 + majority;
	}
	for (unsigned i = 0; i < STATE_WORDS; i++)
		state[i] += v[i];
}

void
smlm_sha256(const uint8_t *bytes, size_t count,
    uint8_t out[static SMLM_SHA256_BYTES])
{
	/* The same of the first 8 primes' square roots. */
	uint32_t state[STATE_WORDS] = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372,
	    0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 };
	uint8_t end[2 * BLOCK_BYTES] = { 0 };
	const size_t whole = count - count % BLOCK_BYTES;
	const size_t rest = count - whole;
	const size_t end_bytes = rest + 1 + LENGTH_BYTES <= BLOCK_BYTES ?
	    BLOCK_BYTES : 2 * BLOCK_BYTES;
	const uint64_t bits = (uint64_t)count * 8;

	for (size_t at = 0; at < whole; at += BLOCK_BYTES)
		take_block(state, bytes + at);

	if (rest > 0)
		__builtin_memcpy(end, bytes + whole, rest);
	end[rest] = 0x80;
	for (unsigned i = 0; i < LENGTH_BYTES; i++)
		end[end_bytes - 1 - i] = (uint8_t)(bits >> (8 * i));
	for (size_t at = 0; at < end_bytes; at += BLOCK_BYTES)
		take_block(state, end + at);

	for (unsigned i = 0; i < SMLM_SHA256_BYTES; i++)
		out[i] = (uint8_t)(state[i / 4] >> (24 - 8 * (i % 4)));
}
