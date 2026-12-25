/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/* The radio of a test firmware, seen from the test's side (test_radio.h). */

#include <stddef.h>
#include <stdint.h>

#include "smlm_zephyr.h"
#include "smlm_zephyr_run.h"
#include "test_radio.h"
#include "test_source.h"

/* What an event takes at most, the random delay behind an interval included. */
#define	EVENT_US	(100000 + 10000)
/* The packets of an event, and those of the events that a stretch cuts. */
#define	PACKETS		3
#define	CUT		(2 * PACKETS)

#define	START_SECONDS	5
#define	LEAST_SECONDS	10

#ifndef SMLM_ZEPHYR_RADIO_WAITS
const bool smlm_zephyr_radio_waits = false;
#else
const bool smlm_zephyr_radio_waits = true;
#endif

static uint64_t since;
static uint32_t before;

/* The store that Zephyr's settings are written to is its storage. */
static bool
kept_in_storage(void)
{
	smlm_zephyr_span_t settings = smlm_zephyr_settings_span();
	smlm_zephyr_span_t storage = smlm_zephyr_storage_span();

	smlm_zephyr_run_value("radio: settings from", settings.from);
	smlm_zephyr_run_value("radio: settings to", settings.to);
	if (settings.from < settings.to && settings.from >= storage.from &&
	    settings.to <= storage.to)
		return (true);
	smlm_zephyr_run_say("radio: settings outside of the storage");
	return (false);
}

bool
smlm_zephyr_on_air(void)
{
	const uint64_t end = smlm_zephyr_now() +
	    (uint64_t)START_SECONDS * smlm_zephyr_tick_hz;

	smlm_zephyr_radio_go();
	while (smlm_zephyr_radio_started() > 0 ||
	    smlm_zephyr_radio_sent() == 0) {
		if (smlm_zephyr_radio_started() < 0 ||
		    smlm_zephyr_now() >= end) {
			smlm_zephyr_run_value("radio: not started",
			    (uint32_t)smlm_zephyr_radio_started());
			return (false);
		}
		smlm_zephyr_doorbell_clear();
		smlm_zephyr_idle_until(smlm_zephyr_now() +
		    smlm_zephyr_tick_hz / 100);
	}
	if (!kept_in_storage())
		return (false);
	(void)smlm_zephyr_radio_latest_us();
	since = smlm_zephyr_now();
	before = smlm_zephyr_radio_sent();
	return (true);
}

bool
smlm_zephyr_too_short(void)
{
	return (smlm_zephyr_now() - since <
	    (uint64_t)LEAST_SECONDS * smlm_zephyr_tick_hz);
}

/* The next event comes. */
static bool
sends_still(void)
{
	const uint32_t sent = smlm_zephyr_radio_sent();
	const uint64_t end = smlm_zephyr_now() +
	    (uint64_t)2 * EVENT_US * smlm_zephyr_tick_hz / 1000000;

	while (smlm_zephyr_radio_sent() == sent)
		if (smlm_zephyr_now() >= end)
			return (false);
	return (true);
}

bool
smlm_zephyr_stayed_on_air(void)
{
	uint64_t us = (smlm_zephyr_now() - since) * 1000000 /
	    smlm_zephyr_tick_hz;
	uint32_t sent = smlm_zephyr_radio_sent() - before;

	smlm_zephyr_run_value("radio: ms", (uint32_t)(us / 1000));
	smlm_zephyr_run_value("radio: packets", sent);
	smlm_zephyr_run_value("radio: latest us",
	    smlm_zephyr_radio_latest_us());
	smlm_zephyr_run_value("radio: allows us",
	    smlm_zephyr_radio_allows_us());
	if (sent + CUT < us / EVENT_US * PACKETS || !sends_still()) {
		smlm_zephyr_run_say("radio: fell silent");
		return (false);
	}
	return (true);
}

/* From here on nothing more goes out, whether the test passed or not. */
void
smlm_zephyr_off_air(void)
{
	smlm_zephyr_radio_stop();
}
