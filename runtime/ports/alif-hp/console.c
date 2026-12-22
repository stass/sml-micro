/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The console, UART4.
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
 * The wait for room in the FIFO is bounded by the clock's counter, never by
 * the core's cycle counter, which a debugger that exits stops.
 */

#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "uart4.h"

#define	LCR_DLAB	(1u << 7)
#define	LCR_8N1		0x03u
#define	FCR_FIFOE	(1u << 0)
#define	FCR_RFIFOR	(1u << 1)
#define	FCR_XFIFOR	(1u << 2)
#define	LSR_DR		(1u << 0)
#define	LSR_FAULTS	(0xfu << 1)	/* overrun, parity, framing, break */
#define	USR_TFNF	(1u << 1)	/* transmit FIFO not full */
#define	SRR_UR		(1u << 0)

/* The baud divisor, in sixteenths: the integer part and the fraction. */
#define	SERIAL_HZ	(SMLM_ALIF_HP_BUS_HZ / 4u)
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

/* The longest wait for room in the transmit FIFO. */
#define	ROOM_TICKS	(2u * UART4_FIFO_BYTES * SMLM_ALIF_HP_BYTE_TICKS)
/*
 * The longest wait for the UART's own reset, a few cycles of its clocks,
 * in reads of its status, each of them longer than one of those cycles.
 */
#define	RESET_READS	1024u

void
smlm_alif_hp_console_stop(void)
{
	CLOCK_CTRL |= PCLK_FORCE;
	UART_CTRL |= UART4_CKEN | UART4_CLK_SEL;
	/* Read back, so that the UART's clocks run when its reset comes. */
	(void)UART_CTRL;
	__DSB();
	UART4->srr = SRR_UR;
	(void)UART4->lsr;
	__DSB();
}

void
smlm_alif_hp_console_init(void)
{
	PIN_RX = (PIN_RX & ~PIN_MUX) | PIN_UART4 | PIN_REN;
	__DSB();
	/* No transfer under way. */
	smlm_alif_hp_console_stop();
	/*
	 * A write before the reset is over is lost.  A UART that never leaves
	 * it takes no byte, which console_write's bound then reports.
	 */
	for (uint32_t i = 0; i < RESET_READS &&
	    (UART4->lsr & UART4_LSR_TEMT) == 0; i++)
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

		/*
		 * A read takes more than a tick, so the number of them
		 * bounds the wait too, should the counter stand still.
		 */
		for (uint32_t reads = 0; (UART4->usr & USR_TFNF) == 0; reads++)
			if (reads > ROOM_TICKS ||
			    (uint32_t)(smlm_alif_hp_counter() - since) >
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
