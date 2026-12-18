/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The console: UART0 of the AN547, a CMSDK APB UART, transmit only, by
 * polling.  QEMU connects it to the machine's first serial port.  Output
 * only ever leaves through smlm_an547_write, so the firmware has one path
 * to its console.
 */

#include <stddef.h>
#include <stdint.h>

#include "an547.h"

void
smlm_an547_uart_init(void)
{
	/*
	 * The divisor is the APB clock over the baud rate; the UART refuses
	 * to transmit with one below 16 (an547.h).  QEMU models no line
	 * timing, so any valid divisor serves it; a board sets its own.
	 */
	smlm_an547_uart0->bauddiv = SMLM_AN547_UART_BAUDDIV_MIN;
	smlm_an547_uart0->ctrl = SMLM_AN547_UART_CTRL_TX_EN;
}

void
smlm_an547_write(const char *text, size_t length)
{
	for (size_t i = 0; i < length; i++) {
		/* Bounded by the UART draining its buffer at the line rate. */
		while ((smlm_an547_uart0->state &
		    SMLM_AN547_UART_STATE_TX_FULL) != 0)
			continue;
		smlm_an547_uart0->data = (uint8_t)text[i];
	}
}

void
smlm_an547_puts(const char *text)
{
	size_t length = 0;

	while (text[length] != '\0')
		length++;
	smlm_an547_write(text, length);
}

void
smlm_an547_put_hex(uint32_t value)
{
	char digits[10] = { '0', 'x' };

	for (size_t i = 0; i < 8; i++)
		digits[2 + i] = "0123456789abcdef"[(value >> (28 - 4 * i)) & 0xf];
	smlm_an547_write(digits, sizeof(digits));
}
