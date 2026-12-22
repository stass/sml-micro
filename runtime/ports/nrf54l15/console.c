/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The console: UARTE20 on the PDK's debugger serial port 1 (P1.04
 * transmits), 115200 baud, eight data bits, no parity, one stop bit, no
 * flow control, so the transmitter never waits for the host.  The UARTE
 * transmits only by EasyDMA from RAM: the writer copies bytes into a
 * buffer of its own, checks the buffer's range against RAM, starts the
 * transfer and waits for its end, bounded by the bytes' line time and a
 * margin.  The receiver takes the runner's one line per boot by one EasyDMA
 * transfer of the line's fixed length into a buffer the caller gives, with
 * no flush, no match and no read of the received count.  The console uses
 * no interrupt.
 *
 * The run format's lines are made by the writer every board shares
 * (run_line.h); this file sends them and keeps the block.  While a block
 * is open every byte sent is added to the block's CRC-32, which the end
 * line carries.  The block is kept in memory startup neither copies nor
 * clears, so a life that re-enters the reset path, having marked the block
 * for it, with no reset recorded since, ends the block the earlier life
 * opened; any other boot finds no block open.
 */

#include <stddef.h>
#include <stdint.h>

#include "nrf.h"
#include "run_line.h"
#include "smlm_run.h"

#include "dma.h"
#include "nrf54l15.h"

/* The linked RAM, the range every EasyDMA transfer must lie in. */
extern uint8_t smlm_nrf54l15_ram_start[];
extern uint8_t smlm_nrf54l15_ram_end[];

enum {
	SMLM_NRF54L15_CONSOLE_PORT = 1,
	SMLM_NRF54L15_CONSOLE_TXD_PIN = 4,
	SMLM_NRF54L15_CONSOLE_RXD_PIN = 5,
	SMLM_NRF54L15_TX_BUFFER_BYTES = 64,
	/*
	 * A byte's line time at 115200 baud, ten bits, is 86.8 us, 11112
	 * cycles at 128 MHz; the wait's loop reads one register per
	 * iteration, at least a cycle, so this many iterations per byte, and
	 * as many again for the transfer's start, outlast the line time; the
	 * factor of two is the margin.
	 */
	SMLM_NRF54L15_WAIT_PER_BYTE = 11112 * 2,
	/* Stopping takes at most a byte's time; four, with the margin. */
	SMLM_NRF54L15_STOP_WAIT = SMLM_NRF54L15_WAIT_PER_BYTE * 4,
	/*
	 * The block's marks: open, "blok"; and open and handed to the next
	 * life by a re-entry of the reset path, "rent".
	 */
	SMLM_NRF54L15_BLOCK_OPEN = 0x626c6f6bu,
	SMLM_NRF54L15_BLOCK_REENTERING = 0x72656e74u,
};

/* The transmit buffer, in RAM by its placement in .bss. */
static uint8_t smlm_nrf54l15_tx_buffer[SMLM_NRF54L15_TX_BUFFER_BYTES];

/* Whether a transmit was started and has not been seen to end. */
static bool smlm_nrf54l15_tx_busy;

/*
 * The open block: the start line's execution identifier and the block's
 * CRC-32 so far.  The memory holds garbage at power-on and whatever an
 * earlier life left after a reset, power-on and brownout included, which
 * record no reset reason; so it is read as untrusted: a block holds a mark
 * only while its check is the CRC-32 of the mark and the fields it guards
 * (block_read), every change rewrites the check, and closing clears it
 * all.  Volatile, so the compiler assumes nothing of what an earlier life
 * left there.
 */
typedef struct block {
	uint32_t	mark;
	uint64_t	execution;
	smlm_run_crc_t	crc;
	uint32_t	check;
} block_t;

[[gnu::section(".noinit")]] static volatile block_t smlm_nrf54l15_block;

static uint32_t
block_check(uint32_t mark, uint64_t execution, smlm_run_crc_t crc)
{
	const uint32_t words[4] = { mark, (uint32_t)execution,
		(uint32_t)(execution >> 32), crc.state };

	return (smlm_run_crc_end(smlm_run_crc_add(smlm_run_crc_begin(),
	    (const uint8_t *)words, sizeof(words))));
}

/* The block, copied once; whether it holds mark. */
static bool
block_read(block_t *block, uint32_t mark)
{
	*block = smlm_nrf54l15_block;
	return (block->mark == mark && block->check == block_check(mark,
	    block->execution, block->crc));
}

static void
block_write(uint32_t mark, uint64_t execution, smlm_run_crc_t crc)
{
	smlm_nrf54l15_block = (block_t){ .mark = mark,
	    .execution = execution, .crc = crc,
	    .check = block_check(mark, execution, crc) };
}

static void
block_close(void)
{
	smlm_nrf54l15_block = (block_t){ 0 };
}

void
smlm_nrf54l15_block_boot(uint32_t reset_reasons)
{
	block_t block;

	if (reset_reasons == 0 &&
	    block_read(&block, SMLM_NRF54L15_BLOCK_REENTERING))
		block_write(SMLM_NRF54L15_BLOCK_OPEN, block.execution,
		    block.crc);
	else
		block_close();
}

