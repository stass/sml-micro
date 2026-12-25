/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * What a report says of the program on the board, in the words of its project
 * file where smlm built the program from one: that it runs, each fault, and
 * each refusal.  Text from a board or from a project goes through the escaping
 * funnel.
 */

#include <inttypes.h>
#include <string.h>

#include "board.h"
#include "section_file.h"
#include "slot_rules.h"

static void
put(FILE *to, const char *text)
{
#ifdef SMLM_BOARD_SEED_RAW_NAME
	fputs(text, to);
#else
	put_untrusted(to, (untrusted_text_t){ text });
#endif
}

/* The need of the project that has this number, or NULL. */
static const project_need_t *
need_of(const project_t *project, uint32_t number)
{
#ifdef SMLM_BOARD_SEED_NEXT_NEED
	number++;
#endif
	return (project != NULL && number < project->need_count ?
	    &project->needs[number] : NULL);
}

/* "FILE:LINE: ", or "FILE: " for what the file does not state. */
static void
say_place(FILE *to, const project_t *project, uint32_t line)
{
	put(to, project->file_untrusted);
	if (line != 0)
		fprintf(to, ":%" PRIu32, line);
	fputs(": ", to);
}

/* ---- a program that runs --------------------------------------------------- */

void
board_say_running(FILE *to, const project_t *project)
{
	fputs("Running. ", to);
	for (size_t i = 0; project != NULL && i < project->need_count; i++) {
		put(to, project->needs[i].field_untrusted);
		fputs(" is ", to);
		put(to, project->needs[i].asked_untrusted);
		fputs(i + 1 < project->need_count ? ", " : ". ", to);
	}
	fputs("It starts by itself whenever the board has power.\n", to);
	if (project != NULL)
		fputs("Ctrl-C ends this command and leaves the program "
		    "running.\n", to);
}

/* ---- faults ---------------------------------------------------------------- */

static void
say_fault(FILE *to, const board_program_t *program, const smlm_slot_process_t *p)
{
	const fault_told_t fault = { .name_untrusted = p->fault.untrusted,
	    .process = p->slot, .class_number = p->class_number,
	    .offset = p->offset, .callers = p->callers,
	    .caller_count = p->caller_count };

	fault_say(to, &program->faults, program->project, &fault);
	if (p->state != SMLM_SLOT_PROCESS_STATE_STOPPED)
		fprintf(to, " It starts again; %" PRIu32 " so far.",
		    p->restarts);
	fputc('\n', to);
	fault_say_more(to, &program->faults, program->project, &fault);
}

/*
 * How many processes of the slot have ended: a process that waits to be started
 * again has ended, and one that was started again is told with the last end.
 */
static uint32_t
ends(const smlm_slot_process_t *p)
{
	return (p->restarts + (p->state != SMLM_SLOT_PROCESS_STATE_LIVE));
}

/* Whether the earlier report has this end of the process already. */
static bool
was_said(const smlm_slot_report_t *was, const smlm_slot_process_t *p)
{
	for (uint32_t i = 0; i < was->process_count; i++) {
		const smlm_slot_process_t *const q = &was->processes[i];

		if (q->slot == p->slot)
			return (q->end == p->end &&
			    ends(q) == ends(p) &&
			    q->offset == p->offset &&
			    strcmp(q->fault.untrusted, p->fault.untrusted) == 0);
	}
	return (false);
}

void
board_say_faults(FILE *to, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report)
{
	for (uint32_t i = 0; i < report->process_count; i++) {
		const smlm_slot_process_t *const p = &report->processes[i];

		if (p->end == SMLM_SLOT_LINE_KIND_FAULTED && !was_said(was, p))
			say_fault(to, program, p);
	}
}

void
board_say_fares(FILE *to, const board_program_t *program,
    const smlm_slot_report_t *was, const smlm_slot_report_t *report)
{
	/* The first of a command's reports says that the program runs at all. */
	if (was->load == 0)
		board_say_running(to, program->project);
	board_say_faults(to, program, was, report);
}

bool
board_has_fault(const smlm_slot_report_t *report)
{
	for (uint32_t i = 0; i < report->process_count; i++) {
		if (report->processes[i].end != SMLM_SLOT_LINE_KIND_RETURNED)
			return (true);
	}
	return (report->app == SMLM_SLOT_APP_STATE_ESCALATED ||
	    report->left_out > 0);
}

/* ---- refusals -------------------------------------------------------------- */

static bool
is_rule(const smlm_slot_report_t *report, const char *rule)
{
	return (strcmp(report->rule.untrusted, rule) == 0);
}

/* What the board calls a device of the need's kind, and its name. */
static void
say_kind(FILE *to, const project_need_t *need)
{
	if (strcmp(need->kind_untrusted, "Pin.output") == 0) {
		fputs("output pin", to);
	} else if (strcmp(need->kind_untrusted, "Pin.input") == 0) {
		fputs("input pin", to);
	} else {
		fputs("device of the kind ", to);
		put(to, need->kind_untrusted);
		fputs(" called", to);
	}
	fputc(' ', to);
	put(to, need->asked_untrusted);
}

