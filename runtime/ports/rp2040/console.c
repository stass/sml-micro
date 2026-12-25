/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The board's USB device, on TinyUSB: a CDC console and the reset
 * interface through which picotool sends a running firmware to BOOTSEL.
 *
 * TinyUSB works in the USB controller's interrupt handler, at the lowest
 * priority, so the host is answered whatever thread mode does.  Once the
 * interrupt is on, thread mode enters TinyUSB to write, read and discard
 * with that one interrupt masked, so TinyUSB runs in one context at a time
 * and no other interrupt waits; opened alone reads its flags unmasked.
 *
 * Bytes from the host arrive in two ways.  Console bytes go into TinyUSB's
 * receive buffer, from which the reader takes the runner's line once; when
 * the buffer is full the controller refuses the rest.  Control requests
 * and the length of their data are bounded (control.h) between TinyUSB's
 * controller driver and its core, which acts on them.
 */

#include <stdint.h>

#include "hardware/irq.h"
#include "hardware/structs/nvic.h"
#include "hardware/sync.h"
#include "pico/usb_reset_interface.h"

#include "tusb.h"
#include "device/dcd.h"
#include "device/usbd_pvt.h"

#include "control.h"
#include "rp2040.h"

/* The interfaces of the one configuration, in the descriptor's order. */
enum {
	INTERFACE_CONSOLE,
	INTERFACE_CONSOLE_DATA,
	INTERFACE_RESET,
	INTERFACES,
};

/* The endpoints. */
enum {
	CONTROL_OUT = 0x00,
	NOTIFY_IN = 0x81,
	DATA_OUT = 0x02,
	DATA_IN = 0x82,
};

/* The strings' indexes; index 0 is the list of languages. */
enum {
	STRING_LANGUAGES,
	STRING_PRODUCT,
};

/* The identity of pico-sdk's USB console, which picotool looks for. */
#define VENDOR_ID	0x2e8a
#define PRODUCT_ID	0x000a

#define LANGUAGE_US_ENGLISH	0x0409

/* The interrupt's priority. */
#define LOWEST_PRIORITY		0xc0u

/* The descriptors. */

static const tusb_desc_device_t device_descriptor = {
	.bLength = sizeof(tusb_desc_device_t),
	.bDescriptorType = TUSB_DESC_DEVICE,
	.bcdUSB = 0x0200,
	/* The console's two interfaces are joined by an association. */
	.bDeviceClass = TUSB_CLASS_MISC,
	.bDeviceSubClass = MISC_SUBCLASS_COMMON,
	.bDeviceProtocol = MISC_PROTOCOL_IAD,
	.bMaxPacketSize0 = CFG_TUD_ENDPOINT0_SIZE,
	.idVendor = VENDOR_ID,
	.idProduct = PRODUCT_ID,
	.bcdDevice = 0x0100,
	.iProduct = STRING_PRODUCT,
	.bNumConfigurations = 1,
};

#define CONFIGURATION_BYTES \
	(TUD_CONFIG_DESC_LEN + TUD_CDC_DESC_LEN + sizeof(tusb_desc_interface_t))

static const uint8_t configuration_descriptor[] = {
	TUD_CONFIG_DESCRIPTOR(1, INTERFACES, 0, CONFIGURATION_BYTES, 0, 250),
	TUD_CDC_DESCRIPTOR(INTERFACE_CONSOLE, 0, NOTIFY_IN, 8, DATA_OUT,
	    DATA_IN, 64),
	/* The reset interface: no endpoint, control requests alone. */
	sizeof(tusb_desc_interface_t), TUSB_DESC_INTERFACE, INTERFACE_RESET,
	0, 0, TUSB_CLASS_VENDOR_SPECIFIC, RESET_INTERFACE_SUBCLASS,
	RESET_INTERFACE_PROTOCOL, 0,
};
static_assert(sizeof(configuration_descriptor) == CONFIGURATION_BYTES);

/*
 * A string descriptor: its header, then UTF-16 text; the terminator that C
 * adds is not counted and so not sent.
 */
#define PRODUCT_TEXT	u"SMLMicro"
static const struct {
	uint8_t bytes;
	uint8_t type;
	uint16_t text[sizeof(PRODUCT_TEXT) / sizeof(uint16_t)];
} product_string = {
	sizeof(product_string) - sizeof(uint16_t), TUSB_DESC_STRING,
	PRODUCT_TEXT
};
static const uint16_t languages[2] = {
	TUSB_DESC_STRING << 8 | sizeof(languages), LANGUAGE_US_ENGLISH
};

