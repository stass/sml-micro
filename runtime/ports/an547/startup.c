/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * Reset and exception entry of the AN547 firmware.  The core takes its
 * initial stack pointer and the address of every handler from the vector
 * table, and stacks the caller-saved registers itself on exception entry,
 * so every handler is a C function.  Three operations here have no C form
 * and are this file's only assembly: setting the stack limit register,
 * masking interrupts while reset quiets the machine, and the semihosting
 * call that ends a run.
 *
 * Reset brings the core to the environment the runtime assumes before any
 * of the firmware's code runs: the stack limit set, so an overflow faults
 * instead of writing below the stack; every interrupt source the port
 * knows disabled and no engine held (smlm_an547_quiesce()), before any
 * static is reset; the FPU enabled with IEEE 754's
 * modes; the system counter
 * running, the engine's clock (clock.c); initialized data
 * copied and zeroed data cleared, so a warm reset starts as power-on does.
 * The firmware's smlm_an547_main runs next, and its return ends the run
 * with its status.
 *
 * Every fault, and every exception or interrupt the firmware has not
 * enabled, reports what happened on the console and ends the run with
 * SMLM_AN547_EXIT_FAULT: nothing returns into code that faulted.
 */

#include <stddef.h>
#include <stdint.h>

#include "an547.h"

/* The linker script's symbols (an547.ld). */
extern uint32_t smlm_an547_stack_limit[];
extern uint32_t smlm_an547_stack_top[];
extern uint32_t smlm_an547_data_load[];
extern uint32_t smlm_an547_data_start[];
extern uint32_t smlm_an547_data_end[];
extern uint32_t smlm_an547_bss_start[];
extern uint32_t smlm_an547_bss_end[];
extern uint8_t smlm_an547_fast_start[];
extern uint8_t smlm_an547_fast_end[];
extern uint8_t smlm_an547_normal_start[];
extern uint8_t smlm_an547_normal_end[];

/* The handlers the vector table names; each is entered only by the core. */
void	smlm_an547_reset(void);
void	smlm_an547_nmi(void);
void	smlm_an547_hard_fault(void);
void	smlm_an547_mem_manage(void);
void	smlm_an547_bus_fault(void);
void	smlm_an547_usage_fault(void);
void	smlm_an547_secure_fault(void);
void	smlm_an547_unexpected(void);

/*
 * The firmware's device interrupt, unless it defines its own (an547.h):
 * reports itself as unexpected.
 */
[[gnu::weak]] void
smlm_an547_device_irq(void)
{
	smlm_an547_unexpected();
}

typedef void (*smlm_an547_vector)(void);

/*
 * The vector table: the initial stack pointer, the fifteen system
 * exceptions of Armv8-M in their architectural order, then the external
 * interrupts up to the last one the port uses: the alarm (clock.c), the
 * idle's wake (idle.c) and the firmware's device.  Each exception the
 * firmware does not use can come only from a fault or a stray event, and
 * reports itself.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_an547_vector smlm_an547_vectors[16 + SMLM_AN547_IRQS] = {
	[0] = (smlm_an547_vector)(uintptr_t)smlm_an547_stack_top,
	[1] = smlm_an547_reset,
	[2] = smlm_an547_nmi,
	[3] = smlm_an547_hard_fault,
	[4] = smlm_an547_mem_manage,
	[5] = smlm_an547_bus_fault,
	[6] = smlm_an547_usage_fault,
	[7] = smlm_an547_secure_fault,
	[11] = smlm_an547_unexpected,		/* SVCall */
	[12] = smlm_an547_unexpected,		/* DebugMonitor */
	[14] = smlm_an547_unexpected,		/* PendSV */
	[15] = smlm_an547_unexpected,		/* SysTick */
	[16 + 0] = smlm_an547_unexpected,
	[16 + 1] = smlm_an547_unexpected,
	[16 + 2] = smlm_an547_unexpected,
	[16 + SMLM_AN547_IRQ_ALARM] = smlm_an547_alarm_irq,
	[16 + SMLM_AN547_IRQ_WAKE] = smlm_an547_wake_irq,
	[16 + SMLM_AN547_IRQ_DEVICE] = smlm_an547_device_irq,
};

