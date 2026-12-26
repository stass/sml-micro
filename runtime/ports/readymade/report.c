/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include "report.h"
#include "slot_rules.h"

/* The time after which a line that found no room is offered again, at most. */
#define	ROOM_PAUSES	50

static_assert(SMLM_HEALTH_CALLERS == SMLM_SLOT_REPORT_CALLERS,
    "a report has a line for each caller that the engine gives");

/* ---- a line ------------------------------------------------------------- */

/*
 * The one writer of a line's bytes.  The line's room holds every line of the
 * format with the newline that goes before an opening one, so a line that it does
 * not hold is a fault of the firmware's own words.
 */
static void
put(smlm_ready_report_t *r, char c)
{
	if (r->length == sizeof(r->line))
		__builtin_trap();
	r->line[r->length++] = c;
}

static void
put_text(smlm_ready_report_t *r, const char *text)
{
	for (; *text != '\0'; text++)
		put(r, *text);
}

/* The count low hex digits of value, the highest first. */
static void
put_hex(smlm_ready_report_t *r, uint32_t value, uint32_t count)
{
	while (count-- > 0)
		put(r, "0123456789abcdef"[value >> 4 * count & 0xF]);
}

/* A line begins with the tag of its kind. */
static void
begin(smlm_ready_report_t *r, smlm_slot_line_kind_t kind)
{
	smlm_slot_line_kind_info_t info = { .tag = "" };

	(void)smlm_slot_line_kind_lookup(kind, &info);
	put_text(r, info.tag);
	r->last = kind;
}

static void
add_name(smlm_ready_report_t *r, const char *name)
{
	put(r, ' ');
	put_text(r, name);
}

static void
add_word(smlm_ready_report_t *r, uint32_t value)
{
	put(r, ' ');
	put_hex(r, value, 2 * sizeof(value));
}

/* A line of a kind without fields, and one of a single number. */
static void
plain_line(smlm_ready_report_t *r, smlm_slot_line_kind_t kind)
{
	begin(r, kind);
}

static void
word_line(smlm_ready_report_t *r, smlm_slot_line_kind_t kind, uint32_t value)
{
	begin(r, kind);
	add_word(r, value);
}

/* ---- the words ---------------------------------------------------------- */

/* The rule by which the load refused the image. */
static const char *
rule_of(smlm_err err, uint32_t rule)
{
	switch (rule) {
	case SMLM_RULE_NONE:
		break;
	case SMLM_RULE_BINDING_REFUSED:
		return ("binding_refused");
	case SMLM_RULE_FIRMWARE_UNIT_BOUND:
		return ("firmware_unit_bound");
	case SMLM_RULE_PIN_BOUND_TWICE:
		return ("pin_bound_twice");
	case SMLM_RULE_PLACES_EXCEEDED:
		return ("places_exceeded");
	case SMLM_RULE_IDENTITY_BOUND_TWICE:
		return ("identity_bound_twice");
	case SMLM_RULE_BINDING_WITHOUT_NEED:
		return ("binding_without_need");
	case SMLM_RULE_BINDING_OF_ANOTHER_KIND:
		return ("binding_of_another_kind");
	case SMLM_RULE_SETTING_NOT_ADMITTED:
		return ("setting_not_admitted");
	case SMLM_RULE_NEED_UNBOUND:
		return ("need_unbound");
	case SMLM_RULE_REQUEST_FINDS_NO_ENTRY:
		return (SMLM_SLOT_RULE_NO_SUCH_DEVICE);
	case SMLM_RULE_REQUESTED_VALUE_REFUSED:
		return ("requested_value_refused");
	case SMLM_RULE_REQUESTED_END_REFUSED:
		return ("requested_end_refused");
	case SMLM_RULE_FIRMWARE_UNIT_REQUESTED:
		return ("firmware_unit_requested");
	case SMLM_RULE_REQUESTED_PIN_IN_USE:
		return ("requested_pin_in_use");
	case SMLM_RULE_REQUESTED_PLACES_TAKEN:
		return ("requested_places_taken");
	case SMLM_RULE_REQUESTED_IDENTITY_IN_USE:
		return ("requested_identity_in_use");
	case SMLM_RULE_UNIT_CHECK_REFUSED:
		return ("unit_check_refused");
	}
	switch (err) {
	case SMLM_ERR_IMAGE:
		return (SMLM_SLOT_RULE_IMAGE);
	case SMLM_ERR_MEMORY:
		return (SMLM_SLOT_RULE_MEMORY);
	case SMLM_ERR_UNSUPPORTED:
		return (SMLM_SLOT_RULE_UNSUPPORTED);
	default:
		return ("load");
	}
}

