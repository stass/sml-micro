/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The test firmware's radio (test_source.h): Zephyr's Bluetooth host and open
 * controller, started by the main thread, which then waits to stop it.
 *
 * It advertises a name and that connections could be made, and nobody's
 * request for one or for more data is answered: both are filtered by the list
 * of accepted devices, which stays empty.  The controller still listens after
 * each packet, so its interrupts have the times to keep that a connection's do.
 */

#include <errno.h>
#include <soc.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/hci_types.h>
#include <zephyr/fs/nvs.h>
#include <zephyr/kernel.h>
#include <zephyr/settings/settings.h>
#include <zephyr/storage/flash_map.h>

#include "hal/ccm.h"
#include "hal/radio.h"
#include "util/memq.h"

#include "pdu_df.h"
#include "lll/pdu_vendor.h"
#include "pdu.h"

#include "test_source.h"

/* 100 ms in the units of an advertising interval, 625 us. */
#define	INTERVAL	160

static const struct bt_data packet[] = {
	BT_DATA_BYTES(BT_DATA_FLAGS, BT_LE_AD_NO_BREDR),
	BT_DATA(BT_DATA_NAME_COMPLETE, CONFIG_BT_DEVICE_NAME,
	    sizeof(CONFIG_BT_DEVICE_NAME) - 1),
};

static K_SEM_DEFINE(go, 0, 1);
static K_SEM_DEFINE(stop, 0, 1);
/* The start's error, a positive number until it has ended. */
static atomic_t started = ATOMIC_INIT(1);

/* Written by the radio's handler alone, but for the reset of latest. */
static atomic_t sent;
static atomic_t latest;

/* Written before the start has ended. */
static smlm_zephyr_span_t settings;

static smlm_zephyr_span_t
store_of_settings(void)
{
	void *storage = NULL;
	const struct nvs_fs *store;

	if (settings_storage_get(&storage) != 0 || storage == NULL)
		return ((smlm_zephyr_span_t){ 0 });
	store = storage;
	return ((smlm_zephyr_span_t){ .from = (uint32_t)store->offset,
	    .to = (uint32_t)store->offset +
	    (uint32_t)store->sector_size * store->sector_count });
}

static int
start(void)
{
	const struct bt_le_adv_param advertising = BT_LE_ADV_PARAM_INIT(
	    BT_LE_ADV_OPT_CONN | BT_LE_ADV_OPT_FILTER_CONN |
	    BT_LE_ADV_OPT_FILTER_SCAN_REQ, INTERVAL, INTERVAL, NULL);
	int error = bt_enable(NULL);

	if (error == 0)
		error = settings_load();
	settings = store_of_settings();
	if (error == 0)
		error = bt_le_adv_start(&advertising, packet,
		    ARRAY_SIZE(packet), NULL, 0);
	return (error);
}

int
main(void)
{
	if (smlm_zephyr_radio_waits)
		(void)k_sem_take(&go, K_FOREVER);
	(void)atomic_set(&started, start());
	(void)k_sem_take(&stop, K_FOREVER);
	(void)bt_le_adv_stop();
	return (0);
}

void
smlm_zephyr_radio_go(void)
{
	k_sem_give(&go);
}

void
smlm_zephyr_radio_stop(void)
{
	k_sem_give(&stop);
}

/*
 * The controller asks this in its interrupt behind each packet of an
 * advertiser that listens, once it has told the radio where to receive: a
 * radio that is ready by then has received into nowhere, and the controller
 * stops the firmware.  Its timer counts from the packet's end.
 */
uint32_t	__real_radio_is_ready(void);
uint32_t	__wrap_radio_is_ready(void);

uint32_t
__wrap_radio_is_ready(void)
{
	uint32_t ready = __real_radio_is_ready();
	atomic_val_t us;

	radio_tmr_sample();
	us = (atomic_val_t)radio_tmr_sample_get();
	if (us > atomic_get(&latest))
		(void)atomic_set(&latest, us);
	(void)atomic_inc(&sent);
	return (ready);
}

int32_t
smlm_zephyr_radio_started(void)
{
	return ((int32_t)atomic_get(&started));
}

uint32_t
smlm_zephyr_radio_sent(void)
{
	return ((uint32_t)atomic_get(&sent));
}

uint32_t
smlm_zephyr_radio_latest_us(void)
{
	return ((uint32_t)atomic_set(&latest, 0));
}

/* As the controller sets the timer that starts the receiver. */
uint32_t
smlm_zephyr_radio_allows_us(void)
{
	return (EVENT_IFS_US - radio_tx_chain_delay_get(BIT(0), 0) -
	    (EVENT_CLOCK_JITTER_US << 1));
}

smlm_zephyr_span_t
smlm_zephyr_settings_span(void)
{
	return (settings);
}

smlm_zephyr_span_t
smlm_zephyr_storage_span(void)
{
	return ((smlm_zephyr_span_t){
	    .from = PARTITION_OFFSET(storage_partition),
	    .to = PARTITION_OFFSET(storage_partition) +
	    PARTITION_SIZE(storage_partition) });
}