[[noreturn]] void
smlm_an547_exit(int status)
{
	/*
	 * Semihosting's SYS_EXIT_EXTENDED (0x20) with the reason
	 * ADP_Stopped_ApplicationExit (0x20026) and the status, by the
	 * M-profile semihosting trap, BKPT 0xAB.  Without a debugger or an
	 * emulator that serves semihosting the trap is a fault, which this
	 * file reports, and the core halts below.
	 */
	const uint32_t block[2] = { SMLM_AN547_ADP_APPLICATION_EXIT,
	    (uint32_t)status };
	register uint32_t op __asm__("r0") = SMLM_AN547_SYS_EXIT_EXTENDED;
	register const uint32_t *arg __asm__("r1") = block;

	__asm__ volatile ("bkpt 0xab" : "+r"(op) : "r"(arg) : "memory");
	for (;;)
		__builtin_arm_wfi();
}

void
smlm_an547_reset(void)
{
	/*
	 * MSPLIM: a push below the limit raises a stack-overflow UsageFault
	 * before it writes (Armv8-M).  First, so it guards everything after.
	 */
	__asm__ volatile ("msr msplim, %0" : : "r"(smlm_an547_stack_limit));

	/*
	 * Quiet before any static is reset: a warm reset can leave devices
	 * running and lines
	 * enabled, whose handlers would read statics being rewritten.  Masked
	 * until then; the mask is lifted after, as power-on leaves it.
	 */
	__asm__ volatile ("cpsid i" : : : "memory");
	smlm_an547_quiesce();

	smlm_an547_uart_init();
	smlm_an547_fpu_enable();
	smlm_an547_clock_start();

	for (uint32_t *from = smlm_an547_data_load, *to = smlm_an547_data_start;
	    to < smlm_an547_data_end; )
		*to++ = *from++;
	/* Code may be among what was copied. */
	__asm__ volatile ("dsb\n\tisb" : : : "memory");
	for (uint32_t *to = smlm_an547_bss_start; to < smlm_an547_bss_end; )
		*to++ = 0;

	__asm__ volatile ("cpsie i" : : : "memory");
	smlm_an547_exit(smlm_an547_main());
}

smlm_an547_arena_t
smlm_an547_arenas(void)
{
	return (smlm_an547_arena_t){
		.fast = smlm_an547_fast_start,
		.fast_bytes = (size_t)(smlm_an547_fast_end -
		    smlm_an547_fast_start),
		.normal = smlm_an547_normal_start,
		.normal_bytes = (size_t)(smlm_an547_normal_end -
		    smlm_an547_normal_start),
	};
}

[[noreturn]] static void
fault(const char *name)
{
	smlm_an547_puts("an547: ");
	smlm_an547_puts(name);
	smlm_an547_puts(" CFSR ");
	smlm_an547_put_hex(smlm_an547_scb->cfsr);
	smlm_an547_puts(" HFSR ");
	smlm_an547_put_hex(smlm_an547_scb->hfsr);
	smlm_an547_puts("\n");
	smlm_an547_exit(SMLM_AN547_EXIT_FAULT);
}

void
smlm_an547_nmi(void)
{
	fault("NMI");
}

void
smlm_an547_hard_fault(void)
{
	fault("HardFault");
}

void
smlm_an547_mem_manage(void)
{
	fault("MemManage");
}

void
smlm_an547_bus_fault(void)
{
	fault("BusFault");
}

void
smlm_an547_usage_fault(void)
{
	fault("UsageFault");
}

void
smlm_an547_secure_fault(void)
{
	fault("SecureFault");
}

void
smlm_an547_unexpected(void)
{
	fault("unexpected exception");
}