const uint8_t *
tud_descriptor_device_cb(void)
{
	return ((const uint8_t *)&device_descriptor);
}

const uint8_t *
tud_descriptor_configuration_cb([[maybe_unused]] uint8_t index)
{
	return (configuration_descriptor);
}

const uint16_t *
tud_descriptor_string_cb(uint8_t index, [[maybe_unused]] uint16_t language)
{
	switch (index) {
	case STRING_LANGUAGES:
		return (languages);
	case STRING_PRODUCT:
		return ((const uint16_t *)&product_string);
	default:
		return (NULL);
	}
}

/*
 * The class driver of all three interfaces, which TinyUSB asks before its
 * own.  The console's work it hands on to TinyUSB's console driver, which
 * TinyUSB itself initializes and resets.
 */

static void
nothing_to_init(void)
{
}

static void
nothing_to_reset([[maybe_unused]] uint8_t port)
{
}

/* The bytes of the configuration that belong to this driver from interface. */
static uint16_t
class_open(uint8_t port, const tusb_desc_interface_t *interface,
    uint16_t bytes)
{
	if (interface->bInterfaceNumber == INTERFACE_RESET)
		return (sizeof(*interface));
	return (cdcd_open(port, interface, bytes));
}

/*
 * A request to an interface or an endpoint.  To the reset interface, the
 * reboot into BOOTSEL alone, whatever its value: the forced watchdog reset,
 * with the mark in place, enters BOOTSEL.  An endpoint's number may equal
 * the reset interface's, so the request must name an interface.
 */
static bool
class_request(uint8_t port, uint8_t stage,
    const tusb_control_request_t *request)
{
	if (request->bmRequestType_bit.recipient == TUSB_REQ_RCPT_INTERFACE &&
	    tu_u16_low(request->wIndex) == INTERFACE_RESET) {
		if (stage == CONTROL_STAGE_SETUP &&
		    request->bmRequestType_bit.type == TUSB_REQ_TYPE_CLASS &&
		    request->bRequest == RESET_REQUEST_BOOTSEL)
			smlm_rp2040_force_reset();
		return (false);
	}
	return (cdcd_control_xfer_cb(port, stage, request));
}

static const usbd_class_driver_t class_driver = {
	.init = nothing_to_init,
	.reset = nothing_to_reset,
	.open = class_open,
	.control_xfer_cb = class_request,
	.xfer_cb = cdcd_xfer_cb,
};

const usbd_class_driver_t *
usbd_app_driver_get_cb(uint8_t *count)
{
	*count = 1;
	return (&class_driver);
}

/*
 * Every event of the controller on its way into TinyUSB's core: the link
 * gives TinyUSB's controller driver this function for dcd_event_handler
 * (--wrap), and __real_dcd_event_handler is the core's own.  A setup packet
 * past the bound of control.h goes on as a request of a type that does not
 * exist, which the core refuses with a stall in its turn; and control data
 * counts as no more bytes than the one admitted request carries, whatever
 * the host's controller sent.
 */

void	__real_dcd_event_handler(const dcd_event_t *event, bool in_handler);
void	__wrap_dcd_event_handler(const dcd_event_t *event, bool in_handler);

static_assert(sizeof(tusb_control_request_t) == SMLM_RP2040_SETUP_BYTES);
static_assert(sizeof(cdc_line_coding_t) == SMLM_RP2040_LINE_CODING_BYTES);
static_assert(CDC_REQUEST_SET_LINE_CODING == SMLM_RP2040_LINE_CODING_REQUEST);

void
__wrap_dcd_event_handler(const dcd_event_t *event, bool in_handler)
{
	dcd_event_t bounded = *event;

	if (event->event_id == DCD_EVENT_SETUP_RECEIVED &&
	    !smlm_rp2040_setup_admitted(
	    (const uint8_t *)&event->setup_received))
		bounded.setup_received = (tusb_control_request_t){
		    .bmRequestType_bit.type = TUSB_REQ_TYPE_INVALID };
	if (event->event_id == DCD_EVENT_XFER_COMPLETE &&
	    event->xfer_complete.ep_addr == CONTROL_OUT)
		bounded.xfer_complete.len = tu_min32(event->xfer_complete.len,
		    SMLM_RP2040_LINE_CODING_BYTES);
	__real_dcd_event_handler(&bounded, in_handler);
}

/*
 * The bus is back from suspend, in which nothing starts a transfer: what
 * was written meanwhile starts now.
 */
void
tud_resume_cb(void)
{
	(void)tud_cdc_write_flush();
	smlm_rp2040_doorbell_ring();
}

