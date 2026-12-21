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

/*
 * What the reset path found and did, for the boot's ready line and its
 * evidence: the reset reasons it read before clearing them, whether a
 * watchdog was running, and whether each crystal started within its
 * bound.
 */
typedef struct smlm_nrf54l15_boot {
	uint32_t	reset_reasons;
	bool		watchdog_running;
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

/* The firmware's code, run by the reset path once the machine is ready. */
[[noreturn]] void	smlm_nrf54l15_main(void);

#endif /* SMLM_NRF54L15_H */
