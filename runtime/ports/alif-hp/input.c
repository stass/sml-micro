/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The Alif Ensemble's input pins (input.h), numbered as in pin.h.
 *
 * The hardware reference manual (AHRM0007 v2.11) gives the registers of a GPIO
 * port (13.5) and its interrupts (13.4.3): each pin has a line of its own at the
 * interrupt controller (10.2), which follows the pin's level.  So the line's enable
 * is what a level is asked for with, and the handler takes it back there without a
 * write to the port, whose registers eight pins share: the engine's thread is the
 * only one that writes them.
 */

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "input.h"
#include "pin.h"

/* Of the pad's word: its function, its strength's reset value, its receiver. */
#define	PAD_GPIO	0x0u
#define	PAD_REN		(1u << 16)
#define	PAD_SMT		(1u << 17)	/* hysteresis */
#define	PAD_P_UP	(1u << 19)
#define	PAD_P_DOWN	(2u << 19)
#define	PAD_E_4MA	(1u << 21)

/* The ports that have a pin mux. */
enum { PORTS = 15 };

/* An exception's number is its line's and these before it. */
#define	EXCEPTIONS	16u

static IRQn_Type
line_of(uint32_t pin)
{
	return ((IRQn_Type)(SMLM_ALIF_HP_IRQ_GPIO + pin));
}

/* The pad's bits for a pull, a word of the kind. */
static uint32_t
pull_bits(uint32_t pull)
{
	if (pull == SMLM_KINDS_WORD_Pin_input_pull_up)
		return (PAD_P_UP);
	if (pull == SMLM_KINDS_WORD_Pin_input_pull_down)
		return (PAD_P_DOWN);
	return (0);
}

/*
 * The bits that ask for a high level, for each port, as its polarity register has
 * them: a read of the register costs the core some 70 cycles.
 */
static uint8_t asked_high[PORTS];

static void
write_bit(uint32_t pin, uint32_t offset, bool value)
{
	volatile uint32_t *reg = smlm_alif_hp_gpio(pin, offset);
	const uint32_t bit = 1u << pin % 8;

	*reg = value ? *reg | bit : *reg & ~bit;
}

void
smlm_input_forget(uint32_t pin)
{
	NVIC_DisableIRQ(line_of(pin));
}

void
smlm_input_claim(uint32_t pin, uint32_t pull)
{
	smlm_input_forget(pin);
	write_bit(pin, SMLM_ALIF_HP_GPIO_DDR, false);
	*smlm_alif_hp_pad(pin) = PAD_GPIO | PAD_REN | PAD_SMT | PAD_E_4MA |
	    pull_bits(pull);
	/* The line follows the level itself, not an edge and not a rest of it. */
	write_bit(pin, SMLM_ALIF_HP_GPIO_INTTYPE_LEVEL, false);
	write_bit(pin, SMLM_ALIF_HP_GPIO_INT_BOTHEDGE, false);
	write_bit(pin, SMLM_ALIF_HP_GPIO_DEBOUNCE, false);
	write_bit(pin, SMLM_ALIF_HP_GPIO_INTMASK, false);
	write_bit(pin, SMLM_ALIF_HP_GPIO_INTEN, true);
	NVIC_SetPriority(line_of(pin), SMLM_ALIF_HP_LOWEST_PRIORITY);
}

bool
smlm_input_level(uint32_t pin)
{
	return ((*smlm_alif_hp_gpio(pin, SMLM_ALIF_HP_GPIO_EXT_PORTA) >>
	    pin % 8 & 1u) != 0);
}

/*
 * The read back waits until the line follows the level asked for, so that what is
 * pending of the other one is cleared for good, and one that is there already is
 * pending again at once.
 */
void
smlm_input_ask(uint32_t pin, bool high)
{
	volatile uint32_t *polarity = smlm_alif_hp_gpio(pin,
	    SMLM_ALIF_HP_GPIO_INT_POLARITY);
	const uint32_t port = pin / 8, bit = 1u << pin % 8;

	smlm_input_forget(pin);
#ifdef SMLM_ALIF_HP_SEED_INPUT_ALONE
	/* Seeded fault: the port's other pins are forgotten. */
	asked_high[port] = 0;
#endif
	asked_high[port] = (uint8_t)(high ? asked_high[port] | bit :
	    asked_high[port] & ~bit);
	*polarity = asked_high[port];
	(void)*polarity;
	__DSB();
	NVIC_ClearPendingIRQ(line_of(pin));
	NVIC_EnableIRQ(line_of(pin));
}

/* A level that a pin was asked for, on the pin's own line. */
void
smlm_alif_hp_input_irq(void)
{
	const uint32_t pin = __get_IPSR() - EXCEPTIONS - SMLM_ALIF_HP_IRQ_GPIO;

	smlm_input_forget(pin);
	smlm_input_changed(pin);
#ifndef SMLM_ALIF_HP_SEED_INPUT_UNRUNG
	smlm_alif_hp_doorbell_ring();
#endif
}
