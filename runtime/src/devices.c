/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The table of kinds and the board's table: devices.h.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "devices.h"
#include "smlm_image.h"
#include "smlm_isa.h"
#include "smlmicro.h"

static_assert(SMLM_OPERATION_UNITS_MAX == SMLM_ISA_DEVICE_UNITS_MAX,
    "the host reads the bound that prices are held to");
static_assert(SMLM_KIND_IDENTIFICATION == SMLM_IMAGE_PROCESS_NEED_KIND_SIZE,
    "a kind is identified by what a need states");
static_assert(SMLM_ISA_DEVICE_ARGUMENT_SLOTS == 3 &&
    SMLM_ISA_DEVICE_RESULT_SLOTS == 2,
    "a driver's function takes every argument and answers every result");

static bool	board_whole(const smlm_config_t *cfg,
    const smlm_board_t *board);
static bool	device_whole(const smlm_config_t *cfg,
    const smlm_device_t *device);
static bool	kind_whole(const smlm_kind_t *kind);
static bool	name_whole(const char *name);
static bool	offer_whole(const smlm_device_t *device);
static bool	parameters_whole(const smlm_kind_t *kind);
static bool	same_name(const char *a, const char *b);
static bool	unit_whole(const smlm_board_t *board, const smlm_unit_t *unit);

const smlm_kind_t *
smlm_kind_identified(const smlm_kind_t kinds[], uint32_t count,
    const uint8_t *identification)
{
	for (uint32_t i = 0; i < count; i++)
		if (__builtin_memcmp(kinds[i].identification, identification,
		    SMLM_KIND_IDENTIFICATION) == 0)
			return (&kinds[i]);
	return (NULL);
}

static bool
kind_whole(const smlm_kind_t *kind)
{
	const smlm_operation_t *operation;

	/* An instruction names an operation in one byte. */
	if (kind->operations == NULL || kind->operation_count == 0 ||
	    kind->operation_count > SMLM_ISA_OPERAND_VALUES)
		return (false);
	for (uint32_t i = 0; i < kind->operation_count; i++) {
		operation = &kind->operations[i];
		if (operation->arguments > SMLM_ISA_DEVICE_ARGUMENT_SLOTS ||
		    operation->results > SMLM_ISA_DEVICE_RESULT_SLOTS ||
		    operation->form >= SMLM_FORM_COUNT ||
		    operation->units > SMLM_OPERATION_UNITS_MAX)
			return (false);
	}
	return (parameters_whole(kind) && kind->end_count > 0 &&
	    kind->end_count <= SMLM_ISA_OPERAND_VALUES);
}

/* No kind has more names in one list than operations. */
static bool
parameters_whole(const smlm_kind_t *kind)
{
	if (kind->parameter_count > SMLM_ISA_OPERAND_VALUES ||
	    (kind->parameters == NULL && kind->parameter_count != 0))
		return (false);
	for (uint32_t i = 0; i < kind->parameter_count; i++)
		if (kind->parameters[i].least > kind->parameters[i].greatest)
			return (false);
	return (true);
}

/* Whether device is of an entry of cfg's kinds, with all its functions. */
static bool
device_whole(const smlm_config_t *cfg, const smlm_device_t *device)
{
	uint32_t kind = 0;

	while (kind < cfg->kind_count && device->kind != &cfg->kinds[kind])
		kind++;
	if (kind == cfg->kind_count || device->calls == NULL ||
	    device->reset == NULL || device->configure == NULL)
		return (false);
	for (uint32_t i = 0; i < device->kind->operation_count; i++)
		if (device->calls[i] == NULL)
			return (false);
	return (device->places != 0 && name_whole(device->name) &&
	    offer_whole(device));
}

uint32_t
smlm_name_bytes(const char *name)
{
	uint32_t bytes = 0;

	while (bytes <= SMLM_NAME_BYTES_MAX && name[bytes] != '\0')
		bytes++;
	return (bytes);
}

