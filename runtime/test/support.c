/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#define	_XOPEN_SOURCE	700

#include <signal.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

#include "admission.h"
#include "defs.h"
#include "interp.h"
#include "support.h"
#include "unstopped.h"

/*
 * The watchdog's message, built in a buffer of its own: the handler may
 * call only async-signal-safe functions, so no printf.
 */
typedef struct message message_t;

struct message {
	char	text[512];
	size_t	length;
};

static void	add_number(message_t *m, uint64_t n);
static void	add_text(message_t *m, const char *s);
static void	on_tick(int number);
static void	poll(void *ctx, smlm_fuel_t spent);
static void	work_check_point(smlm_work_model_t *m,
    const smlm_work_pending_t *s);
static void	start_watchdog(void);

const smlm_dispatch_t smlm_strategies[3] = {
	SMLM_DISPATCH_SWITCH,
	SMLM_DISPATCH_GOTO,
	SMLM_DISPATCH_TAIL,
};

const smlm_mode_t smlm_reference_mode = {
	.strategy = SMLM_DISPATCH_SWITCH,
	.block_charging = false,
};

/*
 * The watchdog's state: whether a call is running, whether one has begun
 * since the last tick, and what the running call is for.  The handler reads
 * watching only while a call runs, when nothing writes it.
 */
static volatile sig_atomic_t	calling;
static volatile sig_atomic_t	begun;
static volatile smlm_watch_t	watching;
static bool			watchdog_started;

smlm_mode_t
smlm_mode_number(size_t n)
{
	return ((smlm_mode_t){
		.strategy = smlm_strategies[n / 2],
		.block_charging = n % 2 == 1,
	});
}

const char *
smlm_strategy_name(smlm_dispatch_t strategy)
{
	switch (strategy) {
	case SMLM_DISPATCH_SWITCH:
		return ("switch");
	case SMLM_DISPATCH_GOTO:
		return ("goto");
	case SMLM_DISPATCH_TAIL:
		return ("tail");
	}
	return ("unknown");
}

bool
smlm_is_end(smlm_isa_result_t result)
{
	return (result == SMLM_ISA_RESULT_HALTED ||
	    result == SMLM_ISA_RESULT_FAULTED ||
	    result == SMLM_ISA_RESULT_RETURNED);
}

bool
smlm_same_end(const smlm_call_t *a, const smlm_call_t *b)
{
	if (a->result != b->result)
		return (false);
	if (a->result == SMLM_ISA_RESULT_HALTED)
		return (a->value == b->value);
	if (a->result == SMLM_ISA_RESULT_RETURNED)
		return (a->words == b->words);
	return (a->result == SMLM_ISA_RESULT_FAULTED && a->fault == b->fault);
}

bool
smlm_same_answer(const smlm_call_t *a, const smlm_call_t *b)
{
	if (a->result != b->result || a->left.raw != b->left.raw)
		return (false);
	switch (a->result) {
	case SMLM_ISA_RESULT_OUT_OF_FUEL:
		return (a->needed.raw == b->needed.raw);
	case SMLM_ISA_RESULT_HALTED:
		return (a->value == b->value);
	case SMLM_ISA_RESULT_FAULTED:
		return (a->fault == b->fault);
	case SMLM_ISA_RESULT_RETURNED:
		return (a->words == b->words);
	case SMLM_ISA_RESULT_YIELDED:
	case SMLM_ISA_RESULT_STOPPED:
		return (true);
	}
	return (false);
}

bool
smlm_same_work(const smlm_call_work_t *a, const smlm_call_work_t *b)
{
	return (a->run_charges == b->run_charges &&
	    a->step_checks == b->step_checks && a->polls == b->polls);
}

smlm_stop_reader_t
smlm_polls_reader(smlm_polls_t *polls)
{
	return (smlm_stop_reader(&polls->flag, poll, polls));
}

