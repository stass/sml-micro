/*
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 */

/*
 * The qualification of the floating-point helpers an M-profile port's
 * runtime links: a firmware for a QEMU machine whose core executes the
 * port's instruction set, compiled with the port's flags and linked with
 * the same run-time library the port links.  It applies each helper of the
 * port's list to every row the generated table gives it and compares the
 * result with the row's: bit for bit, or, where the row's result is a NaN,
 * as any NaN of the result's format, since the runtime's step makes every
 * NaN result the canonical one.  The dispatch covers every helper of a
 * float step; the table has rows only for those the port's list names.
 *
 * The firmware reports over semihosting: a line per mismatch, then a line
 * per helper with its count of rows and of mismatches, and ends the run
 * with status 0 when every row matched, 1 when one did not, and 2 on a
 * fault.  It keeps no writable static data: the table is read-only and
 * every other datum lives on the stack, so reset initializes nothing.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_float_helper_vectors.h"

/*
 * The helpers, as the run-time ABI defines them: they follow the base
 * procedure-call standard even in a build whose floats pass in FPU
 * registers, so an f32 passes and returns in one core register as its
 * pattern and a real in a pair; each is declared on the integer of its
 * pattern's width and no float type enters this file.  A comparison
 * returns 1 when its relation holds and 0 otherwise, a NaN operand making
 * every relation false.
 */
uint32_t	__aeabi_fadd(uint32_t, uint32_t);
uint32_t	__aeabi_fsub(uint32_t, uint32_t);
uint32_t	__aeabi_fmul(uint32_t, uint32_t);
uint32_t	__aeabi_fdiv(uint32_t, uint32_t);
uint64_t	__aeabi_dadd(uint64_t, uint64_t);
uint64_t	__aeabi_dsub(uint64_t, uint64_t);
uint64_t	__aeabi_dmul(uint64_t, uint64_t);
uint64_t	__aeabi_ddiv(uint64_t, uint64_t);
int		__aeabi_fcmpeq(uint32_t, uint32_t);
int		__aeabi_fcmplt(uint32_t, uint32_t);
int		__aeabi_fcmple(uint32_t, uint32_t);
int		__aeabi_fcmpge(uint32_t, uint32_t);
int		__aeabi_fcmpgt(uint32_t, uint32_t);
int		__aeabi_dcmpeq(uint64_t, uint64_t);
int		__aeabi_dcmplt(uint64_t, uint64_t);
int		__aeabi_dcmple(uint64_t, uint64_t);
int		__aeabi_dcmpge(uint64_t, uint64_t);
int		__aeabi_dcmpgt(uint64_t, uint64_t);
uint64_t	__aeabi_f2d(uint32_t);
uint32_t	__aeabi_d2f(uint64_t);
uint32_t	__aeabi_i2f(int32_t);
uint64_t	__aeabi_i2d(int32_t);
int32_t		__aeabi_f2iz(uint32_t);
int32_t		__aeabi_d2iz(uint64_t);

/* What the linker script places. */
extern uint32_t smlm_qualify_stack_top[];

/* A helper's result: its pattern, and whether that is a NaN. */
typedef struct {
	uint64_t	bits;
	bool		nan;
} result_t;

/*
 * The seeded fault SMLM_QUALIFY_SEED_FLUSH stands for a helper that flushes
 * subnormal results to zero, as the run-time ABI permits: it makes every
 * subnormal float result a zero of its sign, and the firmware built with it
 * must report mismatches and end with status 1.
 */
static result_t
f32_result(uint32_t bits)
{
#if defined(SMLM_QUALIFY_SEED_FLUSH)
	if ((bits & 0x7F800000u) == 0)
		bits &= 0x80000000u;
#endif
	return ((result_t){ bits, (bits & 0x7FFFFFFFu) > 0x7F800000u });
}

static result_t
f64_result(uint64_t bits)
{
#if defined(SMLM_QUALIFY_SEED_FLUSH)
	if ((bits & UINT64_C(0x7FF0000000000000)) == 0)
		bits &= UINT64_C(0x8000000000000000);
#endif
	return ((result_t){ bits, (bits & UINT64_C(0x7FFFFFFFFFFFFFFF)) >
	    UINT64_C(0x7FF0000000000000) });
}

/* An i32 or a comparison's 0 or 1, as the pattern of its 32 bits. */
static result_t
word_result(int32_t value)
{
	return ((result_t){ (uint32_t)value, false });
}

