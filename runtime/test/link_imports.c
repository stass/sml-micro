/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The imports of the toolchain, for link_check.rb: code with no floating
 * point, compiled with the runtime's flags, that does what the runtime
 * leaves to its toolchain or its port.  It calls each of the four memory
 * functions, on bytes, on aligned words and on aligned doublewords, which some
 * toolchains call by other names (an Arm build calls __aeabi_memclr4 to zero
 * words, __aeabi_memclr8 to zero doublewords and __aeabi_memset8 to fill
 * them); it divides and takes the remainder of 32-bit and of 64-bit integers,
 * signed and unsigned, multiplies 64-bit integers and shifts them both ways,
 * and counts the leading zeros of a 32-bit integer, which a core without the
 * instruction does in a helper; it loads, stores and
 * exchanges a 32-bit atomic, which a core without exclusive access does in
 * the three functions its port supplies, and no other atomic
 * operation; and it fills a buffer on the stack, which a stack protector
 * guards.  One operation per function, so the compiler merges none away.
 * The archive is read, never linked or run.
 *
 * Every symbol this archive references and does not define is one the
 * runtime may reference too.  Any other that the runtime references is a
 * floating-point helper, a C math function or a C library function, which
 * the rule unlisted_import refuses.  An operation the runtime gains that a
 * toolchain does in a helper of its own is added here, or the rule names
 * that helper.
 */

#include <stdatomic.h>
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
void	smlm_imports_fill_doublewords(uint64_t *to, int c, size_t n);
int	smlm_imports_compare(const void *a, const void *b, size_t n);
int64_t	smlm_imports_quotient(int64_t a, int64_t b);
int64_t	smlm_imports_remainder(int64_t a, int64_t b);
uint64_t smlm_imports_unsigned_quotient(uint64_t a, uint64_t b);
uint64_t smlm_imports_unsigned_remainder(uint64_t a, uint64_t b);
int32_t	smlm_imports_quotient32(int32_t a, int32_t b);
int32_t	smlm_imports_remainder32(int32_t a, int32_t b);
uint32_t smlm_imports_unsigned_quotient32(uint32_t a, uint32_t b);
uint32_t smlm_imports_unsigned_remainder32(uint32_t a, uint32_t b);
uint64_t smlm_imports_product(uint64_t a, uint64_t b);
uint64_t smlm_imports_shift_left(uint64_t a, unsigned n);
uint64_t smlm_imports_shift_right(uint64_t a, unsigned n);
int64_t	smlm_imports_shift_right_signed(int64_t a, unsigned n);
int	smlm_imports_leading_zeros(uint32_t a);
uint32_t smlm_imports_shared_load(_Atomic uint32_t *w);
void	smlm_imports_shared_store(_Atomic uint32_t *w, uint32_t v);
uint32_t smlm_imports_shared_exchange(_Atomic uint32_t *w, uint32_t v);
uint8_t	smlm_imports_stack(const uint8_t *from, size_t n);

int32_t
smlm_imports_quotient32(int32_t a, int32_t b)
{
	return (a / b);
}

int32_t
smlm_imports_remainder32(int32_t a, int32_t b)
{
	return (a % b);
}

uint32_t
smlm_imports_unsigned_quotient32(uint32_t a, uint32_t b)
{
	return (a / b);
}

uint32_t
smlm_imports_unsigned_remainder32(uint32_t a, uint32_t b)
{
	return (a % b);
}

uint64_t
smlm_imports_product(uint64_t a, uint64_t b)
{
	return (a * b);
}

uint64_t
smlm_imports_shift_left(uint64_t a, unsigned n)
{
	return (a << (n & 63));
}

uint64_t
smlm_imports_shift_right(uint64_t a, unsigned n)
{
	return (a >> (n & 63));
}

int64_t
smlm_imports_shift_right_signed(int64_t a, unsigned n)
{
	return (a >> (n & 63));
}

int
smlm_imports_leading_zeros(uint32_t a)
{
	return (a == 0 ? 32 : __builtin_clz(a));
}

uint32_t
smlm_imports_shared_load(_Atomic uint32_t *w)
{
	return (atomic_load_explicit(w, memory_order_acquire));
}

void
smlm_imports_shared_store(_Atomic uint32_t *w, uint32_t v)
{
	atomic_store_explicit(w, v, memory_order_release);
}

uint32_t
smlm_imports_shared_exchange(_Atomic uint32_t *w, uint32_t v)
{
	return (atomic_exchange_explicit(w, v, memory_order_relaxed));
}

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

void
smlm_imports_fill_doublewords(uint64_t *to, int c, size_t n)
{
	__builtin_memset(to, c, n * sizeof(*to));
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
