/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Reset and exception entry of the RP2040 firmware.  The boot ROM runs the
 * stage 2 from flash, which sets up execute-in-place and enters reset
 * through the vector table at the start of the firmware's image.  Startup
 * runs in three phases, each using only what exists when it runs:
 *
 * 1. From flash, with the stack and no static storage but one store into
 *    the witness (rp2040.h): the watchdog rule.
 *    The reason register and scratch register 4 are read, the mark written
 *    there, the watchdog armed with its longest timeout and a reset that
 *    leaves both oscillators running, and the crystal started.  A watchdog
 *    reset that found the mark enters BOOTSEL through the boot ROM; the
 *    crystal runs first because the ROM's reboot waits on it unbounded with
 *    the watchdog disarmed.  Every reboot path of the boot ROM, PICOBOOT
 *    and pico-sdk writes scratch register 4, and a RUN-pin or power reset
 *    clears it, so the mark survives only a reset that no reboot set up: a
 *    hang, a lockup or a fault after the arming.
 * 2. Still from flash: the firmware's code and initialized data copied to
 *    SRAM and its zero-initialized data cleared.
 * 3. Over the copied data, the first phase that calls pico-sdk or reads static
 *    storage: the PLLs and clock switches to 125 MHz, the watchdog's tick
 *    moved to 1 us from the crystal, the timer reset, the priorities of its
 *    alarms, and the MPU's guard below the stack.
 *
 * The main stack takes the lowest addresses of SRAM and grows down toward
 * its start; the MPU makes the 16 MB below SRAM inaccessible to every
 * access, HardFault's included, so the first push past the stack faults
 * before it writes.  Every fault enters HardFault, which forces a watchdog
 * reset and touches nothing else; a fault whose entry cannot push its frame
 * locks the core up, which the watchdog ends.  Either way the mark is in
 * place and the next start enters BOOTSEL.
 */

#include <stddef.h>
#include <stdint.h>

#include "hardware/clocks.h"
#include "hardware/pll.h"
#include "hardware/regs/intctrl.h"
#include "hardware/resets.h"
#include "hardware/structs/mpu.h"
#include "hardware/structs/nvic.h"
#include "hardware/structs/psm.h"
#include "hardware/structs/timer.h"
#include "hardware/structs/watchdog.h"
#include "hardware/structs/xosc.h"

#include "rp2040.h"
#include "timer.h"

/*
 * The mark in scratch register 4.  No reboot path writes it: they write
 * zero or the boot ROM's watchdog-boot magic number there.
 */
#define MARK	0x534d4c4du	/* "SMLM" */

/* Code that runs before the copy, phases 1 and 2, and the HardFault handler. */
#define BOOT	gnu::section(".boot"), gnu::noinline

/*
 * The boot ROM's function table: the halfword pointers at its fixed
 * addresses 0x14 (the table) and 0x18 (its lookup function), and the
 * two-letter code of reset_usb_boot, the reboot into BOOTSEL.
 */
#define ROM_FUNC_TABLE		((const uint16_t *)0x14)
#define ROM_TABLE_LOOKUP	((const uint16_t *)0x18)
#define ROM_RESET_USB_BOOT	((uint32_t)'U' | (uint32_t)'B' << 8)

/* The longest timeout: the counter's whole width. */
#define WATCHDOG_LONGEST	WATCHDOG_LOAD_BITS

/*
 * The tick divides clk_ref by this count: 1 us from the 12 MHz crystal.
 * Until phase 3 moves clk_ref to the crystal it divides the ring
 * oscillator, whose rate no datasheet figure states.
 */
#define TICK_CYCLES	(XOSC_HZ / 1000000u)

/* clk_rtc: 46875 Hz, pico-sdk's default. */
#define RTC_HZ		46875u

/* Armv6-M's MPU region attributes: execute never; access bits 0, none. */
#define MPU_RASR_XN	(1u << 28)

/*
 * What phase 3 takes into reset and out again: the timer; the user GPIOs and
 * their pads, which leaves each an input with the pad's own pull-down; the PWM
 * block and the converter, which run nothing then; and the DMA and the
 * programmable I/O block of the color LEDs' generators.
 */