/* The helper of v applied to v's operands. */
static result_t
apply(const smlm_helper_vector_t *v)
{
	uint32_t a, b;

	a = (uint32_t)v->a;
	b = (uint32_t)v->b;
	switch (v->helper) {
	case SMLM_HELPER_FADD:
		return (f32_result(__aeabi_fadd(a, b)));
	case SMLM_HELPER_FSUB:
		return (f32_result(__aeabi_fsub(a, b)));
	case SMLM_HELPER_FMUL:
		return (f32_result(__aeabi_fmul(a, b)));
	case SMLM_HELPER_FDIV:
		return (f32_result(__aeabi_fdiv(a, b)));
	case SMLM_HELPER_DADD:
		return (f64_result(__aeabi_dadd(v->a, v->b)));
	case SMLM_HELPER_DSUB:
		return (f64_result(__aeabi_dsub(v->a, v->b)));
	case SMLM_HELPER_DMUL:
		return (f64_result(__aeabi_dmul(v->a, v->b)));
	case SMLM_HELPER_DDIV:
		return (f64_result(__aeabi_ddiv(v->a, v->b)));
	case SMLM_HELPER_FCMPEQ:
		return (word_result(__aeabi_fcmpeq(a, b)));
	case SMLM_HELPER_FCMPLT:
		return (word_result(__aeabi_fcmplt(a, b)));
	case SMLM_HELPER_FCMPLE:
		return (word_result(__aeabi_fcmple(a, b)));
	case SMLM_HELPER_FCMPGE:
		return (word_result(__aeabi_fcmpge(a, b)));
	case SMLM_HELPER_FCMPGT:
		return (word_result(__aeabi_fcmpgt(a, b)));
	case SMLM_HELPER_DCMPEQ:
		return (word_result(__aeabi_dcmpeq(v->a, v->b)));
	case SMLM_HELPER_DCMPLT:
		return (word_result(__aeabi_dcmplt(v->a, v->b)));
	case SMLM_HELPER_DCMPLE:
		return (word_result(__aeabi_dcmple(v->a, v->b)));
	case SMLM_HELPER_DCMPGE:
		return (word_result(__aeabi_dcmpge(v->a, v->b)));
	case SMLM_HELPER_DCMPGT:
		return (word_result(__aeabi_dcmpgt(v->a, v->b)));
	case SMLM_HELPER_F2D:
		return (f64_result(__aeabi_f2d(b)));
	case SMLM_HELPER_D2F:
		return (f32_result(__aeabi_d2f(v->b)));
	case SMLM_HELPER_I2F:
		return (f32_result(__aeabi_i2f((int32_t)b)));
	case SMLM_HELPER_I2D:
		return (f64_result(__aeabi_i2d((int32_t)b)));
	case SMLM_HELPER_F2IZ:
		return (word_result(__aeabi_f2iz(b)));
	case SMLM_HELPER_D2IZ:
		return (word_result(__aeabi_d2iz(v->b)));
	}
	__builtin_trap();
}

/* Semihosting's operations, by the M-profile trap BKPT 0xAB. */
enum {
	SYS_WRITE0 = 0x04,
	SYS_EXIT_EXTENDED = 0x20,
	ADP_APPLICATION_EXIT = 0x20026,
};

static void
semihost(uint32_t operation, const void *argument)
{
	register uint32_t op __asm__("r0") = operation;
	register const void *arg __asm__("r1") = argument;

	__asm__ volatile ("bkpt 0xab" : "+r"(op) : "r"(arg) : "memory");
}

[[noreturn]] static void
finish(uint32_t status)
{
	const uint32_t block[2] = { ADP_APPLICATION_EXIT, status };

	semihost(SYS_EXIT_EXTENDED, block);
	for (;;)
		;
}

/* A line being built: at most LINE - 2 characters, then a newline and a NUL. */
enum { LINE = 128 };
typedef struct {
	char	text[LINE];
	size_t	length;
} line_t;

static void
put_text(line_t *l, const char *s)
{
	while (*s != '\0' && l->length < LINE - 2)
		l->text[l->length++] = *s++;
}

/* n in hex, digits of it, most significant first. */
static void
put_hex(line_t *l, uint64_t n, unsigned digits)
{
	while (digits-- > 0 && l->length < LINE - 2)
		l->text[l->length++] = "0123456789abcdef"[(n >> (4 * digits)) & 0xF];
}