/* Whether name is one that a request can hold: printable, with no space. */
static bool
name_whole(const char *name)
{
	uint32_t bytes;

	if (name == NULL)
		return (false);
	bytes = smlm_name_bytes(name);
	if (bytes == 0 || bytes > SMLM_NAME_BYTES_MAX)
		return (false);
	for (uint32_t i = 0; i < bytes; i++)
		if (name[i] <= ' ' || name[i] > '~')
			return (false);
	return (true);
}

/* Whether what device admits of its kind, which is whole, is the kind's. */
static bool
offer_whole(const smlm_device_t *device)
{
	const smlm_kind_t *kind = device->kind;
	const smlm_range_t *range;

	if (device->ends == NULL || device->end_count == 0 ||
	    device->end_count > SMLM_ISA_OPERAND_VALUES ||
	    (device->admits == NULL && kind->parameter_count != 0))
		return (false);
	for (uint32_t i = 0; i < device->end_count; i++)
		if (device->ends[i] >= kind->end_count)
			return (false);
	for (uint32_t i = 0; i < kind->parameter_count; i++) {
		range = &device->admits[i];
		if (range->least > range->greatest ||
		    range->least < kind->parameters[i].least ||
		    range->greatest > kind->parameters[i].greatest)
			return (false);
	}
	return (true);
}

static bool
unit_whole(const smlm_board_t *board, const smlm_unit_t *unit)
{
	if (unit->firmware > 1 || (unit->pins == NULL && unit->pin_count != 0))
		return (false);
	for (uint32_t i = 0; i < unit->pin_count; i++)
		if (unit->pins[i] >= board->pin_count)
			return (false);
	return (true);
}

/* Whether two names, both whole, are one. */
static bool
same_name(const char *a, const char *b)
{
	uint32_t i = 0;

	while (a[i] == b[i] && a[i] != '\0')
		i++;
#ifdef SMLM_DEVICES_SEED_NAME_BEGINS
	/* Seeded fault: a name is taken for every longer one that it begins. */
	return (a[i] == '\0' || b[i] == '\0');
#else
	return (a[i] == b[i]);
#endif
}

/* Entry by entry, each against those before it, which are whole. */
static bool
board_whole(const smlm_config_t *cfg, const smlm_board_t *board)
{
	const smlm_device_t *device;

	if ((board->devices == NULL && board->device_count != 0) ||
	    (board->units == NULL && board->unit_count != 0))
		return (false);
	for (uint32_t i = 0; i < board->unit_count; i++)
		if (!unit_whole(board, &board->units[i]))
			return (false);
	for (uint32_t i = 0; i < board->device_count; i++) {
		device = &board->devices[i];
		if (!device_whole(cfg, device) ||
		    device->unit >= board->unit_count)
			return (false);
		for (uint32_t j = 0; j < i; j++)
			if (board->devices[j].kind == device->kind &&
			    same_name(board->devices[j].name, device->name))
				return (false);
	}
	return (true);
}

bool
smlm_device_admits(const smlm_device_t *device, const smlm_binding_t *binding)
{
	uint32_t end = 0;

	if (binding->parameter_count != device->kind->parameter_count ||
	    (binding->parameters == NULL && binding->parameter_count != 0))
		return (false);
	for (uint32_t i = 0; i < binding->parameter_count; i++)
		if (binding->parameters[i] < device->admits[i].least ||
		    binding->parameters[i] > device->admits[i].greatest)
			return (false);
#ifdef SMLM_DEVICES_SEED_END_OF_KIND
	/* Seeded fault: any end policy of the kind passes for the entry's. */
	return (binding->end < device->kind->end_count);
#endif
	while (end < device->end_count && device->ends[end] != binding->end)
		end++;
	return (end < device->end_count);
}

bool
smlm_device_tables_whole(const smlm_config_t *cfg)
{
	if (cfg->kinds == NULL && cfg->kind_count != 0)
		return (false);
	for (uint32_t i = 0; i < cfg->kind_count; i++)
		/* The first of its identification is the kind itself. */
		if (!kind_whole(&cfg->kinds[i]) ||
		    smlm_kind_identified(cfg->kinds, cfg->kind_count,
		    cfg->kinds[i].identification) != &cfg->kinds[i])
			return (false);
	return (cfg->board == NULL || board_whole(cfg, cfg->board));
}
