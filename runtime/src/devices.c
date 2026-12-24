/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The tables of kinds and of devices: devices.h.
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

static bool	device_whole(const smlm_config_t *cfg,
    const smlm_device_t *device);
static bool	kind_whole(const smlm_kind_t *kind);
static bool	parameters_whole(const smlm_kind_t *kind);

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
	    device->reset == NULL)
		return (false);
	for (uint32_t i = 0; i < device->kind->operation_count; i++)
		if (device->calls[i] == NULL)
			return (false);
	return (true);
}

bool
smlm_device_tables_whole(const smlm_config_t *cfg)
{
	if ((cfg->kinds == NULL && cfg->kind_count != 0) ||
	    (cfg->devices == NULL && cfg->device_count != 0))
		return (false);
	for (uint32_t i = 0; i < cfg->kind_count; i++)
		/* The first of its identification is the kind itself. */
		if (!kind_whole(&cfg->kinds[i]) ||
		    smlm_kind_identified(cfg->kinds, cfg->kind_count,
		    cfg->kinds[i].identification) != &cfg->kinds[i])
			return (false);
	for (uint32_t i = 0; i < cfg->device_count; i++)
		if (!device_whole(cfg, &cfg->devices[i]))
			return (false);
	return (true);
}