#define PERIPHERALS	(RESETS_RESET_TIMER_BITS |			\
	RESETS_RESET_DMA_BITS | RESETS_RESET_PIO0_BITS |		\
	RESETS_RESET_IO_BANK0_BITS | RESETS_RESET_PADS_BANK0_BITS |	\
	RESETS_RESET_PWM_BITS | RESETS_RESET_ADC_BITS)

/* The linker script's symbols (rp2040.ld). */
extern uint32_t smlm_rp2040_stack_top[];
extern uint32_t smlm_rp2040_sram_load[];
extern uint32_t smlm_rp2040_sram_start[];
extern uint32_t smlm_rp2040_sram_end[];
extern uint32_t smlm_rp2040_bss_start[];
extern uint32_t smlm_rp2040_bss_end[];

void	smlm_rp2040_reset(void);
[[noreturn, gnu::noinline]] static void	phase_three(uint32_t reason);

typedef void (*vector_t)(void);

/*
 * The witness, in the bank the linker script gives it.  No start clears it:
 * it is no part of the zero-initialized data.
 */
[[gnu::section(".witness")]] volatile smlm_rp2040_witness_t
    smlm_rp2040_witness;

/*
 * The vector table, at the image's start in flash, where the stage 2 points
 * VTOR: the initial stack pointer, reset, and HardFault for every fault and
 * every exception or interrupt nothing enabled.  PendSV is the firmware's,
 * for tests that run code in a handler; the timer's first and third alarms are
 * the engine's and a test device's, the PWM block's interrupt the PWM outputs',
 * the USB controller's the console's, the first programmable I/O block's two the
 * ends of the color LEDs' frames, and the GPIO bank's the input pins' (all weak
 * below).  The second alarm ends the idle's sleep, where its handler never runs.
 */
#define FAULT	smlm_rp2040_force_reset
[[gnu::section(".vectors"), gnu::used]]
static const vector_t smlm_rp2040_vectors[16 + 32] = {
	(vector_t)(uintptr_t)smlm_rp2040_stack_top,
	smlm_rp2040_reset,
	FAULT, FAULT, FAULT, FAULT, FAULT, FAULT,		/* 2 to 7 */
	FAULT, FAULT, FAULT, FAULT, FAULT, FAULT,		/* 8 to 13 */
	smlm_rp2040_pendsv, FAULT,				/* 14, 15 */
	smlm_rp2040_alarm_irq, FAULT, smlm_rp2040_device_irq,	/* IRQ 0 to 2 */
	FAULT, smlm_rp2040_pwm_irq, smlm_rp2040_usb,		/* 3 to 5 */
	FAULT, smlm_rp2040_generator_0,				/* 6, 7 */
	smlm_rp2040_generator_1,				/* 8 */
	FAULT, FAULT, FAULT, FAULT,				/* 9 to 12 */
	smlm_rp2040_input_irq, FAULT, FAULT,			/* 13 to 15 */
	FAULT, FAULT, FAULT, FAULT, FAULT, FAULT, FAULT, FAULT,	/* 16 to 23 */
	FAULT, FAULT, FAULT, FAULT, FAULT, FAULT, FAULT, FAULT,	/* 24 to 31 */
};
#undef FAULT
static_assert(TIMER_IRQ_0 + SMLM_RP2040_ALARM_ENGINE == 0 &&
    TIMER_IRQ_0 + SMLM_RP2040_ALARM_DEVICE == 2 && PWM_IRQ_WRAP == 4 &&
    USBCTRL_IRQ == 5 && PIO0_IRQ_0 == 7 && PIO0_IRQ_1 == 8 &&
    IO_IRQ_BANK0 == 13,
    "the handlers' places in the table");

/*
 * Phase 1's call into the boot ROM's reboot into BOOTSEL: both of its
 * interfaces enabled, no activity LED.  The ROM reboots through the
 * watchdog and writes scratch register 4, so the mark is gone before
 * BOOTSEL runs.
 */
[[BOOT, noreturn]] static void
enter_bootsel(void)
{
	typedef void *(*lookup_t)(const uint16_t *table, uint32_t code);
	typedef void (*reset_usb_boot_t)(uint32_t pins, uint32_t disable);
	lookup_t lookup = (lookup_t)(uintptr_t)*ROM_TABLE_LOOKUP;
	const uint16_t *table = (const uint16_t *)(uintptr_t)*ROM_FUNC_TABLE;
	reset_usb_boot_t reset_usb_boot =
	    (reset_usb_boot_t)lookup(table, ROM_RESET_USB_BOOT);

	reset_usb_boot(0, 0);
	for (;;)
		;
}

