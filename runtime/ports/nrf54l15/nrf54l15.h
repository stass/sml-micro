/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The nRF54L15 port's own interface, for the port's sources and its test
 * firmware: startup's facts about the boot, the console writer and the
 * run format's boot lines, the arenas, and the fault frame's check.  No
 * name of nrfx or CMSIS appears here; only the port's C files include
 * them.
 */

#ifndef SMLM_NRF54L15_H
#define	SMLM_NRF54L15_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "smlm_run.h"
#include "smlmicro.h"

/*
 * What the reset path found and did, for the boot's ready line and its
 * evidence: the reset reasons it read before clearing them, whether a
 * watchdog was running, whether a watchdog's expiry is among those reasons,
 * and whether each crystal started within its bound.
 */
typedef struct smlm_nrf54l15_boot {
	uint32_t	reset_reasons;
	bool		watchdog_running;
	bool		watchdog_reset;
	bool		hfxo_started;
	bool		lfxo_started;
} smlm_nrf54l15_boot_t;

/* The boot as the reset path recorded it. */
smlm_nrf54l15_boot_t	smlm_nrf54l15_boot(void);

/* The arenas the link reserved: `normal`, and `dma`, which may be empty. */
typedef struct smlm_nrf54l15_arenas {
	uint8_t	*normal;
	size_t	 normal_bytes;
	uint8_t	*dma;
	size_t	 dma_bytes;
} smlm_nrf54l15_arenas_t;

smlm_nrf54l15_arenas_t	smlm_nrf54l15_arenas(void);

/*
 * Whether the bytes [address, address + bytes) lie wholly within
 * [ram_start, ram_end), the range EasyDMA may be pointed at.  An empty
 * range is refused: no transfer of nothing is ever armed.  Pure, so the
 * check runs before any register is written.
 */
static inline bool
smlm_nrf54l15_dma_range_ok(uintptr_t address, size_t bytes,
    uintptr_t ram_start, uintptr_t ram_end)
{
	return (bytes != 0 && address >= ram_start && address < ram_end &&
	    bytes <= ram_end - address);
}

/* The console: UARTE20 on the debugger's serial port 1, 115200 baud. */
void	smlm_nrf54l15_console_init(void);

/*
 * Stops UARTE20's transmitter and receiver and waits, bounded, until each
 * says it has stopped, so EasyDMA no longer reads or writes its buffers.
 */
void	smlm_nrf54l15_console_stop(void);

/*
 * Writes the bytes by EasyDMA, a buffer's worth at a time, waiting for
 * each transfer's end no longer than its line time and a margin.  Returns
 * false, with the transfer stopped, when one did not end in that time;
 * the bytes after it are not sent.
 */
bool	smlm_nrf54l15_write(const char *bytes, size_t length);

/*
 * The run format's lines a boot writes outside any block: the ready line,
 * with the build identifier and what the boot found; and a body line of
 * the test's own text (out), which before a start line is evidence only.
 * Each returns false when the line is not well formed or its transmit
 * failed.
 */
bool	smlm_nrf54l15_write_ready(uint32_t build, smlm_nrf54l15_boot_t boot);
bool	smlm_nrf54l15_write_out(const char *text);

/*
 * A body line of one trace record, its count bytes in hex: false, with
 * nothing sent, when the record is empty or its line would pass the run
 * format's line bound (more than SMLM_RUN_RECORD_BYTES bytes), or when its
 * transmit failed.
 */
bool	smlm_nrf54l15_write_trace(const uint8_t *record, size_t count);

/*
 * Stops whatever transfer is running, as console_stop does, and reports
 * whether a transmit was in flight, so a fault record that interrupted
 * one can start on a line of its own.
 */
bool	smlm_nrf54l15_console_abort(void);

/*
 * Stops the transmitter once its transfer has ended and waits, bounded,
 * until it has stopped, so the last byte has left the line before the
 * caller resets the device.
 */
void	smlm_nrf54l15_console_drain(void);

/*
 * The receive of the runner's line: one EasyDMA transfer of exactly length
 * bytes into buffer, with no flush and no match; complete when done says
 * so, which is the transfer's end event alone.  arm refuses, with nothing
 * armed, a buffer outside RAM.  stop ends the receiver, bounded, so no
 * byte after the line is taken.
 */
bool	smlm_nrf54l15_receive_arm(uint8_t *buffer, size_t length);
bool	smlm_nrf54l15_receive_done(void);
void	smlm_nrf54l15_receive_stop(void);

/*
 * The run format's lines of the run's frame, each false when the line is
 * not well formed or its transmit failed: the acknowledgment of a reset
 * line; the refusal of the runner's line; the begin line, which opens the
 * block, so that every line after it is added to the block's CRC-32; and
 * the end line, which carries that CRC-32 and closes the block (false,
 * with nothing sent, when no block is open, or for a status a result that
 * is not the firmware's own cannot carry).
 */
bool	smlm_nrf54l15_write_ack(uint64_t reset_value);
bool	smlm_nrf54l15_write_refused(smlm_run_refusal_t why);
bool	smlm_nrf54l15_write_begin(uint32_t build, uint64_t execution,
	    uint32_t reset_reasons);
bool	smlm_nrf54l15_write_end(smlm_run_result_t result, uint32_t status);

