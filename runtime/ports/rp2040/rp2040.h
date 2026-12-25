/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The RP2040 port's interface to its firmware: startup (startup.c) and what
 * a test firmware calls.  The port holds the board's one recovery rule for
 * test firmware: a reset by the watchdog that this firmware armed enters the
 * boot ROM's USB loader (BOOTSEL), where picotool drives the board.
 *
 * A firmware defines smlm_rp2040_main.  Startup runs it after the clocks,
 * the guard below the stack and the timer are set up; while it runs it must
 * call smlm_rp2040_feed at least once per watchdog period.  When it returns,
 * the port goes on feeding until the run deadline, then stops, and the
 * watchdog's reset brings the board to BOOTSEL.
 */

#ifndef SMLM_RP2040_H
#define SMLM_RP2040_H

#include <stddef.h>
#include <stdint.h>

#include "smlm_run.h"
#include "smlmicro.h"

/*
 * The run deadline in microseconds of the timer, which counts from zero at
 * startup: past it the feed does nothing.  Each firmware defines it, fixed
 * when it is built; SMLM_NEVER is none, for a firmware that is no test.
 */
extern const uint64_t smlm_rp2040_run_deadline_us;

/*
 * The witness: a record in the last 4 KB bank but one of SRAM, which no
 * reset clears and the boot ROM's USB loader leaves alone (it uses the bank
 * above it and the USB controller's memory).  The host clears it through
 * picotool before a run and reads it back from BOOTSEL after: it is the
 * observation a test firmware leaves where it has no console.  Startup
 * writes the bootsel fields when the watchdog rule sends the board to
 * BOOTSEL, and at each start that reaches phase 3 the start count, the
 * reason register and the watchdog's count as phase 3 began, out of the
 * longest timeout that phase 1 loaded (the counter falls by two per tick,
 * erratum RP2040-E1); the firmware writes the rest.
 */
typedef struct {
	uint32_t magic;		/* SMLM_RP2040_WITNESS_MAGIC once written */
	uint32_t boots;		/* starts of the firmware since the clear */
	uint32_t reason;	/* the watchdog's reason register at the last start */
	uint32_t progress;	/* the firmware's last progress mark */
	uint32_t progress_us;	/* the timer when it was written */
	uint32_t bootsel_magic;	/* SMLM_RP2040_WITNESS_BOOTSEL when sent there */
	uint32_t bootsel_reason; /* the reason register that the rule read */
	uint32_t value;		/* a firmware's own result, such as a probe's */
	uint32_t early_left;	/* the watchdog's count when phase 3 began */
	uint32_t detail;	/* a second word of the firmware's result */
} smlm_rp2040_witness_t;

#define SMLM_RP2040_WITNESS_MAGIC	0x534d5701u	/* "SMW", 1 */
#define SMLM_RP2040_WITNESS_BOOTSEL	0x534d5742u	/* "SMWB" */

/* The witness, which startup defines and the linker script places. */
extern volatile smlm_rp2040_witness_t smlm_rp2040_witness;

/* The firmware's code, run by startup in thread mode. */
void	smlm_rp2040_main(void);

/*
 * PendSV's handler: a stray exception, which forces the watchdog's reset,
 * unless the firmware defines it to run code in a handler.
 */
void	smlm_rp2040_pendsv(void);

/*
 * Forces the watchdog's reset at once, from any context: the end of a fault,
 * and of a request for BOOTSEL, which the next start enters.
 */
[[noreturn]] void	smlm_rp2040_force_reset(void);

/*
 * The USB controller's handler (console.c); a stray interrupt, which forces
 * the watchdog's reset, in a firmware with no console.
 */
void	smlm_rp2040_usb(void);

/*
 * The handlers of the timer's alarms that a firmware may have: the engine's
 * (clock.c) and a test device's; a stray interrupt in one that has none.
 */
void	smlm_rp2040_alarm_irq(void);
void	smlm_rp2040_device_irq(void);

/*
 * The ends of the frames of the color LEDs' generators (color_led.c); a stray
 * interrupt in a firmware with none.
 */
void	smlm_rp2040_generator_0(void);
void	smlm_rp2040_generator_1(void);

/* The priority of an interrupt that may wait: USB's, a frame's end, an input's. */
#define SMLM_RP2040_LOWEST_PRIORITY	0xc0u

/* The priority of one line, whose register word it shares with three others. */
void	smlm_rp2040_set_priority(uint32_t irq, uint32_t priority);

/* The PWM block's interrupt, the wrap of a slice, its handler's name. */
void	smlm_rp2040_pwm_irq(void);