/* The doorbell of a firmware without the idle that waits on it (idle.c). */
[[gnu::weak]] void
smlm_rp2040_doorbell_ring(void)
{
}

/*
 * What TinyUSB's controller driver calls of pico-sdk.  The handler has its
 * place in the vector table, so there is nothing to install; and unlike the
 * SDK's, irq_set_enabled leaves the pending state alone.
 */

void
irq_add_shared_handler([[maybe_unused]] uint irq,
    [[maybe_unused]] irq_handler_t handler, [[maybe_unused]] uint8_t order)
{
}

void
irq_set_enabled(uint irq, bool enabled)
{
	if (enabled) {
		nvic_hw->iser = 1u << irq;
	} else {
		nvic_hw->icer = 1u << irq;
		/* The handler does not run after this point. */
		__dsb();
		__isb();
	}
}

/*
 * An error TinyUSB cannot go on from, and an assertion of its that failed:
 * the end a fault has.
 */

[[noreturn]] void
panic([[maybe_unused]] const char *format, ...)
{
	smlm_rp2040_force_reset();
}

[[noreturn]] void
hard_assertion_failure(void)
{
	smlm_rp2040_force_reset();
}

void
smlm_rp2040_usb(void)
{
	tud_int_handler(0);
	tud_task_ext(0, true);
}

/* The console. */

void
smlm_rp2040_console_init(void)
{
	const uint32_t shift = 8u * (USBCTRL_IRQ % 4u);

	nvic_hw->ipr[USBCTRL_IRQ / 4u] =
	    (nvic_hw->ipr[USBCTRL_IRQ / 4u] & ~(0xffu << shift)) |
	    LOWEST_PRIORITY << shift;
	(void)tud_init(0);
}

/*
 * The openings of the console, counted where the host's change of its line state
 * is handled, so that a program that opens it as another closes it is seen.  A
 * new opening starts with an empty transmit buffer, without what the program
 * before it left unread, and wakes the loop.
 */
static volatile uint32_t openings;

static bool open;

/* The host has the device anew, and with it no program has the console open. */
void
tud_mount_cb(void)
{
	open = false;
}

void
tud_cdc_line_state_cb([[maybe_unused]] uint8_t interface, bool opened,
    [[maybe_unused]] bool carrier)
{
	if (opened && !open) {
		openings++;
		(void)tud_cdc_write_clear();
		smlm_rp2040_doorbell_ring();
	}
	open = opened;
}

uint32_t
smlm_rp2040_console_opening(void)
{
	return (tud_cdc_connected() ? openings : 0);
}

bool
smlm_rp2040_console_opened(void)
{
	return (tud_cdc_connected());
}

/* Writes what there is room for; only outside TinyUSB's handler, masked. */
static uint32_t
write_masked(const char *bytes, size_t length)
{
	const uint32_t taken = tud_cdc_write(bytes, length);

	(void)tud_cdc_write_flush();
	return (taken);
}

size_t
smlm_rp2040_console_offer(uint32_t opening, const char *bytes, size_t length)
{
	uint32_t taken = 0;

	irq_set_enabled(USBCTRL_IRQ, false);
	/* A closed console would take all, over what is still unread. */
	if (smlm_rp2040_console_opening() == opening)
		taken = write_masked(bytes, length);
	irq_set_enabled(USBCTRL_IRQ, true);
	return (taken);
}

void
smlm_rp2040_console_write(const char *bytes, size_t length)
{
	while (length > 0) {
		uint32_t taken;

		irq_set_enabled(USBCTRL_IRQ, false);
		taken = write_masked(bytes, length);
		irq_set_enabled(USBCTRL_IRQ, true);
		bytes += taken;
		length -= taken;
		smlm_rp2040_feed();
	}
}

void
smlm_rp2040_console_discard(void)
{
	irq_set_enabled(USBCTRL_IRQ, false);
	tud_cdc_read_flush();
	irq_set_enabled(USBCTRL_IRQ, true);
}

static_assert(SMLM_RUN_RUNNER_LINE_BYTES <=
    CFG_TUD_CDC_RX_BUFSIZE - CFG_TUD_CDC_EP_BUFSIZE,
    "the receive buffer takes the whole line however the host splits it");

bool
smlm_rp2040_console_read(uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES])
{
	bool whole;

	irq_set_enabled(USBCTRL_IRQ, false);
	whole = tud_cdc_available() >= SMLM_RUN_RUNNER_LINE_BYTES;
	if (whole)
		(void)tud_cdc_read(line, SMLM_RUN_RUNNER_LINE_BYTES);
	irq_set_enabled(USBCTRL_IRQ, true);
	return (whole);
}