static const char *
app_word(uint32_t state)
{
	smlm_slot_app_state_info_t info = { .name = "" };

	(void)smlm_slot_app_state_lookup(state == SMLM_APP_ADMITTED ?
	    SMLM_SLOT_APP_STATE_ADMITTED : state == SMLM_APP_RUNNING ?
	    SMLM_SLOT_APP_STATE_RUNNING : state == SMLM_APP_ESCALATED ?
	    SMLM_SLOT_APP_STATE_ESCALATED : SMLM_SLOT_APP_STATE_STOPPED, &info);
	return (info.name);
}

static const char *
process_word(uint32_t state)
{
	smlm_slot_process_state_info_t info = { .name = "" };

	(void)smlm_slot_process_state_lookup(state == SMLM_PROCESS_LIVE ?
	    SMLM_SLOT_PROCESS_STATE_LIVE : state == SMLM_PROCESS_RESTARTING ?
	    SMLM_SLOT_PROCESS_STATE_RESTARTING : SMLM_SLOT_PROCESS_STATE_STOPPED,
	    &info);
	return (info.name);
}

/* ---- the report --------------------------------------------------------- */

/* The next name of the need's kind that the board can give, or none. */
static bool
name_line(smlm_ready_report_t *r)
{
	const smlm_kind_t *kind = &r->kinds[r->state.refusal.kind];
	const smlm_device_t *device;

#ifdef SMLM_READYMADE_SEED_ASKED_NAME
	/* Seeded fault: the name that the image asked for is said too. */
	if (r->names++ == 0) {
		begin(r, SMLM_SLOT_LINE_KIND_NAME);
		add_name(r, r->state.refusal.asked.untrusted);
		return (true);
	}
#endif
	while (r->names < SMLM_SLOT_REPORT_NAMES &&
	    r->index < r->board->device_count) {
		device = &r->board->devices[r->index++];
		if (device->kind != kind ||
		    r->board->units[device->unit].firmware != 0)
			continue;
		begin(r, SMLM_SLOT_LINE_KIND_NAME);
		add_name(r, device->name);
		r->names++;
		return (true);
	}
	return (false);
}

/* What follows the need's line: who has it, or what the board has instead. */
static bool
after_need(smlm_ready_report_t *r)
{
	const smlm_device_refusal_t *refusal = &r->state.refusal;

	if (refusal->rule == SMLM_RULE_REQUEST_FINDS_NO_ENTRY)
		return (name_line(r));
	if (refusal->holder == SMLM_HOLDER_FIRMWARE) {
		plain_line(r, SMLM_SLOT_LINE_KIND_RESERVED);
		return (true);
	}
	if (refusal->holder == SMLM_HOLDER_NONE ||
	    refusal->holder_need == SMLM_NONE)
		return (false);
	word_line(r, SMLM_SLOT_LINE_KIND_HOLDER, refusal->holder_need);
	return (true);
}

/* The line of the process slot after those said, or of those left out. */
static bool
process_line(smlm_ready_report_t *r)
{
	const smlm_process_health_t *p = &r->state.processes[r->index];

	if (r->index == r->state.app.processes)
		return (false);
	if (r->index == SMLM_SLOT_REPORT_PROCESSES) {
		word_line(r, SMLM_SLOT_LINE_KIND_MORE,
		    r->state.app.processes - r->index);
		return (true);
	}
	begin(r, SMLM_SLOT_LINE_KIND_PROCESS);
	add_word(r, r->index);
	add_word(r, p->class_index);
	add_name(r, process_word(p->state));
	add_word(r, p->restarts);
	r->index++;
	return (true);
}

/* The next caller of the faulted process that was said, or the next process. */
static bool
after_fault(smlm_ready_report_t *r)
{
	const uint32_t process = r->index - 1;

	if (r->callers == r->state.caller_counts[process])
		return (process_line(r));
	word_line(r, SMLM_SLOT_LINE_KIND_CALLER,
	    r->state.callers[process][r->callers++]);
	return (true);
}

