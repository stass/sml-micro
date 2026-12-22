/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The console, UART4, and the counter its waits are bounded by.
 *
 * UART4 is a 16550-style UART with 32-byte FIFOs, its registers a word
 * apart.  Its serial clock is the peripheral bus clock, a quarter of the
 * system bus clock at the divider's reset value, so it always runs while
 * the port does.  The other choice, the 38.4 MHz oscillator, is gated off
 * at reset, and a UART reset while its serial clock is stopped stays in
 * reset, where every register reads zero.  At 100 MHz a divisor of 54 and
 * 4/16 gives 115207 baud.  Both pins are routed to the UART at every
 * console_init, with the receive pin's input enabled.  Nothing here uses
 * an interrupt or DMA.
 *
 * The peripherals' register clocks are forced on.  Left to itself the clock
 * control stops a UART's once both directions have been idle for a
 * character's time, and a stopped UART answers a read of any register with
 * the last value it gave, so its status could report no room for ever.
 *
 * The counter is the universal timer's first channel, run as a free
 * counter with its compares off and every event masked.  Every wait the
 * console makes reads it, never the core's cycle counter, which a debugger
 * that exits stops.
 */

#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"

/* The universal timer's global block (the manual's Table 12-15). */
typedef struct {
	volatile uint32_t	cntr_start;
	volatile uint32_t	cntr_stop;
	volatile uint32_t	cntr_clear;
	volatile const uint32_t	cntr_running;
	volatile uint32_t	driver_oen;
	uint32_t		reserved[3];
	volatile uint32_t	clock_enable;
} utimer_global_t;

static_assert(offsetof(utimer_global_t, clock_enable) == 0x20,
    "UTIMER_GLB_CLOCK_ENABLE");

enum { SOURCES = 19 };

/*
 * The channel's registers the counter sets (the manual's Table 12-15).  The
 * sources are the events that start, stop, clear, move or pause the count.
 */
typedef struct {
	volatile uint32_t	sources[SOURCES];
	uint32_t		gap0[13];
	volatile uint32_t	cntr_ctrl;
	uint32_t		gap1[2];
	volatile uint32_t	compare_ctrl_a;
	volatile uint32_t	compare_ctrl_b;
	volatile uint32_t	buf_op_ctrl;
	uint32_t		gap2[2];
	volatile uint32_t	cntr;
	volatile uint32_t	cntr_ptr;
	uint32_t		gap3[28];
	volatile uint32_t	chan_interrupt;
	volatile uint32_t	chan_interrupt_mask;
} utimer_channel_t;

static_assert(offsetof(utimer_channel_t, cntr_ctrl) == 0x80, "CNTR_CTRL");
static_assert(offsetof(utimer_channel_t, buf_op_ctrl) == 0x94, "BUF_OP_CTRL");
static_assert(offsetof(utimer_channel_t, cntr) == 0xa0, "CNTR");
static_assert(offsetof(utimer_channel_t, chan_interrupt) == 0x118,
    "CHAN_INTERRUPT");

#define	UTIMER_GLOBAL	((utimer_global_t *)(uintptr_t)0x48000000u)
#define	UTIMER_CHANNEL	((utimer_channel_t *)(uintptr_t)0x48001000u)
#define	CHANNEL_BIT	(1u << 0)
#define	START_1_SRC	1u		/* indexes of sources */
#define	CLEAR_1_SRC	5u
#define	PGM_EN		(1u << 31)	/* *_1_SRC: programmatic */
#define	CNTR_EN		(1u << 0)	/* CNTR_CTRL: up, sawtooth */
#define	EVENTS		0xffu		/* CHAN_INTERRUPT: all eight */

/* UART4's registers, a word apart (the manual's Table 14-141). */
typedef struct {
	volatile uint32_t	rbr_thr_dll;
	volatile uint32_t	ier_dlh;
	volatile uint32_t	iir_fcr;
	volatile uint32_t	lcr;
	volatile uint32_t	mcr;
	volatile const uint32_t	lsr;
	uint32_t		gap0[25];
	volatile const uint32_t	usr;
	uint32_t		gap1[2];
	volatile uint32_t	srr;
	uint32_t		gap2[13];
	volatile uint32_t	dlf;
} uart_t;

static_assert(offsetof(uart_t, lsr) == 0x14, "LSR");
static_assert(offsetof(uart_t, usr) == 0x7c, "USR");
static_assert(offsetof(uart_t, srr) == 0x88, "SRR");
static_assert(offsetof(uart_t, dlf) == 0xc0, "DLF");

#define	UART4		((uart_t *)(uintptr_t)0x4901c000u)
#define	LCR_DLAB	(1u << 7)
#define	LCR_8N1		0x03u
#define	FCR_FIFOE	(1u << 0)
#define	FCR_RFIFOR	(1u << 1)
#define	FCR_XFIFOR	(1u << 2)
#define	LSR_DR		(1u << 0)
#define	LSR_FAULTS	(0xfu << 1)	/* overrun, parity, framing, break */
#define	LSR_TEMT	(1u << 6)	/* transmitter empty; clear in reset */
#define	USR_TFNF	(1u << 1)	/* transmit FIFO not full */
#define	SRR_UR		(1u << 0)

