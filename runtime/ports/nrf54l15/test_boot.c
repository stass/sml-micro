/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test firmware of the nRF54L15 port's run frame, one case per build
 * (SMLM_NRF54L15_CASE_<name>), each with the build identifier
 * SMLM_NRF54L15_BUILD.  Every case takes its one line from the runner
 * through the run frame, so a test runs only after a start line, and
 * then:
 *
 *   pass           writes one line of its own and passes;
 *   restart        resets itself, so its block never ends;
 *   early_reset    resets itself before every other ready line, by a mark
 *                  kept in memory startup neither copies nor clears, then
 *                  passes;
 *   watchdog       starts a watchdog and resets itself before its ready
 *                  line, unless the watchdog is running or its expiry
 *                  caused this boot, so the boot after reports a watchdog
 *                  running;
 *   fault          executes a permanently undefined instruction, at the
 *                  label smlm_nrf54l15_undefined, so the fault record
 *                  names the instruction's address;
 *   fault_outside  moves the main stack pointer, and its limit, into a
 *                  buffer outside the main stack before the same
 *                  instruction, so the fault record says the frame is
 *                  missing;
 *   lockup         sets FAULTMASK, so the same instruction's fault arrives
 *                  at HardFault's priority and locks the core up: the chip
 *                  resets, and the next ready line reports the lockup,
 *                  unless the debug port's power request still stands, when
 *                  the board stays silent;
 *   stack_limit   moves the stack into a buffer whose lowest bytes are a
 *                  guard below the stack's limit, and pushes until past
 *                  the guard; the limit faults first and the record says
 *                  the guard is intact.  Built with
 *                  SMLM_NRF54L15_SEED_NO_STACK_LIMIT, the limit register
 *                  is cleared instead, the pushes overwrite the guard, and
 *                  the test fails;
 *   trace_line     writes a trace record of the most bytes a line carries,
 *                  then one of a byte more, which the writer refuses with
 *                  nothing sent, and passes when both did as they should;
 *   dma            hands the receiver a range in RRAM and a range ending
 *                  past the linked RAM, each refused with no register
 *                  written and no transfer started, then receives the
 *                  runner's bytes by EasyDMA, asked for by a line, and
 *                  checks them; with no bytes by its deadline it fails;
 *   upper_ram      checks the pattern an earlier run left in RAM above the
 *                  link, below the coprocessor's saved context, reporting
 *                  the generation it found, then writes and reads back the
 *                  next generation's pattern for the run after, and fails
 *                  when the earlier pattern was found changed.  Built with
 *                  SMLM_NRF54L15_SEED_RAM_LOST, it changes the pattern's
 *                  last word after the read-back, and the run after fails.
 */

#include <stdint.h>

#if defined(SMLM_NRF54L15_CASE_dma)
#include "nrf.h"
#endif
#include "nrf54l15.h"
#include "smlm_run.h"

#ifndef SMLM_NRF54L15_BUILD
#error "SMLM_NRF54L15_BUILD names the build on the ready line"
#endif

#if defined(SMLM_NRF54L15_CASE_fault_outside)
/* A stack for the fault's frame, outside the main stack's range. */
[[gnu::aligned(8)]] static uint8_t smlm_nrf54l15_outside[256];
#endif

#if defined(SMLM_NRF54L15_CASE_early_reset)
/* The mark of a boot that reset itself early, kept across that reset. */
enum { SMLM_NRF54L15_EARLY_MARK = 0x6561726cu };
[[gnu::section(".noinit")]] static uint32_t smlm_nrf54l15_early_mark;
#endif

#if defined(SMLM_NRF54L15_CASE_watchdog)
/* Five seconds of the 32.768 kHz clock, well inside the run's deadline. */
enum { SMLM_NRF54L15_WATCHDOG_TICKS = 5 * 32768 };
#endif

#if defined(SMLM_NRF54L15_CASE_stack_limit)
extern uint32_t smlm_nrf54l15_stack_limit[];

enum {
	SMLM_NRF54L15_OVERRUN_BYTES = 512,
	SMLM_NRF54L15_GUARD_BYTES = 64,
	SMLM_NRF54L15_GUARD_BYTE = 0xa5,
};

/* The overrun's stack; its lowest GUARD_BYTES lie below its limit. */
[[gnu::aligned(8)]] static uint8_t
    smlm_nrf54l15_overrun[SMLM_NRF54L15_OVERRUN_BYTES];

static bool
guard_intact(void)
{
	for (int i = 0; i < SMLM_NRF54L15_GUARD_BYTES; i++)
		if (smlm_nrf54l15_overrun[i] != SMLM_NRF54L15_GUARD_BYTE)
			return (false);
	return (true);
}