static void
poll(void *ctx, smlm_fuel_t spent)
{
	smlm_polls_t *polls = ctx;

	if (polls->count < SMLM_POLLS_MAX)
		polls->at[polls->count] = spent.raw;
	polls->count++;
	if (polls->at_poll != NULL)
		polls->at_poll(polls->ctx);
	atomic_store_explicit(&polls->flag,
	    polls->stops && spent.raw >= polls->stop_from,
	    memory_order_relaxed);
}

bool
smlm_same_polls(const smlm_polls_t *a, const smlm_polls_t *b)
{
	uint32_t i;

	for (i = 0; i < a->count && i < SMLM_POLLS_MAX; i++)
		if (i >= b->count || a->at[i] != b->at[i])
			return (false);
	return (a->count == b->count);
}

bool
smlm_polls_apart(const smlm_polls_t *polls, uint32_t spent)
{
	uint32_t before, i;

	if (polls->count > SMLM_POLLS_MAX)
		return (false);
	before = 0;
	for (i = 0; i < polls->count; i++) {
		if (polls->at[i] <= before ||
		    polls->at[i] - before > SMLM_ISA_POLL)
			return (false);
		before = polls->at[i];
	}
	return (spent >= before && spent - before <= SMLM_ISA_POLL);
}

smlm_work_model_t
smlm_work_begin(const smlm_advance_t *advances, uint32_t quantum)
{
	return ((smlm_work_model_t){
		.advances = advances,
		.quantum = quantum,
		.window = quantum < SMLM_ISA_POLL ? quantum : SMLM_ISA_POLL,
		.per_step = advances == NULL,
		.at_check_point = true,
	});
}

/*
 * A check point at the step s, or the per-step path for code without
 * advances.  The window there equals the interpreter's, since each paid
 * advance is the sum of its run's prices; inside a paid run the interpreter's
 * is lower.
 */
static void
work_check_point(smlm_work_model_t *m, const smlm_work_pending_t *s)
{
	m->per_step = m->advances == NULL || s->resumes ||
	    m->advances[s->pc] == 0 ||
	    m->advances[s->pc] > m->window;
	if (!m->per_step)
		m->work.run_charges++;
}

void
smlm_work_step(smlm_work_model_t *m, const smlm_work_pending_t *s)
{
	uint32_t left = m->quantum - s->spent;

	if (!m->per_step && m->at_check_point)
		work_check_point(m, s);
	if (m->per_step) {
		m->work.step_checks++;
		if (s->price > m->window && s->price <= left) {
			m->work.polls++;
			m->polls.at[m->polls.count++] = s->spent;
			if (s->stopped)
				return;
			m->window = left < SMLM_ISA_POLL ? left : SMLM_ISA_POLL;
			work_check_point(m, s);
			if (m->per_step)
				m->work.step_checks++;
		}
	}
	if (s->price <= m->window)
		m->window -= s->price;
	m->at_check_point = !smlm_plain((smlm_isa_opcode_t)s->op);
}

bool
smlm_read_saved(const smlm_process_t *process, smlm_saved_t *saved)
{
	uint32_t level;

	memset(saved, 0, sizeof(*saved));
	saved->status = smlm_process_status(process);
	saved->pc = smlm_process_pc(process).raw;
	saved->base = smlm_process_base(process).raw;
	saved->region = smlm_process_region(process);
	saved->depth = smlm_process_depth(process);
	if (saved->depth > SMLM_ISA_REGION_MARKS)
		return (false);
	for (level = 1; level <= saved->depth; level++)
		if (!smlm_process_mark(process, level,
		    &saved->marks[level - 1]))
			return (false);
	return (!smlm_process_mark(process, saved->depth + 1,
	    &(smlm_region_state_t){ 0 }));
}

