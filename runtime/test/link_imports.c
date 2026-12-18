/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The imports of the toolchain, for link_check.rb: code with no floating
 * point, compiled with the runtime's flags, that does what the runtime
 * leaves to its toolchain or its port (design section 14).  It calls each of
 * the four memory functions, on bytes, on aligned words and on aligned
 * doublewords, which some toolchains call by other names (an Arm build calls
 * __aeabi_memclr4 to zero words and __aeabi_memclr8 to zero doublewords); it divides and takes the remainder of 64-bit integers,
 * signed and unsigned, which a 32-bit core does in a helper; and it fills a
 * buffer on the stack, which a stack protector guards.  One operation per
 * function, so the compiler merges none away.  The archive is read, never
 * linked or run.
 *
 * Every symbol this archive references and does not define is one the
 * runtime may reference too.  Any other that the runtime references is a
 * floating-point helper, a C math function or a C library function, which
 * the rule unlisted_import refuses.  An operation the runtime gains that a
 * toolchain does in a helper of its own is added here, or the rule names
 * that helper.
 */

#include <stddef.h>
#include <stdint.h>

void	smlm_imports_copy(uint8_t *to, const uint8_t *from, size_t n);
void	smlm_imports_move(uint8_t *to, const uint8_t *from, size_t n);
void	smlm_imports_fill(uint8_t *to, int c, size_t n);
void	smlm_imports_zero(uint8_t *to, size_t n);
void	smlm_imports_copy_words(uint32_t *to, const uint32_t *from,
	    size_t n);
void	smlm_imports_move_words(uint32_t *to, const uint32_t *from,
	    size_t n);
void	smlm_imports_zero_words(uint32_t *to, size_t n);
void	smlm_imports_copy_doublewords(uint64_t *to, const uint64_t *from,
	    size_t n);
void	smlm_imports_move_doublewords(uint64_t *to, const uint64_t *from,
	    size_t n);
void	smlm_imports_zero_doublewords(uint64_t *to, size_t n);
int	smlm_imports_compare(const void *a, const void *b, size_t n);
int64_t	smlm_imports_quotient(int64_t a, int64_t b);
int64_t	smlm_imports_remainder(int64_t a, int64_t b);
uint64_t smlm_imports_unsigned_quotient(uint64_t a, uint64_t b);
uint64_t smlm_imports_unsigned_remainder(uint64_t a, uint64_t b);
uint8_t	smlm_imports_stack(const uint8_t *from, size_t n);

void
smlm_imports_copy(uint8_t *to, const uint8_t *from, size_t n)
{
	__builtin_memcpy(to, from, n);
}

void
smlm_imports_move(uint8_t *to, const uint8_t *from, size_t n)
{
	__builtin_memmove(to, from, n);
}

void
smlm_imports_fill(uint8_t *to, int c, size_t n)
{
	__builtin_memset(to, c, n);
}

void
smlm_imports_zero(uint8_t *to, size_t n)
{
	__builtin_memset(to, 0, n);
}

void
smlm_imports_copy_words(uint32_t *to, const uint32_t *from, size_t n)
{
	__builtin_memcpy(to, from, n * sizeof(*to));
}

void
smlm_imports_move_words(uint32_t *to, const uint32_t *from, size_t n)
{
	__builtin_memmove(to, from, n * sizeof(*to));
}

void
smlm_imports_zero_words(uint32_t *to, size_t n)
{
	__builtin_memset(to, 0, n * sizeof(*to));
}

void
smlm_imports_copy_doublewords(uint64_t *to, const uint64_t *from, size_t n)
{
	__builtin_memcpy(to, from, n * sizeof(*to));
}

void
smlm_imports_move_doublewords(uint64_t *to, const uint64_t *from, size_t n)
{
	__builtin_memmove(to, from, n * sizeof(*to));
}

void
smlm_imports_zero_doublewords(uint64_t *to, size_t n)
{
	__builtin_memset(to, 0, n * sizeof(*to));
}

int
smlm_imports_compare(const void *a, const void *b, size_t n)
{
	return (__builtin_memcmp(a, b, n));
}

int64_t
smlm_imports_quotient(int64_t a, int64_t b)
{
	return (a / b);
}

int64_t
smlm_imports_remainder(int64_t a, int64_t b)
{
	return (a % b);
}

uint64_t
smlm_imports_unsigned_quotient(uint64_t a, uint64_t b)
{
	return (a / b);
}

uint64_t
smlm_imports_unsigned_remainder(uint64_t a, uint64_t b)
{
	return (a % b);
}

uint8_t
smlm_imports_stack(const uint8_t *from, size_t n)
{
	uint8_t buffer[64] = { 0 };

	smlm_imports_copy(buffer, from, n % sizeof(buffer));
	return (buffer[0]);
}
