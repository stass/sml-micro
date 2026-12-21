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
 * The run format's lines are built from spec/run's tables (smlm_run.h):
 * each line's tag and each field's form and width come from there, so
 * nothing here restates them.  While a block is open every byte the writer
 * sends is added to the block's CRC-32, which the end line carries.  The
 * block is kept in memory startup neither copies nor clears, so a life
 * that re-enters the reset path, having marked the block for it, with no
 * reset recorded since, ends the block the earlier life opened; any other
 * boot finds no block open.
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

/* A line being built, at most the format's line length with its newline. */
typedef struct line {
	char			text[SMLM_RUN_LINE_BYTES];
	size_t			length;
	smlm_run_line_kind_t	kind;
	uint8_t			fields;
	bool			ok;
} line_t;

static void
put(line_t *line, char c)
{
	if (line->length < sizeof(line->text))
		line->text[line->length++] = c;
	else
		line->ok = false;
}

/* Starts a line of kind: its tag. */
static line_t
line_open(smlm_run_line_kind_t kind)
{
	smlm_run_line_kind_info_t info;
	line_t line = { .kind = kind, .ok = smlm_run_line_kind_lookup(kind,
	    &info) };

	if (line.ok)
		for (const char *c = info.tag; *c != '\0'; c++)
			put(&line, *c);
	return (line);
}

/*
 * The field's form, when it is the next field of the line being built;
 * else the line is marked not well formed.  A space parts the field from
 * what is before it; an untagged line's first field starts the line.
 */
static smlm_run_form_info_t
open_field(line_t *line, smlm_run_line_field_t field, smlm_run_form_t *form)
{
	smlm_run_line_field_info_t info;
	smlm_run_form_info_t form_info = { 0 };

	if (!smlm_run_line_field_lookup(field, &info) ||
	    info.kind != line->kind || info.position != line->fields + 1 ||
	    !smlm_run_form_lookup(info.form, &form_info)) {
		line->ok = false;
		return (form_info);
	}
	line->fields++;
	*form = info.form;
	if (line->length > 0)
		put(line, ' ');
	return (form_info);
}

/* Appends value as count lower-case hex digits. */
static void
put_hex(line_t *line, uint64_t value, uint8_t count)
{
	static const char digits[] = "0123456789abcdef";

	if (count == 0 || count > 16) {
		line->ok = false;
		return;
	}
	for (int shift = 4 * (count - 1); shift >= 0; shift -= 4)
		put(line, digits[(value >> shift) & 0xfu]);
}

/* A field of a hex form, at its form's count of digits, or a flag. */
static void
put_value(line_t *line, smlm_run_line_field_t field, uint64_t value)
{
	smlm_run_form_t form = 0;
	smlm_run_form_info_t info = open_field(line, field, &form);

	if (!line->ok)
		return;
	if (form == SMLM_RUN_FORM_FLAG)
		put(line, value != 0 ? '1' : '0');
	else
		put_hex(line, value, info.digits);
}

/* A field of a word's form (a result or a refusal): the word itself. */
static void
put_word(line_t *line, smlm_run_line_field_t field, smlm_run_form_t want,
    const char *word)
{
	smlm_run_form_t form = 0;

	(void)open_field(line, field, &form);
	if (!line->ok || form != want) {
		line->ok = false;
		return;
	}
	for (const char *c = word; *c != '\0'; c++)
		put(line, *c);
}

/* A field of the text form: printable ASCII, at least one byte. */
static void
put_text(line_t *line, smlm_run_line_field_t field, const char *text)
{
	smlm_run_form_t form = 0;

	(void)open_field(line, field, &form);
	if (!line->ok || form != SMLM_RUN_FORM_TEXT || *text == '\0') {
		line->ok = false;
		return;
	}
	for (const char *c = text; *c != '\0'; c++) {
		if (*c < 0x20 || *c > 0x7e)
			line->ok = false;
		put(line, *c);
	}
}

/*
 * Ends the line with its newline and sends it whole, if well formed.
 */
static bool
line_send(line_t *line)
{
	put(line, '\n');
	if (!line->ok)
		return (false);
	return (smlm_nrf54l15_write(line->text, line->length));
}