/*
 * Starts the crystal with the board's longer start-up delay, or keeps it
 * running when a watchdog reset left it so, and waits until it is stable:
 * the armed watchdog bounds the wait.
 */
[[BOOT]] static void
start_crystal(void)
{
	/*
	 * An ENABLE field of zero is no valid code, which leaves a running
	 * crystal enabled: this write only sets the range.
	 */
	xosc_hw->ctrl = XOSC_CTRL_FREQ_RANGE_VALUE_1_15MHZ;
	xosc_hw->startup = (XOSC_HZ / 1000u + 128u) / 256u *
	    PICO_XOSC_STARTUP_DELAY_MULTIPLIER;
	xosc_hw->ctrl = XOSC_CTRL_FREQ_RANGE_VALUE_1_15MHZ |
	    XOSC_CTRL_ENABLE_VALUE_ENABLE << XOSC_CTRL_ENABLE_LSB;
	while ((xosc_hw->status & XOSC_STATUS_STABLE_BITS) == 0)
		;
}

#ifdef SMLM_RP2040_SEED_RESET_IN_SRAM
/* The seed: reset linked with the code that phase 2 has not copied yet. */
[[noreturn]] void
#else
[[BOOT, noreturn]] void
#endif
smlm_rp2040_reset(void)
{
	/* Phase 1: the watchdog rule, before anything that could hang. */
	uint32_t reason = watchdog_hw->reason;
	bool marked = watchdog_hw->scratch[4] == MARK;
	const uint32_t *from = smlm_rp2040_sram_load;

	watchdog_hw->ctrl = 0;
	psm_hw->wdsel = PSM_WDSEL_BITS &
	    ~(PSM_WDSEL_ROSC_BITS | PSM_WDSEL_XOSC_BITS);
	watchdog_hw->scratch[4] = MARK;
	watchdog_hw->tick = WATCHDOG_TICK_ENABLE_BITS | TICK_CYCLES;
	watchdog_hw->load = WATCHDOG_LONGEST;
	watchdog_hw->ctrl = WATCHDOG_CTRL_ENABLE_BITS;
#ifdef SMLM_RP2040_SEED_BOOT_CALL
	/* The seed: a call from phase 1 into code that is not in SRAM yet. */
	(void)clock_get_hz(clk_sys);
#endif
#ifdef SMLM_RP2040_SEED_EARLY_HANG
	/*
	 * The seed: on a start the mark did not send to BOOTSEL, a hang
	 * before the crystal's start would have finished.
	 */
	if (!(reason != 0 && marked))
		for (;;)
			;
#endif
	start_crystal();
	if (reason != 0 && marked) {
		smlm_rp2040_witness.bootsel_reason = reason;
		smlm_rp2040_witness.bootsel_magic = SMLM_RP2040_WITNESS_BOOTSEL;
		enter_bootsel();
	}

	/*
	 * A reset of the core alone left the DMA at its work, which would read
	 * and write what follows; it leaves reset in phase 3.
	 */
	hw_set_bits(&resets_hw->reset, RESETS_RESET_DMA_BITS);

	/*
	 * Phase 2: code and initialized data to SRAM, zero-initialized data
	 * cleared.  The stores are volatile so that the compiler makes no call
	 * of a memory function, whose code is not in SRAM yet.
	 */
	for (volatile uint32_t *to = smlm_rp2040_sram_start;
	    to < smlm_rp2040_sram_end; )
		*to++ = *from++;
	for (volatile uint32_t *to = smlm_rp2040_bss_start;
	    to < smlm_rp2040_bss_end; )
		*to++ = 0;
	phase_three(reason);
}

/*
 * Forces the watchdog's reset at once and touches nothing else: the mark
 * stays, so the next start enters BOOTSEL.  In flash, so that it serves a
 * fault in phase 1 too.
 */
[[BOOT, noreturn]] void
smlm_rp2040_force_reset(void)
{
	hw_set_bits(&watchdog_hw->ctrl, WATCHDOG_CTRL_TRIGGER_BITS);
	for (;;)
		;
}

/* PendSV, unless the firmware runs something there: a stray exception. */
[[gnu::weak]] void
smlm_rp2040_pendsv(void)
{
	smlm_rp2040_force_reset();
}