/* The baud divisor, in sixteenths: the integer part and the fraction. */
#define	SERIAL_HZ	(SMLM_ALIF_HP_TICK_HZ / 4u)
#define	DIVISOR_16THS	((SERIAL_HZ + 115200u / 2u) / 115200u)
#define	DIVISOR		(DIVISOR_16THS / 16u)
#define	DIVISOR_FRACTION	(DIVISOR_16THS % 16u)

static_assert(DIVISOR == 54 && DIVISOR_FRACTION == 4, "115207 baud");

/* The peripheral clock control and its UART word (the manual's Table 7-15). */
#define	CLOCK_CTRL	(*(volatile uint32_t *)(uintptr_t)0x4902f000u)
#define	PCLK_FORCE	(1u << 30)
#define	UART_CTRL	(*(volatile uint32_t *)(uintptr_t)0x4902f008u)
#define	UART4_CKEN	(1u << 4)
#define	UART4_CLK_SEL	(1u << 12)	/* the bus clock, not the oscillator */

/*
 * The pin mux words of P12_1 (receive) and P12_2 (transmit); UART4 is
 * function 2 of both.
 */
#define	PIN_RX		(*(volatile uint32_t *)(uintptr_t)0x1a603184u)
#define	PIN_TX		(*(volatile uint32_t *)(uintptr_t)0x1a603188u)
#define	PIN_MUX		0x7u
#define	PIN_UART4	0x2u
#define	PIN_REN		(1u << 16)

#define	FIFO_BYTES	32u
/* The longest wait for room in the transmit FIFO. */
#define	ROOM_TICKS	(2u * FIFO_BYTES * SMLM_ALIF_HP_BYTE_TICKS)
/* The longest wait for the UART's own reset, a few cycles of its clocks. */
#define	RESET_TICKS	SMLM_ALIF_HP_BYTE_TICKS

void
smlm_alif_hp_counter_start(void)
{
	UTIMER_GLOBAL->clock_enable |= CHANNEL_BIT;
	for (size_t i = 0; i < SOURCES; i++)
		UTIMER_CHANNEL->sources[i] = 0;
	UTIMER_CHANNEL->chan_interrupt_mask = EVENTS;
	UTIMER_CHANNEL->compare_ctrl_a = 0;
	UTIMER_CHANNEL->compare_ctrl_b = 0;
	UTIMER_CHANNEL->buf_op_ctrl = 0;
	UTIMER_CHANNEL->chan_interrupt = EVENTS;
	UTIMER_CHANNEL->sources[START_1_SRC] = PGM_EN;
	UTIMER_CHANNEL->sources[CLEAR_1_SRC] = PGM_EN;
	UTIMER_CHANNEL->cntr_ptr = UINT32_MAX;
	UTIMER_CHANNEL->cntr_ctrl = CNTR_EN;
	UTIMER_GLOBAL->cntr_clear = CHANNEL_BIT;
	UTIMER_GLOBAL->cntr_start = CHANNEL_BIT;
	__DSB();
}

uint32_t
smlm_alif_hp_counter(void)
{
	return (UTIMER_CHANNEL->cntr);
}

void
smlm_alif_hp_console_init(void)
{
	uint32_t since;

	CLOCK_CTRL |= PCLK_FORCE;
	UART_CTRL |= UART4_CKEN | UART4_CLK_SEL;
	PIN_RX = (PIN_RX & ~PIN_MUX) | PIN_UART4 | PIN_REN;
	__DSB();
	/* The UART's own reset: no transfer under way. */
	UART4->srr = SRR_UR;
	/*
	 * A write before the reset is over is lost.  A UART that never leaves
	 * it takes no byte, which console_write's bound then reports.
	 */
	since = smlm_alif_hp_counter();
	while ((UART4->lsr & LSR_TEMT) == 0 &&
	    (uint32_t)(smlm_alif_hp_counter() - since) <= RESET_TICKS)
		;
	UART4->ier_dlh = 0;
	UART4->mcr = 0;
	UART4->lcr = LCR_DLAB;
	UART4->dlf = DIVISOR_FRACTION;
	UART4->rbr_thr_dll = DIVISOR;
	UART4->ier_dlh = 0;
	UART4->lcr = LCR_8N1;
	/* Both FIFOs empty, and any error the receiver reported dropped. */
	UART4->iir_fcr = FCR_FIFOE | FCR_RFIFOR | FCR_XFIFOR;
	(void)UART4->lsr;
	/* Routed last, so the pin goes straight to the idle level. */
	__DSB();
	PIN_TX = (PIN_TX & ~PIN_MUX) | PIN_UART4;
	__DSB();
}

bool
smlm_alif_hp_console_write(const char *bytes, size_t length)
{
	for (size_t i = 0; i < length; i++) {
		uint32_t since = smlm_alif_hp_counter();

		while ((UART4->usr & USR_TFNF) == 0)
			if ((uint32_t)(smlm_alif_hp_counter() - since) >
			    ROOM_TICKS)
				return (false);
		UART4->rbr_thr_dll = (uint8_t)bytes[i];
	}
	return (true);
}

smlm_alif_hp_poll_t
smlm_alif_hp_console_poll(void)
{
	uint32_t now = smlm_alif_hp_counter();
	uint32_t lsr = UART4->lsr;
	bool ready = (lsr & LSR_DR) != 0;

	return ((smlm_alif_hp_poll_t){ .now = now, .ready = ready,
	    .byte = ready ? (uint8_t)UART4->rbr_thr_dll : 0,
	    .fault = (lsr & LSR_FAULTS) != 0 });
}