void
smlm_nrf54l15_block_reenter(void)
{
	block_t block;

	if (block_read(&block, SMLM_NRF54L15_BLOCK_OPEN))
		block_write(SMLM_NRF54L15_BLOCK_REENTERING, block.execution,
		    block.crc);
}

bool
smlm_nrf54l15_block_open(void)
{
	block_t block;

	return (block_read(&block, SMLM_NRF54L15_BLOCK_OPEN));
}

void
smlm_nrf54l15_console_init(void)
{
	NRF_P1_S->OUTSET = 1u << SMLM_NRF54L15_CONSOLE_TXD_PIN;
	NRF_P1_S->DIRSET = 1u << SMLM_NRF54L15_CONSOLE_TXD_PIN;
	/* Pulled up, so a line the host does not drive reads idle. */
	NRF_P1_S->PIN_CNF[SMLM_NRF54L15_CONSOLE_RXD_PIN] =
	    (GPIO_PIN_CNF_DIR_Input << GPIO_PIN_CNF_DIR_Pos) |
	    (GPIO_PIN_CNF_INPUT_Connect << GPIO_PIN_CNF_INPUT_Pos) |
	    (GPIO_PIN_CNF_PULL_Pullup << GPIO_PIN_CNF_PULL_Pos);

	NRF_UARTE20_S->PSEL.TXD =
	    (SMLM_NRF54L15_CONSOLE_TXD_PIN << UARTE_PSEL_TXD_PIN_Pos) |
	    (SMLM_NRF54L15_CONSOLE_PORT << UARTE_PSEL_TXD_PORT_Pos) |
	    (UARTE_PSEL_TXD_CONNECT_Connected << UARTE_PSEL_TXD_CONNECT_Pos);
	NRF_UARTE20_S->PSEL.RXD =
	    (SMLM_NRF54L15_CONSOLE_RXD_PIN << UARTE_PSEL_RXD_PIN_Pos) |
	    (SMLM_NRF54L15_CONSOLE_PORT << UARTE_PSEL_RXD_PORT_Pos) |
	    (UARTE_PSEL_RXD_CONNECT_Connected << UARTE_PSEL_RXD_CONNECT_Pos);
	NRF_UARTE20_S->BAUDRATE = UARTE_BAUDRATE_BAUDRATE_Baud115200 <<
	    UARTE_BAUDRATE_BAUDRATE_Pos;
	NRF_UARTE20_S->CONFIG = 0;
	NRF_UARTE20_S->ENABLE = UARTE_ENABLE_ENABLE_Enabled <<
	    UARTE_ENABLE_ENABLE_Pos;
}

/* Waits up to the stop bound for *event; clears it. */
static void
wait_stopped(volatile uint32_t *event)
{
	for (uint32_t i = 0; i < SMLM_NRF54L15_STOP_WAIT && *event == 0; i++)
		;
	*event = 0;
}

void
smlm_nrf54l15_console_stop(void)
{
	NRF_UARTE20_S->EVENTS_TXSTOPPED = 0;
	NRF_UARTE20_S->EVENTS_RXTO = 0;
	NRF_UARTE20_S->TASKS_DMA.TX.STOP = 1;
	NRF_UARTE20_S->TASKS_DMA.RX.STOP = 1;
	wait_stopped(&NRF_UARTE20_S->EVENTS_TXSTOPPED);
	wait_stopped(&NRF_UARTE20_S->EVENTS_RXTO);
	NRF_UARTE20_S->EVENTS_DMA.TX.END = 0;
	NRF_UARTE20_S->EVENTS_DMA.RX.END = 0;
	smlm_nrf54l15_tx_busy = false;
}

bool
smlm_nrf54l15_console_abort(void)
{
	bool interrupted = smlm_nrf54l15_tx_busy;

	smlm_nrf54l15_console_stop();
	return (interrupted);
}

void
smlm_nrf54l15_console_drain(void)
{
	NRF_UARTE20_S->EVENTS_TXSTOPPED = 0;
	NRF_UARTE20_S->TASKS_DMA.TX.STOP = 1;
	wait_stopped(&NRF_UARTE20_S->EVENTS_TXSTOPPED);
	smlm_nrf54l15_tx_busy = false;
}

bool
smlm_nrf54l15_receive_arm(uint8_t *buffer, size_t length)
{
	uintptr_t at = (uintptr_t)buffer;

	if (!smlm_nrf54l15_dma_range_ok(at, length,
	    (uintptr_t)smlm_nrf54l15_ram_start,
	    (uintptr_t)smlm_nrf54l15_ram_end))
		return (false);
	NRF_UARTE20_S->DMA.RX.PTR = (uint32_t)at;
	NRF_UARTE20_S->DMA.RX.MAXCNT = (uint32_t)length;
	NRF_UARTE20_S->EVENTS_DMA.RX.END = 0;
	__DSB();
	NRF_UARTE20_S->TASKS_DMA.RX.START = 1;
	return (true);
}