/* The USB controller's interrupt in a firmware with no console. */
[[gnu::weak]] void
smlm_rp2040_usb(void)
{
	smlm_rp2040_force_reset();
}

/* The wrap of a PWM slice in a firmware with no PWM output. */
[[gnu::weak]] void
smlm_rp2040_pwm_irq(void)
{
	smlm_rp2040_force_reset();
}

/* A level that an input pin was asked for, in a firmware with no input. */
[[gnu::weak]] void
smlm_rp2040_input_irq(void)
{
	smlm_rp2040_force_reset();
}

/* The engine's alarm in a firmware with no engine. */
[[gnu::weak]] void
smlm_rp2040_alarm_irq(void)
{
	smlm_rp2040_force_reset();
}

/* The ends of the color LEDs' frames in a firmware with no generator. */
[[gnu::weak]] void
smlm_rp2040_generator_0(void)
{
	smlm_rp2040_force_reset();
}

[[gnu::weak]] void
smlm_rp2040_generator_1(void)
{
	smlm_rp2040_force_reset();
}

/* The third alarm in a firmware with no test device. */
[[gnu::weak]] void
smlm_rp2040_device_irq(void)
{
	smlm_rp2040_force_reset();
}

/*
 * The clocks of pico-sdk's default: clk_ref from the 12 MHz crystal, the
 * system PLL at 1500 MHz divided by six and two for clk_sys at 125 MHz,
 * the USB PLL at 48 MHz for clk_usb and clk_adc, clk_rtc divided down from
 * it, and clk_peri from clk_sys.  The glitchless clocks go back to their
 * reset sources first, since the PLLs they may run from are reset next.  Every
 * clock goes on while the cores sleep: the timer and the watchdog end a sleep.
 */
static void
start_clocks(void)
{
	clocks_hw->resus.ctrl = 0;
	hw_clear_bits(&clocks_hw->clk[clk_sys].ctrl,
	    CLOCKS_CLK_SYS_CTRL_SRC_BITS);
	while (clocks_hw->clk[clk_sys].selected != 1)
		;
	hw_clear_bits(&clocks_hw->clk[clk_ref].ctrl,
	    CLOCKS_CLK_REF_CTRL_SRC_BITS);
	while (clocks_hw->clk[clk_ref].selected != 1)
		;
	pll_init(pll_sys, PLL_SYS_REFDIV, PLL_SYS_VCO_FREQ_HZ,
	    PLL_SYS_POSTDIV1, PLL_SYS_POSTDIV2);
	pll_init(pll_usb, PLL_USB_REFDIV, PLL_USB_VCO_FREQ_HZ,
	    PLL_USB_POSTDIV1, PLL_USB_POSTDIV2);
	clock_configure_undivided(clk_ref,
	    CLOCKS_CLK_REF_CTRL_SRC_VALUE_XOSC_CLKSRC, 0, XOSC_HZ);
	clock_configure_undivided(clk_sys,
	    CLOCKS_CLK_SYS_CTRL_SRC_VALUE_CLKSRC_CLK_SYS_AUX,
	    CLOCKS_CLK_SYS_CTRL_AUXSRC_VALUE_CLKSRC_PLL_SYS, SYS_CLK_HZ);
	clock_configure_undivided(clk_usb, 0,
	    CLOCKS_CLK_USB_CTRL_AUXSRC_VALUE_CLKSRC_PLL_USB, USB_CLK_HZ);
	clock_configure_undivided(clk_adc, 0,
	    CLOCKS_CLK_ADC_CTRL_AUXSRC_VALUE_CLKSRC_PLL_USB, USB_CLK_HZ);
	clock_configure_int_divider(clk_rtc, 0,
	    CLOCKS_CLK_RTC_CTRL_AUXSRC_VALUE_CLKSRC_PLL_USB, USB_CLK_HZ,
	    USB_CLK_HZ / RTC_HZ);
	clock_configure_undivided(clk_peri, 0,
	    CLOCKS_CLK_PERI_CTRL_AUXSRC_VALUE_CLK_SYS, SYS_CLK_HZ);
	clocks_hw->sleep_en0 = CLOCKS_SLEEP_EN0_BITS;
	clocks_hw->sleep_en1 = CLOCKS_SLEEP_EN1_BITS;
}

/*
 * The guard: region 0 makes the 16 MB below SRAM inaccessible, with
 * HFNMIENA so that it holds while HardFault runs, and the default memory
 * map behind every other address.
 */