bool
smlm_nrf54l15_write_ready(uint32_t build, smlm_nrf54l15_boot_t boot)
{
	line_t line = line_open(SMLM_RUN_LINE_KIND_READY);

	put_value(&line, SMLM_RUN_LINE_FIELD_READY_BUILD, build);
	put_value(&line, SMLM_RUN_LINE_FIELD_READY_REASONS, boot.reset_reasons);
	put_value(&line, SMLM_RUN_LINE_FIELD_READY_WATCHDOG,
	    boot.watchdog_running);
	return (line_send(&line));
}

bool
smlm_nrf54l15_write_ack(uint64_t reset_value)
{
	line_t line = line_open(SMLM_RUN_LINE_KIND_ACK);

	put_value(&line, SMLM_RUN_LINE_FIELD_ACK_RESET_VALUE, reset_value);
	return (line_send(&line));
}

bool
smlm_nrf54l15_write_refused(smlm_run_refusal_t why)
{
	smlm_run_refusal_info_t info;
	line_t line = line_open(SMLM_RUN_LINE_KIND_REFUSED);

	if (!smlm_run_refusal_lookup(why, &info))
		return (false);
	put_word(&line, SMLM_RUN_LINE_FIELD_REFUSED_WHY, SMLM_RUN_FORM_REFUSAL,
	    info.word);
	return (line_send(&line));
}

bool
smlm_nrf54l15_write_begin(uint32_t build, uint64_t execution,
    uint32_t reset_reasons)
{
	line_t line = line_open(SMLM_RUN_LINE_KIND_BEGIN);

	put_value(&line, SMLM_RUN_LINE_FIELD_BEGIN_BUILD, build);
	put_value(&line, SMLM_RUN_LINE_FIELD_BEGIN_EXECUTION, execution);
	put_value(&line, SMLM_RUN_LINE_FIELD_BEGIN_REASONS, reset_reasons);
	if (line.ok)
		block_write(SMLM_NRF54L15_BLOCK_OPEN, execution,
		    smlm_run_crc_begin());
	else
		block_close();
	return (line_send(&line));
}

bool
smlm_nrf54l15_write_out(const char *text)
{
	line_t line = line_open(SMLM_RUN_LINE_KIND_OUT);

	put_text(&line, SMLM_RUN_LINE_FIELD_OUT_TEXT, text);
	return (line_send(&line));
}

bool
smlm_nrf54l15_write_trace(const uint8_t *record, size_t count)
{
	static const char digits[] = "0123456789abcdef";
	smlm_run_form_t form = 0;
	line_t line = line_open(SMLM_RUN_LINE_KIND_TRACE);

	(void)open_field(&line, SMLM_RUN_LINE_FIELD_TRACE_RECORD, &form);
	if (!line.ok || form != SMLM_RUN_FORM_RECORD || count == 0)
		return (false);
	for (size_t i = 0; i < count; i++) {
		put(&line, digits[record[i] >> 4]);
		put(&line, digits[record[i] & 0xfu]);
	}
	return (line_send(&line));
}

/*
 * The end line: the block's execution, the result's word and the status,
 * then the CRC-32 of every byte of the block before the checksum's digits,
 * this line's included.  The block is closed whether or not it is sent.
 */
bool
smlm_nrf54l15_write_end(smlm_run_result_t result, uint32_t status)
{
	smlm_run_result_info_t info;
	smlm_run_form_t form = 0;
	smlm_run_form_info_t sum;
	line_t line = line_open(SMLM_RUN_LINE_KIND_END);
	block_t block;
	bool open = block_read(&block, SMLM_NRF54L15_BLOCK_OPEN);

	block_close();
	if (!open || !smlm_run_result_lookup(result, &info) ||
	    (!info.status && status != 0))
		return (false);
	put_value(&line, SMLM_RUN_LINE_FIELD_END_EXECUTION, block.execution);
	put_word(&line, SMLM_RUN_LINE_FIELD_END_RESULT, SMLM_RUN_FORM_RESULT,
	    info.word);
	put_value(&line, SMLM_RUN_LINE_FIELD_END_STATUS, status);
	sum = open_field(&line, SMLM_RUN_LINE_FIELD_END_CHECKSUM, &form);
	if (!line.ok || form != SMLM_RUN_FORM_WORD)
		return (false);
	put_hex(&line, smlm_run_crc_end(smlm_run_crc_add(block.crc,
	    (const uint8_t *)line.text, line.length)), sum.digits);
	return (line_send(&line));
}