/* How the process that was said last ended, or the next process. */
static bool
after_process(smlm_ready_report_t *r)
{
	const smlm_process_health_t *p = &r->state.processes[r->index - 1];

	if (p->end == SMLM_END_RETURNED) {
		plain_line(r, SMLM_SLOT_LINE_KIND_RETURNED);
		return (true);
	}
	if (p->end == SMLM_END_FAULTED) {
		begin(r, SMLM_SLOT_LINE_KIND_FAULTED);
		add_name(r, p->fault);
		add_word(r, p->fault_at);
		r->callers = 0;
		return (true);
	}
	return (process_line(r));
}

/* What became of a present slot's image. */
static void
outcome_line(smlm_ready_report_t *r)
{
	begin(r, r->state.load);
	if (r->state.load == SMLM_SLOT_LINE_KIND_REFUSED)
		add_name(r, r->state.rule);
	else if (r->state.load == SMLM_SLOT_LINE_KIND_APP)
		add_name(r, app_word(r->state.app.state));
}

static void
slot_line(smlm_ready_report_t *r)
{
	if (r->state.slot == SMLM_SLOT_SLOT_STATE_NONE) {
		plain_line(r, SMLM_SLOT_LINE_KIND_NONE);
	} else if (r->state.slot == SMLM_SLOT_SLOT_STATE_FOREIGN) {
		plain_line(r, SMLM_SLOT_LINE_KIND_FOREIGN);
	} else {
		begin(r, SMLM_SLOT_LINE_KIND_PRESENT);
		put(r, ' ');
		for (size_t i = 0; i < sizeof(r->state.digest); i++)
			put_hex(r, r->state.digest[i], 2);
	}
}

/*
 * The line after the last one, without the closing one, which this leaves to the
 * caller by false.
 */
static bool
line_after(smlm_ready_report_t *r)
{
	switch (r->last) {
	case SMLM_SLOT_LINE_KIND_IDENTITY:
		slot_line(r);
		return (true);
	case SMLM_SLOT_LINE_KIND_PRESENT:
		outcome_line(r);
		return (true);
	case SMLM_SLOT_LINE_KIND_REFUSED:
		if (r->state.refusal.rule == SMLM_RULE_NONE)
			return (false);
		word_line(r, SMLM_SLOT_LINE_KIND_NEED, r->state.refusal.need);
		return (true);
	case SMLM_SLOT_LINE_KIND_NEED:
		return (after_need(r));
	case SMLM_SLOT_LINE_KIND_NAME:
		return (name_line(r));
	case SMLM_SLOT_LINE_KIND_APP:
	case SMLM_SLOT_LINE_KIND_RETURNED:
		return (process_line(r));
	case SMLM_SLOT_LINE_KIND_FAULTED:
	case SMLM_SLOT_LINE_KIND_CALLER:
		return (after_fault(r));
	case SMLM_SLOT_LINE_KIND_PROCESS:
		return (after_process(r));
	case SMLM_SLOT_LINE_KIND_NONE:
	case SMLM_SLOT_LINE_KIND_FOREIGN:
	case SMLM_SLOT_LINE_KIND_DAMAGED:
	case SMLM_SLOT_LINE_KIND_HOLDER:
	case SMLM_SLOT_LINE_KIND_RESERVED:
	case SMLM_SLOT_LINE_KIND_ENDED:
	case SMLM_SLOT_LINE_KIND_MORE:
	case SMLM_SLOT_LINE_KIND_SILENT:
	case SMLM_SLOT_LINE_KIND_STARTED:
	case SMLM_SLOT_LINE_KIND_ADVERTISES:
	case SMLM_SLOT_LINE_KIND_CONNECTED:
	case SMLM_SLOT_LINE_KIND_OUTSTANDING:
	case SMLM_SLOT_LINE_KIND_CLOSE:
		return (false);
	}
	return (false);
}

/* Makes the next line; false after the closing one, which ends the report. */
static bool
next_line(smlm_ready_report_t *r)
{
	if (r->last == SMLM_SLOT_LINE_KIND_CLOSE)
		return (false);
	r->sent = r->length = 0;
	if (!line_after(r))
		plain_line(r, SMLM_SLOT_LINE_KIND_CLOSE);
	put(r, '\n');
	return (true);
}

/*
 * The first line: the identity line, after a newline that ends what an earlier
 * report left of a line.
 */
static void
open_report(smlm_ready_report_t *r)
{
	r->sent = r->length = 0;
	put(r, '\n');
	put_text(r, r->identity);
	r->last = SMLM_SLOT_LINE_KIND_IDENTITY;
	r->index = r->names = 0;
	r->telling = true;
}