static void
start_guard(void)
{
	mpu_hw->ctrl = 0;
	mpu_hw->rnr = 0;
	mpu_hw->rbar = SRAM_BASE - (1u << 24);
	mpu_hw->rasr = MPU_RASR_XN | (24u - 1u) << M0PLUS_MPU_RASR_SIZE_LSB |
	    M0PLUS_MPU_RASR_ENABLE_BITS;
#ifdef SMLM_RP2040_SEED_GUARD_OFF
	/* The seed: the region set up, the MPU left disabled. */
	mpu_hw->ctrl = M0PLUS_MPU_CTRL_PRIVDEFENA_BITS |
	    M0PLUS_MPU_CTRL_HFNMIENA_BITS;
#else
	mpu_hw->ctrl = M0PLUS_MPU_CTRL_PRIVDEFENA_BITS |
	    M0PLUS_MPU_CTRL_HFNMIENA_BITS | M0PLUS_MPU_CTRL_ENABLE_BITS;
#endif
	__asm__ volatile ("dsb\n\tisb" : : : "memory");
}

/*
 * Counts this start in the witness, which the host cleared before the run,
 * with the watchdog's count that phases 1 and 2 left.
 */
static void
witness_start(uint32_t reason, uint32_t early_left)
{
	if (smlm_rp2040_witness.magic != SMLM_RP2040_WITNESS_MAGIC) {
		smlm_rp2040_witness.boots = 0;
		smlm_rp2040_witness.progress = 0;
		smlm_rp2040_witness.progress_us = 0;
		smlm_rp2040_witness.value = 0;
		smlm_rp2040_witness.detail = 0;
		smlm_rp2040_witness.magic = SMLM_RP2040_WITNESS_MAGIC;
	}
	smlm_rp2040_witness.boots++;
	smlm_rp2040_witness.reason = reason;
	smlm_rp2040_witness.early_left = early_left;
}

void
smlm_rp2040_set_priority(uint32_t irq, uint32_t priority)
{
	const uint32_t shift = 8u * (irq % 4u);

	nvic_hw->ipr[irq / 4u] =
	    (nvic_hw->ipr[irq / 4u] & ~(0xffu << shift)) | priority << shift;
}

/* Phase 3, after the copy: all that calls pico-sdk or reads statics. */
[[noreturn, gnu::noinline]] static void
phase_three(uint32_t reason)
{
	uint32_t early_left = watchdog_hw->ctrl & WATCHDOG_CTRL_TIME_BITS;

	start_clocks();
	watchdog_hw->tick = WATCHDOG_TICK_ENABLE_BITS | TICK_CYCLES;
	watchdog_hw->load = WATCHDOG_LONGEST;
	reset_block(PERIPHERALS);
	unreset_block_wait(PERIPHERALS);
	nvic_hw->ipr[TIMER_IRQ_0 / 4u] = SMLM_RP2040_ALARM_PRIORITIES;
	smlm_rp2040_set_priority(PWM_IRQ_WRAP, SMLM_RP2040_PWM_PRIORITY);
	smlm_rp2040_set_priority(PIO0_IRQ_0, SMLM_RP2040_LOWEST_PRIORITY);
	smlm_rp2040_set_priority(PIO0_IRQ_1, SMLM_RP2040_LOWEST_PRIORITY);
	smlm_rp2040_set_priority(IO_IRQ_BANK0, SMLM_RP2040_LOWEST_PRIORITY);
	start_guard();
	witness_start(reason, early_left);

	smlm_rp2040_main();
	for (;;)
		smlm_rp2040_feed();
}

uint64_t
smlm_rp2040_now_us(void)
{
	uint32_t high, low;

	do {
		high = timer_hw->timerawh;
		low = timer_hw->timerawl;
	} while (high != timer_hw->timerawh);
	return (uint64_t)high << 32 | low;
}

void
smlm_rp2040_feed(void)
{
	if (smlm_rp2040_now_us() < smlm_rp2040_run_deadline_us)
		watchdog_hw->load = WATCHDOG_LONGEST;
}

void
smlm_rp2040_progress(uint32_t mark)
{
	smlm_rp2040_witness.progress = mark;
	smlm_rp2040_witness.progress_us = (uint32_t)smlm_rp2040_now_us();
}
