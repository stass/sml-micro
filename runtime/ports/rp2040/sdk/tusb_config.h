/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * TinyUSB's configuration for the RP2040 firmware: one full-speed device
 * with one CDC console and no operating system.
 */

#ifndef SMLM_RP2040_TUSB_CONFIG_H
#define SMLM_RP2040_TUSB_CONFIG_H

#define CFG_TUSB_MCU		OPT_MCU_RP2040
#define CFG_TUSB_OS		OPT_OS_NONE
#define CFG_TUSB_DEBUG		0
#define CFG_TUD_ENABLED		1
#define CFG_TUSB_RHPORT0_MODE	(OPT_MODE_DEVICE | OPT_MODE_FULL_SPEED)

#define CFG_TUD_ENDPOINT0_SIZE	64

#define CFG_TUD_CDC		1
#define CFG_TUD_CDC_EP_BUFSIZE	64
/*
 * Room for the runner's line while the endpoint is readied for one more
 * packet, and no more: what follows the line fills it and is then refused
 * by the controller.
 */
#define CFG_TUD_CDC_RX_BUFSIZE	128
#define CFG_TUD_CDC_TX_BUFSIZE	256

/* No workaround for errata RP2040-E15 and RP2040-E5 (README.md). */
#define TUD_OPT_RP2040_USB_DEVICE_UFRAME_FIX		0
#define TUD_OPT_RP2040_USB_DEVICE_ENUMERATION_FIX	0

/* Every function runs from SRAM as it is; none needs a section for it. */
#define PICO_RP2040_USB_FAST_IRQ	0

#endif /* SMLM_RP2040_TUSB_CONFIG_H */