static void
report_guard(void)
{
	(void)smlm_nrf54l15_write_out(guard_intact() ?
	    "stack guard intact" : "stack guard overwritten");
}

/*
 * Moves the stack into the overrun buffer with its limit above the guard
 * and lowers it 32 bytes at a time, storing a word at each step, until
 * it reaches the buffer's start.  The limit stops the first push below it, before it
 * writes; without a limit the pushes overwrite the guard and the stack
 * comes back.
 */
static void
overrun(void)
{
	uintptr_t limit = (uintptr_t)smlm_nrf54l15_overrun +
	    SMLM_NRF54L15_GUARD_BYTES;
	uintptr_t main_limit = (uintptr_t)smlm_nrf54l15_stack_limit;
	uintptr_t main_limit_set;

	__asm__ volatile ("mrs %0, msplim" : "=r"(main_limit_set));
	(void)smlm_nrf54l15_write_out(main_limit_set == main_limit ?
	    "stack limit set" : "stack limit not set");
#ifdef SMLM_NRF54L15_SEED_NO_STACK_LIMIT
	limit = 0;
#endif
	for (int i = 0; i < SMLM_NRF54L15_GUARD_BYTES; i++)
		smlm_nrf54l15_overrun[i] = SMLM_NRF54L15_GUARD_BYTE;
	__asm__ volatile (
	    "mov r4, sp\n\t"
	    "msr msplim, %[limit]\n\t"
	    "mov sp, %[top]\n"
	    "1:\n\t"
	    "sub sp, sp, #32\n\t"
	    "str %[top], [sp]\n\t"
	    "cmp sp, %[bottom]\n\t"
	    "bhi 1b\n\t"
	    "mov sp, r4\n\t"
	    "msr msplim, %[main_limit]"
	    :
	    : [limit] "r"(limit),
	      [top] "r"(smlm_nrf54l15_overrun + sizeof(smlm_nrf54l15_overrun)),
	      [bottom] "r"(smlm_nrf54l15_overrun),
	      [main_limit] "r"(main_limit)
	    : "r4", "cc", "memory");
}
#endif

#if defined(SMLM_NRF54L15_CASE_dma)
extern uint8_t smlm_nrf54l15_ram_end[];

enum {
	SMLM_NRF54L15_DMA_BYTES = 16,
	/* The runner's bytes come a fraction of a second after the line. */
	SMLM_NRF54L15_DMA_WAIT = 2 * SMLM_NRF54L15_TICK_HZ,
	/*
	 * Reads of the ready event after a refused arm: a started receive
	 * buffers its registers within a few cycles; a thousand reads, at
	 * least 8 us at 128 MHz, outlast that many times over.
	 */
	SMLM_NRF54L15_READY_READS = 1000,
};

#define	SMLM_NRF54L15_DMA_SEND	"dma send"

/* What the runner sends after the line asking for it. */
static const uint8_t smlm_nrf54l15_dma_expected[SMLM_NRF54L15_DMA_BYTES] = {
	'0', '1', '2', '3', '4', '5', '6', '7',
	'8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
};

static uint8_t smlm_nrf54l15_dma_buffer[SMLM_NRF54L15_DMA_BYTES];

/*
 * Whether the receiver refuses [at, at + DMA_BYTES): refused, with the
 * transfer's registers as they were and no transfer started.
 */
static bool
dma_refuses(uintptr_t at)
{
	uint32_t ptr = NRF_UARTE20_S->DMA.RX.PTR;
	uint32_t maxcnt = NRF_UARTE20_S->DMA.RX.MAXCNT;

	NRF_UARTE20_S->EVENTS_DMA.RX.READY = 0;
	if (smlm_nrf54l15_receive_arm((uint8_t *)at, SMLM_NRF54L15_DMA_BYTES))
		return (false);
	for (uint32_t i = 0; i < SMLM_NRF54L15_READY_READS; i++)
		if (NRF_UARTE20_S->EVENTS_DMA.RX.READY != 0)
			return (false);
	return (NRF_UARTE20_S->DMA.RX.PTR == ptr &&
	    NRF_UARTE20_S->DMA.RX.MAXCNT == maxcnt);
}

/*
 * The receive of the runner's bytes, armed before the line that asks for
 * them.  The lines themselves are the transmits, each checked by the
 * runner through the block's checksum.  A status per failure: 3, a range
 * outside RAM armed; 4, no bytes by the deadline; 5, other bytes; 6, the
 * buffer in RAM refused.
 */