static void
say_names(FILE *to, const smlm_slot_report_t *report)
{
	fputs(report->name_count > 0 ? ". It has:" : ". It has none.", to);
	for (uint32_t i = 0; i < report->name_count; i++) {
		fputc(' ', to);
		put(to, report->names[i].untrusted);
	}
}

static void
say_holder(FILE *to, const project_need_t *need, const project_need_t *holder)
{
	put(to, holder->field_untrusted);
	fputs(" has ", to);
	put(to, holder->asked_untrusted);
	fputs(" already", to);
	if (holder->line != 0)
		fprintf(to, ", on line %" PRIu32, holder->line);
	fputs(strcmp(need->asked_untrusted, holder->asked_untrusted) == 0 ?
	    "." : ", and the two are one pin or share a part of the chip.", to);
	fputs(" Give each its own.", to);
}

/* The refusal of a device, at the project file's line of it. */
static void
say_need(FILE *to, const project_t *project, const project_need_t *need,
    const smlm_slot_report_t *report)
{
	const project_need_t *holder = NULL;

	if (report->held_by == SMLM_SLOT_LINE_KIND_HOLDER)
		holder = need_of(project, report->holder);
	say_place(to, project, need->line);
	put(to, need->field_untrusted);
	fputs(" = \"", to);
	put(to, need->asked_untrusted);
	fputs("\": ", to);
	if (holder != NULL) {
		say_holder(to, need, holder);
	} else if (report->held_by == SMLM_SLOT_LINE_KIND_RESERVED) {
		fputs("the board's firmware uses it itself. Take another.", to);
	} else if (is_rule(report, SMLM_SLOT_RULE_NO_SUCH_DEVICE)) {
		fputs("this board has no ", to);
		say_kind(to, need);
		say_names(to, report);
	} else {
		fputs("the board does not admit what the line asks for (", to);
		put(to, report->rule.untrusted);
		fputs(").", to);
	}
	fputc('\n', to);
}

/*
 * The program is too large for the board.  The report has no figure, so the
 * line is that of the size that takes the most, with every process of its class.
 */
static void
say_memory(FILE *to, const project_t *project)
{
	const project_class_t *class = NULL;
	project_size_key_t key = PROJECT_STACK;
	uint64_t most = 0;

	for (size_t i = 0; project != NULL && i < project->class_count; i++) {
		for (int k = 0; k < PROJECT_SIZES; k++) {
			const project_class_t *const c = &project->classes[i];
			const uint64_t bytes = (uint64_t)c->sizes[k].bytes *
			    c->slots;

			if (bytes > most) {
				most = bytes;
				class = c;
				key = (project_size_key_t)k;
			}
		}
	}
	if (class == NULL) {
		fputs("The program needs more memory than this board has.\n",
		    to);
		return;
	}
	say_place(to, project, class->sizes[key].line);
	fprintf(to, "%s = %" PRIu32 ": the program needs more memory than this "
	    "board has, and this is its largest size", project_size_names[key],
	    class->sizes[key].bytes);
	if (class->slots > 1)
		fprintf(to, ", for each of %" PRIu32 " processes",
		    class->slots);
	if (class->sizes[key].line == 0) {
		fputs(". The file leaves it out in the process ", to);
		put(to, class->name_untrusted);
	}
	fputs(".\n", to);
}

/* The image is one that the board's SMLMicro does not run. */
static void
say_unfit(FILE *to, const smlm_slot_report_t *report, bool serial,
    const char *release)
{
	if (strcmp(report->identity.version.untrusted, release) != 0) {
		board_say_releases(to, &report->identity, serial, release);
		return;
	}
	fputs("The board does not run what this smlm put on it, though both "
	    "are of SMLMicro ", to);
	fputs(release, to);
	fputs(". Please report it: ", to);
	put(to, report->rule.untrusted);
	fputs(".\n", to);
}

/* A refusal of which no line of a project file is known. */
static void
say_numbers(FILE *to, const smlm_slot_report_t *report)
{
	fputs("The board refused the program: ", to);
	put(to, report->rule.untrusted);
	if (report->has_need)
		fprintf(to, ", need %" PRIu32, report->need);
	if (report->held_by == SMLM_SLOT_LINE_KIND_HOLDER)
		fprintf(to, ", held by need %" PRIu32, report->holder);
	else if (report->held_by == SMLM_SLOT_LINE_KIND_RESERVED)
		fputs(", which the board's firmware uses itself", to);
	if (report->name_count > 0)
		say_names(to, report);
	else
		fputc('.', to);
	fputc('\n', to);
}

void
board_say_refusal(FILE *to, const project_t *project,
    const smlm_slot_report_t *report, bool serial, const char *release)
{
	const project_need_t *const need = report->has_need ?
	    need_of(project, report->need) : NULL;

	if (need != NULL)
		say_need(to, project, need, report);
	else if (is_rule(report, SMLM_SLOT_RULE_MEMORY))
		say_memory(to, project);
	else if (is_rule(report, SMLM_SLOT_RULE_IMAGE) ||
	    is_rule(report, SMLM_SLOT_RULE_UNSUPPORTED))
		say_unfit(to, report, serial, release);
	else
		say_numbers(to, report);
	fputs("The board runs no program until this is put right.\n", to);
}