static void
put_decimal(line_t *l, size_t n)
{
	char digits[20];
	size_t count;

	count = 0;
	do {
		digits[count++] = (char)('0' + n % 10);
		n /= 10;
	} while (n != 0);
	while (count > 0 && l->length < LINE - 2)
		l->text[l->length++] = digits[--count];
}

static void
write_line(line_t *l)
{
	l->text[l->length++] = '\n';
	l->text[l->length] = '\0';
	semihost(SYS_WRITE0, l->text);
	l->length = 0;
}

#define	COUNT(array)	(sizeof(array) / sizeof((array)[0]))

/* Whether the helper's result r answers the row v. */
static bool
matches(const smlm_helper_vector_t *v, result_t r)
{
	return (v->nan ? r.nan : r.bits == v->result);
}

/*
 * On a core with an FPU, which reset leaves disabled, full access to it
 * for the privileged code this firmware runs as: the coprocessor access
 * control register's fields for CP10 and CP11, then the barriers after
 * which the next instruction may use the FPU.  A build whose run-time
 * library was compiled for that FPU may use it inside a helper.
 */
static void
enable_fpu(void)
{
#if defined(__ARM_FP)
	volatile uint32_t *const cpacr = (volatile uint32_t *)0xE000ED88u;

	*cpacr |= UINT32_C(0xF) << 20;
	__asm__ volatile ("dsb\n\tisb" ::: "memory");
#endif
}

[[noreturn]] void smlm_qualify_reset(void);
[[noreturn]] void smlm_qualify_fault(void);

[[noreturn]] void
smlm_qualify_reset(void)
{
	size_t rows[COUNT(smlm_helper_names)] = { 0 };
	size_t failed[COUNT(smlm_helper_names)] = { 0 };
	bool all;
	line_t l;

	enable_fpu();
#ifdef SMLM_QUALIFY_SEED_FAULT
	/* The seed: a fault where a helper runs, which must end with status 2. */
	__asm__ volatile ("udf #0");
#endif
	l.length = 0;
	for (size_t i = 0; i < COUNT(smlm_helper_vectors); i++) {
		const smlm_helper_vector_t *v = &smlm_helper_vectors[i];
		result_t r = apply(v);

		rows[v->helper]++;
		if (matches(v, r))
			continue;
		failed[v->helper]++;
		put_text(&l, "mismatch ");
		put_text(&l, smlm_helper_names[v->helper]);
		put_text(&l, " a ");
		put_hex(&l, v->a, 16);
		put_text(&l, " b ");
		put_hex(&l, v->b, 16);
		put_text(&l, v->nan ? " expected a NaN, got " : " expected ");
		if (!v->nan) {
			put_hex(&l, v->result, 16);
			put_text(&l, ", got ");
		}
		put_hex(&l, r.bits, 16);
		write_line(&l);
	}
	all = true;
	for (size_t h = 0; h < COUNT(smlm_helper_names); h++) {
		if (rows[h] == 0)	/* not on the port's list */
			continue;
		put_text(&l, smlm_helper_names[h]);
		put_text(&l, " ");
		put_decimal(&l, rows[h]);
		put_text(&l, " vectors, ");
		put_decimal(&l, failed[h]);
		put_text(&l, " mismatched");
		write_line(&l);
		all = all && failed[h] == 0;
	}
	finish(all ? 0 : 1);
}

/* Any other exception: a fault in a helper or here. */
[[noreturn]] void
smlm_qualify_fault(void)
{
	line_t l;

	l.length = 0;
	put_text(&l, "fault");
	write_line(&l);
	finish(2);
}

typedef void (*vector_t)(void);

/*
 * The vector table: the initial stack pointer, reset, and the system
 * exceptions of Armv6-M, NMI and HardFault.  A core of a later architecture
 * (Armv7-M, Armv8-M) escalates its configurable faults, which reset leaves disabled, to
 * HardFault; the core takes no interrupt, since none is enabled.
 */
[[gnu::section(".vectors"), gnu::used]]
static const vector_t smlm_qualify_vectors[16] = {
	[0] = (vector_t)(uintptr_t)smlm_qualify_stack_top,
	[1] = smlm_qualify_reset,
	[2] = smlm_qualify_fault,
	[3] = smlm_qualify_fault,
	[11] = smlm_qualify_fault,		/* SVCall */
	[14] = smlm_qualify_fault,		/* PendSV */
	[15] = smlm_qualify_fault,		/* SysTick */
};