static void
dma_case(void)
{
	uint64_t until;

	if (!dma_refuses((uintptr_t)smlm_nrf54l15_dma_expected)) {
		(void)smlm_nrf54l15_write_out("dma rram armed");
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 3);
	}
	if (!dma_refuses((uintptr_t)smlm_nrf54l15_ram_end -
	    SMLM_NRF54L15_DMA_BYTES / 2)) {
		(void)smlm_nrf54l15_write_out("dma past ram armed");
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 3);
	}
	(void)smlm_nrf54l15_write_out("dma refused");
	if (!smlm_nrf54l15_receive_arm(smlm_nrf54l15_dma_buffer,
	    sizeof(smlm_nrf54l15_dma_buffer))) {
		(void)smlm_nrf54l15_write_out("dma buffer refused");
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 6);
	}
	(void)smlm_nrf54l15_write_out(SMLM_NRF54L15_DMA_SEND);
	until = smlm_nrf54l15_now() + SMLM_NRF54L15_DMA_WAIT;
	while (!smlm_nrf54l15_receive_done() && smlm_nrf54l15_now() < until)
		;
	if (!smlm_nrf54l15_receive_done()) {
		smlm_nrf54l15_receive_stop();
		(void)smlm_nrf54l15_write_out("dma deadline");
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 4);
	}
	smlm_nrf54l15_receive_stop();
	for (size_t i = 0; i < sizeof(smlm_nrf54l15_dma_buffer); i++)
		if (smlm_nrf54l15_dma_buffer[i] !=
		    smlm_nrf54l15_dma_expected[i]) {
			(void)smlm_nrf54l15_write_out("dma bytes differ");
			smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 5);
		}
	(void)smlm_nrf54l15_write_out("dma received");
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
}
#endif

#if defined(SMLM_NRF54L15_CASE_upper_ram)
/* The linked RAM's end and the coprocessor's saved context, the top of RAM. */
extern uint8_t smlm_nrf54l15_ram_end[];
extern uint8_t smlm_nrf54l15_context_start[];

enum {
	/* "uram": the header of a pattern an earlier run wrote. */
	SMLM_NRF54L15_UPPER_MAGIC = 0x7572616du,
	SMLM_NRF54L15_UPPER_HEADER_WORDS = 3,
};

/* The pattern's word at index of generation; no two neighbors alike. */
static uint32_t
upper_word(uint32_t generation, uint32_t index)
{
	uint32_t x = (generation * 0x9e3779b9u) ^ (index * 0x85ebca6bu);

	x ^= x >> 16;
	x *= 0x7feb352du;
	x ^= x >> 15;
	return (x);
}

/*
 * The range above the link, as words, and its length: empty when the link
 * reaches the saved context.
 */
static volatile uint32_t *
upper_range(uint32_t *words)
{
	uintptr_t start = (uintptr_t)smlm_nrf54l15_ram_end;
	uintptr_t end = (uintptr_t)smlm_nrf54l15_context_start;

	*words = start < end ? (uint32_t)(end - start) / 4 : 0;
	return ((volatile uint32_t *)start);
}

/* Eight hex digits of value after prefix, as one out line. */
static void
write_hex(const char *prefix, uint32_t value)
{
	char text[48];
	size_t n = 0;

	while (prefix[n] != '\0' && n < sizeof(text) - 9) {
		text[n] = prefix[n];
		n++;
	}
	for (int shift = 28; shift >= 0; shift -= 4)
		text[n++] = "0123456789abcdef"[(value >> shift) & 0xf];
	text[n] = '\0';
	(void)smlm_nrf54l15_write_out(text);
}

/* The first index from index where the range differs from generation's. */
static uint32_t
upper_differs(volatile const uint32_t *ram, uint32_t words,
    uint32_t generation, uint32_t index)
{
	for (; index < words; index++)
		if (ram[index] != upper_word(generation, index))
			break;
	return (index);
}

/*
 * A status per failure: 3, no range above the link; 4, a pattern found
 * whose words differ; 5, the read-back of the written pattern differs.
 */