/*
 * The open block across a re-entry of the reset path.  reenter marks the
 * open block for the next life, as the last step before a test firmware
 * enters the reset path again.  boot, which the reset path calls where it
 * reads the reset reasons, keeps the block open only when it is so marked
 * and reset_reasons is zero, so no reset came between; every other boot
 * closes it, so a block survives no reset and authorizes nothing in a
 * later boot.  open says whether a block is open: one this life opened,
 * or the one a re-entry kept, which the test firmware ends in place of
 * calling run_begin.
 */
void	smlm_nrf54l15_block_boot(uint32_t reset_reasons);
void	smlm_nrf54l15_block_reenter(void);
bool	smlm_nrf54l15_block_open(void);

/*
 * The run's frame, for a test firmware.  run_begin arms the receive of the
 * runner's line, writes the ready line, and waits for that one line.  A
 * reset line is acknowledged with its value and answered by
 * SYSRESETREQ; a start line, in a boot that found no watchdog running,
 * has its execution identifier kept and the block opened, and run_begin
 * returns for the test to run.  Any other line is refused and the boot
 * takes no other: it waits for good.  run_end writes the end line with
 * the test's result, when a block is open, and waits for good.
 */
void	smlm_nrf54l15_run_begin(uint32_t build);
[[noreturn]] void	smlm_nrf54l15_run_end(smlm_run_result_t result,
			    uint32_t status);

/* The end wait: the core sleeps for good; only a reset ends it. */
[[noreturn]] void	smlm_nrf54l15_wait_for_good(void);

/*
 * Drains the transmitter, then SYSRESETREQ, under the constant latency
 * the reset path set.
 */
[[noreturn]] void	smlm_nrf54l15_reset_now(void);

/*
 * Starts watchdog WDT31 with a timeout of ticks of the 32.768 kHz clock,
 * running in sleep and under a debugger's halt; for the test that boots
 * with a watchdog running.  Nothing reloads it.
 */
void	smlm_nrf54l15_watchdog_start(uint32_t ticks);

/*
 * The firmware's own lines of a fault record, written inside the block
 * after the port's record and before the end line; defined by each test
 * firmware.
 */
void	smlm_nrf54l15_fault_lines(void);

/*
 * The exception frame of a fault, as the handler may read it.  present is
 * false when the frame cannot be trusted: on another stack than the main
 * one, not wholly inside the main stack's linked range, or stacked while
 * a fault was recorded.  return_address_at is then meaningless.
 */
typedef struct smlm_nrf54l15_frame {
	bool		present;
	uintptr_t	return_address_at;
} smlm_nrf54l15_frame_t;

/*
 * The check, pure: sp and exc_return as the handler found them, the
 * configurable fault status, and the main stack's range [stack_limit,
 * stack_top).
 */
smlm_nrf54l15_frame_t	smlm_nrf54l15_fault_frame(uintptr_t sp,
			    uint32_t exc_return, uint32_t cfsr,
			    uintptr_t stack_limit, uintptr_t stack_top);

/*
 * The engine's clock: the GRTC's count of microseconds, started by the
 * reset path and never cleared or stopped.
 */
enum {
	SMLM_NRF54L15_TICK_HZ = 1000000,
};

/*
 * The one engine the port serves, on the arenas given: refused with
 * SMLM_ERR_PORT while one is served or while any GRTC channel, GRTC
 * interrupt or NVIC line is enabled or pending.  init serves it in real
 * time, the alarm's interrupt enabled; init_scripted on the port given,
 * with no interrupt.  quiesce disables every GRTC channel and interrupt
 * and every NVIC line, clears what is pending, and only then forgets the
 * engine; the counter keeps counting.
 */
smlm_err	smlm_nrf54l15_init(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg);
smlm_err	smlm_nrf54l15_init_scripted(smlm_engine_t **out,
		    const smlm_arena_t arenas[], size_t count,
		    const smlm_config_t *cfg, const smlm_port_t *port);
void		smlm_nrf54l15_quiesce(void);

/*
 * Posts event to queue of the served engine, from a handler or the thread,
 * masked; false when no engine is served or the ring refused it.
 */
bool		smlm_nrf54l15_post(uint32_t queue, const smlm_event_t *event);

/*
 * The engine's clock, read on the engine thread alone, and its alarm: a
 * time below 2^52 armed, any other disarmed.
 */
uint64_t	smlm_nrf54l15_now(void);
void		smlm_nrf54l15_alarm(uint64_t at);

/* The reset path's one start of the counter. */
void		smlm_nrf54l15_clock_start(void);

/* Whether the alarm's interrupt is pending at the NVIC. */
bool		smlm_nrf54l15_alarm_pending(void);

/*
 * Whether every GRTC channel, GRTC interrupt and compare event is off, and
 * whether every NVIC line is disabled with nothing pending.
 */
bool		smlm_nrf54l15_grtc_quiet(void);
bool		smlm_nrf54l15_lines_quiet(void);

/*
 * The host loop's doorbell, and its idle, which returns at once when the
 * doorbell rang or wake has come and otherwise sleeps until either, or
 * until any interrupt.
 */
void		smlm_nrf54l15_doorbell_ring(void);
void		smlm_nrf54l15_doorbell_clear(void);
void		smlm_nrf54l15_idle_until(uint64_t wake);

/* The handlers the vector table names for the alarm and the wake. */
void		smlm_nrf54l15_alarm_irq(void);
void		smlm_nrf54l15_wake_irq(void);

/* The firmware's code, run by the reset path once the machine is ready. */
[[noreturn]] void	smlm_nrf54l15_main(void);

#endif /* SMLM_NRF54L15_H */