/* The GPIO bank's interrupt, a level that an input pin was asked for (input.c). */
void	smlm_rp2040_input_irq(void);

/* The registers that enable that interrupt for the first processor. */
#define SMLM_RP2040_INPUT_REGISTERS	4

/* The timer's microseconds since reset, read race-free from its raw halves. */
uint64_t	smlm_rp2040_now_us(void);

/* Reloads the watchdog unless the run deadline has passed. */
void	smlm_rp2040_feed(void);

/* Records a progress mark in the witness, with the timer's reading. */
void	smlm_rp2040_progress(uint32_t mark);

/*
 * The engine on the board (clock.c).  Its clock is the timer's count and its
 * alarm the timer's first; its one arena is all the SRAM the firmware's
 * stack, code and data leave.  init makes an engine of this configuration on
 * a quiet machine and refuses with SMLM_ERR_PORT when an alarm or a line
 * other than the console's is on, or an engine has not been given up;
 * init_scripted does so in the caller's arenas and on its port, with the board's alarm off.
 * quiesce turns off every alarm and every line but the console's and those of
 * the color LEDs' generators, and gives the engine up; quiet tells whether no
 * alarm and no line but the console's is on.  A generator's line turns itself
 * off once its frame is out, so the machine is quiet no sooner.  post is for
 * handlers and the thread, and false with no engine or a full queue.  alarm is
 * the engine's: at has the alarm request the stop at that time, at once for one
 * that has passed.
 */
#define SMLM_RP2040_TICK_HZ	1000000u
smlm_err	smlm_rp2040_init(smlm_engine_t **out, const smlm_config_t *cfg);
smlm_err	smlm_rp2040_init_scripted(smlm_engine_t **out,
	    const smlm_arena_t arenas[], size_t count, const smlm_config_t *cfg,
	    const smlm_port_t *port);
void	smlm_rp2040_quiesce(void);
bool	smlm_rp2040_quiet(void);
smlm_arena_t	smlm_rp2040_arena(void);
bool	smlm_rp2040_post(uint32_t queue, const smlm_event_t *event);
void	smlm_rp2040_alarm(uint64_t at);

/*
 * For a test of the shared words' exchange alone, whose build calls it between
 * the exchange's load and its store.
 */
void	smlm_rp2040_in_exchange(void);

/*
 * The host loop's doorbell and idle (idle.c).  The loop clears the doorbell
 * before each run of the engine; whoever gives it work rings.  The idle feeds
 * the watchdog and returns at wake, at any interrupt, at once when the
 * doorbell is rung, and in any case in time for the next feed.
 */
void	smlm_rp2040_doorbell_ring(void);
void	smlm_rp2040_doorbell_clear(void);
void	smlm_rp2040_idle_until(uint64_t wake);

/*
 * The console (console.c), called from thread mode alone.  init brings the
 * USB device up; opened says whether a program on the host has the console
 * open.  write waits for room, feeding the watchdog, so a host that stops
 * reading ends the run at its deadline; while no program has the console
 * open, the newest bytes are kept and older ones dropped.  offer never waits:
 * it returns how many of the bytes there was room for, none once the console is
 * no longer open for the opening given.  opening is the number of
 * the opening, from 1 on, or 0 while no program has the console open.  read takes the
 * oldest bytes from the host once a runner's line's length has arrived, and
 * returns false until then; discard drops what has arrived.
 */
void	smlm_rp2040_console_init(void);
bool	smlm_rp2040_console_opened(void);
uint32_t	smlm_rp2040_console_opening(void);
size_t	smlm_rp2040_console_offer(uint32_t opening, const char *bytes,
	    size_t length);
void	smlm_rp2040_console_write(const char *bytes, size_t length);
void	smlm_rp2040_console_discard(void);
bool	smlm_rp2040_console_read(
	    uint8_t line[static SMLM_RUN_RUNNER_LINE_BYTES]);

/*
 * The frame of a run on the console (run.c).  begin writes the ready line
 * each time the host opens the console, until the runner's start line has
 * arrived, and opens the result block; a line that is no start line is
 * refused and the firmware does no work: it waits, answering picotool, until
 * the run deadline.  out writes one line of the block, trace one record of a
 * trace as such a line, and end the block's last line, with its checksum.  A line the run format cannot carry is a fault of
 * the firmware: the board is reset into BOOTSEL and the run has no result.
 */
void	smlm_rp2040_run_begin(uint32_t build);
void	smlm_rp2040_run_out(const char *message);
void	smlm_rp2040_run_trace(const uint8_t *record, size_t count);
void	smlm_rp2040_run_end(smlm_run_result_t result, uint32_t status);

#endif