static void
upper_ram_case(void)
{
	uint32_t words, generation, at;
	volatile uint32_t *ram = upper_range(&words);
	bool lost = false;

	if (words <= SMLM_NRF54L15_UPPER_HEADER_WORDS)
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 3);
	write_hex("upper ram words ", words);
	generation = ram[1];
	if (ram[0] == SMLM_NRF54L15_UPPER_MAGIC &&
	    ram[2] == upper_word(generation, 2)) {
		write_hex("upper ram kept ", generation);
		at = upper_differs(ram, words, generation,
		    SMLM_NRF54L15_UPPER_HEADER_WORDS);
		if (at != words) {
			write_hex("upper ram lost at ", (uint32_t)(uintptr_t)
			    (ram + at));
			lost = true;
		}
		generation++;
	} else {
		(void)smlm_nrf54l15_write_out("upper ram fresh");
		generation = 1;
	}
	for (uint32_t i = SMLM_NRF54L15_UPPER_HEADER_WORDS; i < words; i++)
		ram[i] = upper_word(generation, i);
	ram[0] = SMLM_NRF54L15_UPPER_MAGIC;
	ram[1] = generation;
	ram[2] = upper_word(generation, 2);
	at = upper_differs(ram, words, generation,
	    SMLM_NRF54L15_UPPER_HEADER_WORDS);
	if (at != words) {
		write_hex("upper ram read back differs at ",
		    (uint32_t)(uintptr_t)(ram + at));
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 5);
	}
#ifdef SMLM_NRF54L15_SEED_RAM_LOST
	ram[words - 1] = ~ram[words - 1];
#endif
	write_hex("upper ram wrote ", generation);
	/* A loss fails the run only after the next generation is written. */
	if (lost)
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 4);
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
}
#endif

void
smlm_nrf54l15_fault_lines(void)
{
#if defined(SMLM_NRF54L15_CASE_stack_limit)
	report_guard();
#endif
}

void
smlm_nrf54l15_main(void)
{
#if defined(SMLM_NRF54L15_CASE_early_reset)
	if (smlm_nrf54l15_early_mark != SMLM_NRF54L15_EARLY_MARK) {
		smlm_nrf54l15_early_mark = SMLM_NRF54L15_EARLY_MARK;
		smlm_nrf54l15_reset_now();
	}
	smlm_nrf54l15_early_mark = 0;
#elif defined(SMLM_NRF54L15_CASE_watchdog)
	smlm_nrf54l15_boot_t boot = smlm_nrf54l15_boot();

	if (!boot.watchdog_running && !boot.watchdog_reset) {
		smlm_nrf54l15_watchdog_start(SMLM_NRF54L15_WATCHDOG_TICKS);
		smlm_nrf54l15_reset_now();
	}
#endif

	smlm_nrf54l15_run_begin(SMLM_NRF54L15_BUILD);

#if defined(SMLM_NRF54L15_CASE_pass) || \
    defined(SMLM_NRF54L15_CASE_early_reset) || \
    defined(SMLM_NRF54L15_CASE_watchdog)
	(void)smlm_nrf54l15_write_out("pass");
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
#elif defined(SMLM_NRF54L15_CASE_restart)
	smlm_nrf54l15_reset_now();
#elif defined(SMLM_NRF54L15_CASE_fault)
	/*
	 * The instruction at a global label of no type, so the ELF's symbol
	 * table gives its address as it is, which the board case compares
	 * with the fault record's return address.
	 */
	__asm__ volatile (
	    ".globl smlm_nrf54l15_undefined\n"
	    "smlm_nrf54l15_undefined:\n\t"
	    "udf #0");
#elif defined(SMLM_NRF54L15_CASE_fault_outside)
	__asm__ volatile (
	    "msr msplim, %0\n\t"
	    "mov sp, %1\n\t"
	    "udf #0"
	    : : "r"(smlm_nrf54l15_outside),
	    "r"(smlm_nrf54l15_outside + sizeof(smlm_nrf54l15_outside)));
#elif defined(SMLM_NRF54L15_CASE_lockup)
	__asm__ volatile ("cpsid f\n\tudf #0");
#elif defined(SMLM_NRF54L15_CASE_stack_limit)
	overrun();
	report_guard();
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 1);
#elif defined(SMLM_NRF54L15_CASE_trace_line)
	{
		static uint8_t record[SMLM_RUN_RECORD_BYTES + 1];
		bool longest, past;

		for (size_t i = 0; i < sizeof(record); i++)
			record[i] = (uint8_t)i;
		longest = smlm_nrf54l15_write_trace(record,
		    SMLM_RUN_RECORD_BYTES);
		past = smlm_nrf54l15_write_trace(record, sizeof(record));
		if (longest && !past)
			smlm_nrf54l15_run_end(SMLM_RUN_RESULT_PASSED, 0);
		smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 1);
	}
#elif defined(SMLM_NRF54L15_CASE_dma)
	dma_case();
#elif defined(SMLM_NRF54L15_CASE_upper_ram)
	upper_ram_case();
#else
#error "no SMLM_NRF54L15_CASE_ for this build"
#endif
	smlm_nrf54l15_run_end(SMLM_RUN_RESULT_FAILED, 2);
}
