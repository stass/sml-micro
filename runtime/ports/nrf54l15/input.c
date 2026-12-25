/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15's input pins (input.h), numbered as in pin.c.
 *
 * The datasheet (4503_018 v1.0) gives the pin's sense mechanism (8.8.2), its
 * event and interrupt (8.9.2) and the ports that have them (8.8.3): P0 and P1.  A
 * pin of P2 is read alone.  A pin senses one level, which is what it is asked for,
 * and a pin that has that level sets its bit of the port's latch; the port's event
 * comes as the latch leaves zero, and again when a clear of it leaves a bit.  So a
 * handler that clears the event before it looks at the latch loses none.  The
 * latch also keeps clear of a current that the chip's erratum 114 describes.
 */

#include "nrf.h"

#include "input.h"
#include "nrf54l15.h"

/* An input whose buffer is connected, its control GPIO's, with no sense. */
#define	PIN_INPUT							\
	((GPIO_PIN_CNF_DIR_Input << GPIO_PIN_CNF_DIR_Pos) |		\
	(GPIO_PIN_CNF_INPUT_Connect << GPIO_PIN_CNF_INPUT_Pos) |	\
	(GPIO_PIN_CNF_SENSE_Disabled << GPIO_PIN_CNF_SENSE_Pos) |	\
	(GPIO_PIN_CNF_CTRLSEL_GPIO << GPIO_PIN_CNF_CTRLSEL_Pos))
static_assert(GPIO_PIN_CNF_SENSE_Disabled == 0, "a cleared field is no sense");

/* The lowest priority, behind the clock's handlers. */
#define	PRIORITY	((1u << __NVIC_PRIO_BITS) - 1)

enum { PINS = 32 };

/* A port, and its event's block and line where it has them. */
typedef struct bank {
	NRF_GPIO_Type	*port;
	NRF_GPIOTE_Type	*events;
	IRQn_Type	 line;
} bank_t;

static const bank_t banks[] = {
	{ NRF_P0_S, NRF_GPIOTE30_S, GPIOTE30_0_IRQn },
	{ NRF_P1_S, NRF_GPIOTE20_S, GPIOTE20_0_IRQn },
	{ .port = NRF_P2_S },
};

static uint32_t
pull_field(uint32_t pull)
{
	if (pull == SMLM_KINDS_WORD_Pin_input_pull_up)
		return (GPIO_PIN_CNF_PULL_Pullup << GPIO_PIN_CNF_PULL_Pos);
	if (pull == SMLM_KINDS_WORD_Pin_input_pull_down)
		return (GPIO_PIN_CNF_PULL_Pulldown << GPIO_PIN_CNF_PULL_Pos);
	return (GPIO_PIN_CNF_PULL_Disabled << GPIO_PIN_CNF_PULL_Pos);
}

void
smlm_input_forget(uint32_t pin)
{
	banks[pin / PINS].port->PIN_CNF[pin % PINS] &= ~GPIO_PIN_CNF_SENSE_Msk;
}

void
smlm_input_claim(uint32_t pin, uint32_t pull)
{
	const bank_t *bank = &banks[pin / PINS];

	bank->port->PIN_CNF[pin % PINS] = PIN_INPUT | pull_field(pull);
	if (bank->events == NULL)
		return;
#ifndef SMLM_NRF54L15_SEED_INPUT_ALONE
	bank->port->DETECTMODE = GPIO_DETECTMODE_DETECTMODE_LDETECT <<
	    GPIO_DETECTMODE_DETECTMODE_Pos;
#endif
	bank->events->INTENSET0 = GPIOTE_INTENSET0_PORT0SECURE_Msk;
	NVIC_SetPriority(bank->line, PRIORITY);
	NVIC_EnableIRQ(bank->line);
}

bool
smlm_input_level(uint32_t pin)
{
	return ((banks[pin / PINS].port->IN >> pin % PINS & 1u) != 0);
}

/*
 * The pin senses nothing while its bit of the latch is cleared, so the bit is set
 * by the level asked for and by nothing before it.
 */
void
smlm_input_ask(uint32_t pin, bool high)
{
	const bank_t *bank = &banks[pin / PINS];
	volatile uint32_t *cnf = &bank->port->PIN_CNF[pin % PINS];
	const uint32_t sense = high ? GPIO_PIN_CNF_SENSE_High :
	    GPIO_PIN_CNF_SENSE_Low;

	if (bank->events == NULL)
		return;
	smlm_input_forget(pin);
	bank->port->LATCH = 1u << pin % PINS;
	*cnf |= sense << GPIO_PIN_CNF_SENSE_Pos;
}

/*
 * The port's event.  A bit that is set again by a sense on its way out finds the
 * pin asked for nothing, and is only cleared.
 */
static void
port_event(uint32_t first)
{
	const bank_t *bank = &banks[first / PINS];
	uint32_t found;

	bank->events->EVENTS_PORT[0].SECURE = 0;
	(void)bank->events->EVENTS_PORT[0].SECURE;
	found = bank->port->LATCH;
	for (uint32_t i = 0; i < PINS; i++) {
		if ((found >> i & 1u) == 0 || (bank->port->PIN_CNF[i] &
		    GPIO_PIN_CNF_SENSE_Msk) == 0)
			continue;
		smlm_input_forget(first + i);
		smlm_input_changed(first + i);
#ifdef SMLM_NRF54L15_SEED_INPUT_ALONE
		/*
		 * Seeded fault: one pin served for an event that comes from
		 * the pins and not from the latch.
		 */
		break;
#endif
	}
	bank->port->LATCH = found;
#ifndef SMLM_NRF54L15_SEED_INPUT_UNRUNG
	smlm_nrf54l15_doorbell_ring();
#endif
	__DSB();
}

void
smlm_nrf54l15_input_p0_irq(void)
{
	port_event(0);
}

void
smlm_nrf54l15_input_p1_irq(void)
{
	port_event(PINS);
}
