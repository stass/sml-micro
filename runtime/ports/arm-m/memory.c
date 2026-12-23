/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * memcpy, memmove and memset by words, for a core whose C library is the one
 * built for size, which moves a byte at a time.  The core has to allow a word
 * load and store at any address, as a Cortex-M33 does: only the bytes after the
 * last whole word are moved singly.  A port links this file ahead of the C
 * library, whose own are then left out.
 *
 * The seeded fault SMLM_MEMORY_SEED_FORWARD_ONLY makes memmove copy forward
 * whatever the two ranges are.
 */

#include <stddef.h>
#include <stdint.h>

void	*memcpy(void *restrict to, const void *restrict from, size_t bytes);
void	*memmove(void *to, const void *from, size_t bytes);
void	*memset(void *to, int value, size_t bytes);

/*
 * A word at any address, of whatever type its bytes are.  Where two places may
 * share some of its bytes, it goes through a local: C gives an assignment from
 * one of them to the other no meaning then.
 */
typedef struct word word_t;

struct [[gnu::packed, gnu::may_alias]] word {
	uint32_t	raw;
};

enum { WORD = sizeof(word_t), BLOCK = 4 * WORD };

/* Copies bytes from the lowest up: right where to is not inside from's. */
[[gnu::always_inline]] static inline void
copy_up(uint8_t *to, const uint8_t *from, size_t bytes)
{
	for (; bytes >= BLOCK; to += BLOCK, from += BLOCK, bytes -= BLOCK) {
		const word_t a = *(const word_t *)from;
		const word_t b = *(const word_t *)(from + WORD);
		const word_t c = *(const word_t *)(from + 2 * WORD);
		const word_t d = *(const word_t *)(from + 3 * WORD);

		*(word_t *)to = a;
		*(word_t *)(to + WORD) = b;
		*(word_t *)(to + 2 * WORD) = c;
		*(word_t *)(to + 3 * WORD) = d;
	}
	for (; bytes >= WORD; to += WORD, from += WORD, bytes -= WORD) {
		const word_t a = *(const word_t *)from;

		*(word_t *)to = a;
	}
	for (; bytes > 0; bytes--)
		*to++ = *from++;
}

/* Copies bytes from the highest down. */
static void
copy_down(uint8_t *to, const uint8_t *from, size_t bytes)
{
	for (; bytes % WORD != 0; bytes--)
		to[bytes - 1] = from[bytes - 1];
	for (; bytes > 0; bytes -= WORD) {
		const word_t a = *(const word_t *)(from + bytes - WORD);

		*(word_t *)(to + bytes - WORD) = a;
	}
}

void *
memcpy(void *restrict to, const void *restrict from, size_t bytes)
{
	copy_up(to, from, bytes);
	return (to);
}

void *
memmove(void *to, const void *from, size_t bytes)
{
#ifndef SMLM_MEMORY_SEED_FORWARD_ONLY
	/* Below from the difference wraps past every length. */
	const bool inside = (uintptr_t)to - (uintptr_t)from < bytes;
#else
	const bool inside = false;
#endif

	if (inside)
		copy_down(to, from, bytes);
	else
		copy_up(to, from, bytes);
	return (to);
}

void *
memset(void *to, int value, size_t bytes)
{
	const word_t all = { .raw = (uint8_t)value * UINT32_C(0x01010101) };
	uint8_t *at = to;

	for (; bytes >= WORD; at += WORD, bytes -= WORD)
		*(word_t *)at = all;
	for (; bytes > 0; bytes--)
		*at++ = (uint8_t)value;
	return (to);
}

#ifdef __ARM_EABI__
/*
 * The names by which a compiler for the Arm run-time ABI calls the same work,
 * one more each for ranges aligned to 4 and to 8 bytes.  They return nothing
 * that a caller reads, and the length comes before the value to set.
 */
#define	SMLM_ABI(name, target, ...)					\
	[[gnu::alias(#target)]] void	name(__VA_ARGS__);		\
	[[gnu::alias(#target)]] void	name##4(__VA_ARGS__);		\
	[[gnu::alias(#target)]] void	name##8(__VA_ARGS__)

static void
abi_memset(void *to, size_t bytes, int value)
{
	(void)memset(to, value, bytes);
}

static void
abi_memclr(void *to, size_t bytes)
{
	(void)memset(to, 0, bytes);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wattribute-alias"
SMLM_ABI(__aeabi_memcpy, memcpy, void *restrict, const void *restrict, size_t);
SMLM_ABI(__aeabi_memmove, memmove, void *, const void *, size_t);
SMLM_ABI(__aeabi_memset, abi_memset, void *, size_t, int);
SMLM_ABI(__aeabi_memclr, abi_memclr, void *, size_t);
#pragma clang diagnostic pop
#endif