bool
smlm_same_saved(const smlm_saved_t *a, const smlm_saved_t *b)
{
	uint32_t i;

	if (a->status != b->status || a->pc != b->pc || a->base != b->base ||
	    a->depth != b->depth ||
	    a->depth > SMLM_ISA_REGION_MARKS ||
	    a->region.bump != b->region.bump ||
	    a->region.ceiling != b->region.ceiling)
		return (false);
	for (i = 0; i < a->depth; i++)
		if (a->marks[i].bump != b->marks[i].bump ||
		    a->marks[i].ceiling != b->marks[i].ceiling)
			return (false);
	return (true);
}

bool
smlm_same_state(const smlm_process_t *a, const uint32_t *slots_a,
    const smlm_process_t *b, const uint32_t *slots_b, uint32_t words)
{
	smlm_saved_t sa, sb;

	return (smlm_read_saved(a, &sa) && smlm_read_saved(b, &sb) &&
	    smlm_same_saved(&sa, &sb) &&
	    memcmp(slots_a, slots_b, words * sizeof(uint32_t)) == 0);
}

smlm_call_t
smlm_watched_interpret(const smlm_watch_t *watch, smlm_process_t *process,
    smlm_fuel_t quantum, smlm_call_work_t *work, smlm_pc_counts_t *pc_counts)
{
	static const _Atomic uint32_t always_set = 1;
	smlm_stop_reader_t stop = watch->polls != NULL ?
	    smlm_polls_reader(watch->polls) : watch->stopped ?
	    smlm_stop_reader(&always_set, NULL, NULL) : smlm_unstopped;
	smlm_call_t got;

	if (!watchdog_started)
		start_watchdog();
	watching = *watch;
	begun = 1;
	calling = 1;
	got = smlm_interpret_by(watch->mode.strategy, process, quantum, &stop,
	    work, pc_counts);
	calling = 0;
	return (got);
}

/* Ticks every second of the program's CPU time (see support.h). */
static void
start_watchdog(void)
{
	struct sigaction action;
	struct itimerval every_second;

	memset(&action, 0, sizeof(action));
	action.sa_handler = on_tick;
	action.sa_flags = SA_RESTART;
	sigemptyset(&action.sa_mask);
	every_second = (struct itimerval){
		.it_interval = { .tv_sec = 1 },
		.it_value = { .tv_sec = 1 },
	};
	if (sigaction(SIGVTALRM, &action, NULL) != 0 ||
	    setitimer(ITIMER_VIRTUAL, &every_second, NULL) != 0)
		abort();
	watchdog_started = true;
}

/*
 * A tick: a call running with none begun since the last tick has run for a
 * second or more.
 */
static void
on_tick(int number SMLM_UNUSED)
{
	message_t m = { .length = 0 };

	if (calling && !begun) {
		add_text(&m, "watchdog: ");
		add_text(&m, watching.what != NULL ? watching.what :
		    "a program");
		if (watching.seed != 0) {
			add_text(&m, ", seed ");
			add_number(&m, watching.seed);
		}
		add_text(&m, ": call ");
		add_number(&m, watching.call);
		add_text(&m, " under the ");
		add_text(&m, smlm_strategy_name(watching.mode.strategy));
		add_text(&m, " strategy with block charging ");
		add_text(&m, watching.mode.block_charging ? "on" : "off");
		add_text(&m, " has run for a second of CPU time without "
		    "returning: a run that escapes its fuel?");
		if (watching.seed != 0) {
			add_text(&m, "; rerun with SMLM_SEED=");
			add_number(&m, watching.seed);
		}
		add_text(&m, "\n");
		(void)write(STDERR_FILENO, m.text, m.length);
		abort();
	}
	begun = 0;
}

/* Appends s, as much of it as fits. */
static void
add_text(message_t *m, const char *s)
{
	while (*s != '\0' && m->length < sizeof(m->text))
		m->text[m->length++] = *s++;
}

static void
add_number(message_t *m, uint64_t n)
{
	char digits[20];
	size_t count;

	count = 0;
	do {
		digits[count++] = (char)('0' + n % 10);
		n /= 10;
	} while (n != 0);
	while (count > 0 && m->length < sizeof(m->text))
		m->text[m->length++] = digits[--count];
}