/* ---- the state ---------------------------------------------------------- */

static uint32_t
listed(const smlm_ready_report_t *r)
{
	return (r->state.app.processes < SMLM_SLOT_REPORT_PROCESSES ?
	    r->state.app.processes : SMLM_SLOT_REPORT_PROCESSES);
}

/* The one app of this firmware. */
static const smlm_app_id_t the_app = { .number = 1 };

/* Reads what the engine says now of the app and the processes listed. */
static void
look(smlm_ready_report_t *r)
{
	if (r->engine == NULL)
		return;
	(void)smlm_health_app(r->engine, the_app, &r->state.app);
	for (uint32_t i = 0; i < listed(r); i++) {
		(void)smlm_health_process(r->engine, the_app, i,
		    &r->state.processes[i]);
		r->state.caller_counts[i] = (uint8_t)smlm_health_callers(
		    r->engine, the_app, i, r->state.callers[i]);
	}
}

/* Whether the engine says anything else now than the last report. */
static bool
changed(const smlm_ready_report_t *r)
{
	const smlm_process_health_t *was;
	smlm_process_health_t is;
	smlm_app_health_t app;

	if (r->engine == NULL || !smlm_health_app(r->engine, the_app, &app))
		return (false);
	if (app.state != r->state.app.state)
		return (true);
	for (uint32_t i = 0; i < listed(r); i++) {
		was = &r->state.processes[i];
		if (smlm_health_process(r->engine, the_app, i, &is) &&
		    (is.state != was->state || is.end != was->end ||
		    is.restarts != was->restarts || is.fault != was->fault ||
		    is.fault_at != was->fault_at))
			return (true);
	}
	return (false);
}

void
smlm_ready_report_begin(smlm_ready_report_t *r, const char *identity,
    const smlm_config_t *config, uint64_t pause,
    const smlm_ready_start_t *start, const smlm_engine_t *engine, smlm_err err)
{
	smlm_health_report_t health;

	*r = (smlm_ready_report_t){ .identity = identity,
	    .kinds = config->kinds, .board = config->board, .pause = pause };
	r->state.slot = start->slot;
	__builtin_memcpy(r->state.digest, start->digest,
	    sizeof(r->state.digest));
	if (start->image.bytes == NULL) {
		r->state.load = SMLM_SLOT_LINE_KIND_DAMAGED;
	} else if (err != SMLM_OK) {
		smlm_health(engine, &health);
		r->state.load = SMLM_SLOT_LINE_KIND_REFUSED;
		r->state.refusal = health.refusal;
		r->state.rule = rule_of(err, health.refusal.rule);
	} else {
		r->state.load = SMLM_SLOT_LINE_KIND_APP;
		r->engine = engine;
	}
}

const char *
smlm_ready_report_next(smlm_ready_report_t *r, uint64_t now, uint32_t opening,
    size_t *count)
{
#ifndef SMLM_READYMADE_SEED_OPENING
	/* Seeded fault: without this, a new reader hears the end of a report. */
	if (opening != r->opening) {
#else
	if ((opening != 0) != (r->opening != 0)) {
#endif
		r->opening = opening;
		r->telling = false;
		r->again = now;
		if (opening != 0) {
			look(r);
			r->again = now + r->pause;
			open_report(r);
		}
	}
	if (opening == 0)
		return (NULL);
	if (!r->telling) {
#ifndef SMLM_READYMADE_SEED_NO_PAUSE
		/* Seeded fault: without this, each change is a report. */
		if (now < r->again)
			return (NULL);
#endif
		if (!changed(r))
			return (NULL);
		look(r);
		r->again = now + r->pause;
		open_report(r);
	}
#ifdef SMLM_READYMADE_SEED_LATE_LOOK
	/* Seeded fault: the state is read again within a report. */
	look(r);
#endif
	if (r->sent == r->length && !next_line(r)) {
		r->telling = false;
		return (NULL);
	}
	*count = r->length - r->sent;
	return (r->line + r->sent);
}

void
smlm_ready_report_took(smlm_ready_report_t *r, size_t count)
{
	r->sent += (uint32_t)count;
}

uint64_t
smlm_ready_report_wake(const smlm_ready_report_t *r, uint64_t now)
{
	if (r->opening == 0)
		return (SMLM_NEVER);
	if (r->telling)
		return (now + r->pause / ROOM_PAUSES);
	return (changed(r) ? r->again : SMLM_NEVER);
}