bool
smlm_nrf54l15_receive_done(void)
{
	return (NRF_UARTE20_S->EVENTS_DMA.RX.END != 0);
}

void
smlm_nrf54l15_receive_stop(void)
{
	NRF_UARTE20_S->EVENTS_RXTO = 0;
	NRF_UARTE20_S->TASKS_DMA.RX.STOP = 1;
	wait_stopped(&NRF_UARTE20_S->EVENTS_RXTO);
	NRF_UARTE20_S->EVENTS_DMA.RX.END = 0;
	__DSB();
}

/*
 * Sends one buffer's worth.  False, with nothing armed, when the buffer's
 * range is not in RAM; false, with the transmitter stopped, when the
 * transfer did not end in time.
 */
static bool
transmit(size_t length)
{
	uintptr_t at = (uintptr_t)smlm_nrf54l15_tx_buffer;

	if (!smlm_nrf54l15_dma_range_ok(at, length,
	    (uintptr_t)smlm_nrf54l15_ram_start,
	    (uintptr_t)smlm_nrf54l15_ram_end))
		return (false);
	NRF_UARTE20_S->DMA.TX.PTR = (uint32_t)at;
	NRF_UARTE20_S->DMA.TX.MAXCNT = (uint32_t)length;
	NRF_UARTE20_S->EVENTS_DMA.TX.END = 0;
	__DSB();
	smlm_nrf54l15_tx_busy = true;
	NRF_UARTE20_S->TASKS_DMA.TX.START = 1;
	for (uint32_t i = 0; i < (length + 1) * SMLM_NRF54L15_WAIT_PER_BYTE;
	    i++)
		if (NRF_UARTE20_S->EVENTS_DMA.TX.END != 0) {
			smlm_nrf54l15_tx_busy = false;
			return (true);
		}
	smlm_nrf54l15_console_stop();
	return (false);
}

bool
smlm_nrf54l15_write(const char *bytes, size_t length)
{
	block_t block;

	/* Every byte sent while a block is open is the block's. */
	if (block_read(&block, SMLM_NRF54L15_BLOCK_OPEN))
		block_write(SMLM_NRF54L15_BLOCK_OPEN, block.execution,
		    smlm_run_crc_add(block.crc, (const uint8_t *)bytes, length));
	while (length > 0) {
		size_t chunk = length < sizeof(smlm_nrf54l15_tx_buffer) ?
		    length : sizeof(smlm_nrf54l15_tx_buffer);

		__builtin_memcpy(smlm_nrf54l15_tx_buffer, bytes, chunk);
		if (!transmit(chunk))
			return (false);
		bytes += chunk;
		length -= chunk;
	}
	return (true);
}

/* Sends a line the writer made; false when it made none. */
static bool
send(bool made, const smlm_run_text_t *text)
{
	return (made && smlm_nrf54l15_write(text->bytes, text->length));
}

/* This runner loads no token, so the ready line carries the placeholder. */
bool
smlm_nrf54l15_write_ready(uint32_t build, smlm_nrf54l15_boot_t boot)
{
	smlm_run_text_t text;

	return (send(smlm_run_make_ready(&text, build, boot.reset_reasons,
	    boot.watchdog_running, SMLM_RUN_TOKEN_PLACEHOLDER), &text));
}

bool
smlm_nrf54l15_write_ack(uint64_t reset_value)
{
	smlm_run_text_t text;

	return (send(smlm_run_make_ack(&text, reset_value), &text));
}

bool
smlm_nrf54l15_write_refused(smlm_run_refusal_t why)
{
	smlm_run_text_t text;

	return (send(smlm_run_make_refused(&text, why), &text));
}

/* Opens the block, so the begin line is its first bytes. */
bool
smlm_nrf54l15_write_begin(uint32_t build, uint64_t execution,
    uint32_t reset_reasons)
{
	smlm_run_text_t text;
	bool made = smlm_run_make_begin(&text, build, execution,
	    reset_reasons);

	if (made)
		block_write(SMLM_NRF54L15_BLOCK_OPEN, execution,
		    smlm_run_crc_begin());
	else
		block_close();
	return (send(made, &text));
}

bool
smlm_nrf54l15_write_out(const char *message)
{
	smlm_run_text_t text;

	return (send(smlm_run_make_out(&text, message), &text));
}

bool
smlm_nrf54l15_write_trace(const uint8_t *record, size_t count)
{
	smlm_run_text_t text;

	return (send(smlm_run_make_trace(&text, record, count), &text));
}

/*
 * The end line, with the open block's execution and CRC-32.  The block is
 * closed before the line is sent, whether or not it is made, so the line's
 * own bytes are not added to a block that has ended.
 */
bool
smlm_nrf54l15_write_end(smlm_run_result_t result, uint32_t status)
{
	smlm_run_text_t text;
	block_t block;
	bool open = block_read(&block, SMLM_NRF54L15_BLOCK_OPEN);

	block_close();
	return (open && send(smlm_run_make_end(&text, block.execution, result,
	    status, block.crc), &text));
}
