/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The memory regions' firmware.  The test-target instruction says which
 * region an address is in and what may be done there, and the region's own
 * words say the rest: the registers below 0x2000_0000 are Device memory,
 * writable and never executed, and MRAM is readable, not writable and never
 * executed, in thread mode and at a fault handler's priority.  Then a store
 * to MRAM faults, and an undefined instruction and an overrun of the main
 * stack fault as they do without the regions.
 *
 * The store is made only once the unit has answered that the word is not
 * writable.  Its address is computed as it runs, 2 MB into MRAM, far below
 * the boot table and the Secure Enclave's partition at MRAM's end, and its
 * value is the one just read there.  So a startup that leaves the region
 * out fails on the answer and nothing is stored.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "alif_hp.h"
#include "alif_hp_port.h"
#include "test_support.h"
#include "vectors.h"

/* The test-target instruction's answer. */
#define	TT_REGION	0xffu		/* the region's number */
#define	TT_REGION_VALID	(1u << 16)
#define	TT_READABLE	(1u << 18)
#define	TT_WRITABLE	(1u << 19)
#define	TT_SECURE	(1u << 22)
#define	TT_ANSWER	(TT_REGION_VALID | TT_READABLE | TT_WRITABLE | \
	TT_SECURE)

/*
 * Attribute bytes: Device memory that is neither gathered nor reordered,
 * Device-nGnRE, and Normal write-through memory that allocates on a read.
 */
#define	ATTR_DEVICE	0x04u
#define	ATTR_READ_CACHE	0xaau

#define	MRAM_BASE	0x80000000u
#define	MRAM_LAST_WORD	0x82fffffcu
#define	MRAM_OFFSET	0x00200000u	/* of the word stored to */
#define	MRAM_WORDS	4		/* in the memory's own word */

/* The range's ends, a pin's word and the reset status word. */
static const uint32_t registers[] = {
	0x1a000000u, 0x1a603184u, 0x1a604004u, 0x1afffffcu,
};

static smlm_alif_hp_run_t run;

/* The fault a probe provokes, as the handler found it. */
static volatile struct {
	uint32_t	awaited;
	uint32_t	status;
	uint32_t	address;
	uint32_t	elsewhere;	/* a word the seed's store may write */
} fault;

/* What the unit answers for an address, with the region it names. */
typedef struct {
	uint32_t	target;		/* the test-target answer */
	uint32_t	attributes;	/* the region's attribute byte */
	bool		never_executed;
} answer_t;

/*
 * The handler of the faults a probe awaits: it steps over the instruction,
 * each four bytes long.
 */
[[gnu::used]] static void
fault_taken(uint32_t *frame)
{
	fault.awaited = 0;
	fault.status = SCB->CFSR;
	fault.address = SCB->MMFAR;
	SCB->CFSR = fault.status;
	SCB->HFSR = SCB->HFSR;
	frame[6] += 4;
	__DSB();
}

/*
 * A fault no probe awaits goes to the port's record as the core left it.
 */
static_assert(offsetof(typeof(fault), awaited) == 0,
    "the entry reads the first word of fault");
[[gnu::naked]] static void
fault_entry(void)
{
	__asm__ volatile (
	    "movw r0, #:lower16:fault\n\t"
	    "movt r0, #:upper16:fault\n\t"
	    "ldr r0, [r0]\n\t"
	    "cbz r0, 1f\n\t"
	    "mrs r0, msp\n\t"
	    "b fault_taken\n"
	    "1:\n\t"
	    "b smlm_hard_fault");
}

/*
 * This firmware's table, which the linker places ahead of the port's.  Every
 * fault escalates to HardFault, so that entry alone is the test's.
 */
[[gnu::section(".vectors"), gnu::used]]
static const smlm_alif_hp_vector test_vectors[16] = {
	[0] = (smlm_alif_hp_vector)(uintptr_t)smlm_alif_hp_stack_top,
	[1] = smlm_alif_hp_reset,
	[3] = fault_entry,
	SMLM_ALIF_HP_OTHER_VECTORS,
};

static answer_t
ask(uint32_t address)
{
	answer_t answer = { 0 };
	uint32_t region, attribute;

	__asm__ volatile ("tt %0, %1" : "=r" (answer.target) : "r" (address));
	if ((answer.target & TT_REGION_VALID) == 0)
		return (answer);
	region = answer.target & TT_REGION;
	MPU->RNR = region;
	__DSB();
	attribute = (MPU->RLAR & MPU_RLAR_AttrIndx_Msk) >>
	    MPU_RLAR_AttrIndx_Pos;
	answer.attributes = ((attribute < 4 ? MPU->MAIR0 : MPU->MAIR1) >>
	    8 * (attribute % 4)) & 0xff;
	answer.never_executed = (MPU->RBAR & MPU_RBAR_XN_Msk) != 0;
	return (answer);
}

/* Ends the run as failed unless the address is a register's. */
static void
require_register(uint32_t address)
{
	answer_t answer = ask(address);

	if ((answer.target & TT_ANSWER) != TT_ANSWER ||
	    answer.attributes != ATTR_DEVICE ||
	    !answer.never_executed)
		smlm_alif_hp_test_fail(&run, "not a register region", address);
}

/* Ends the run as failed unless the core may only read the address. */
static void
require_read_only(uint32_t address, const char *what)
{
	answer_t answer = ask(address);

	if ((answer.target & TT_ANSWER) != (TT_ANSWER & ~TT_WRITABLE) ||
	    answer.attributes != ATTR_READ_CACHE || !answer.never_executed)
		smlm_alif_hp_test_fail(&run, what, address);
}

/* The same, asked at the priority a fault handler runs at. */
static void
require_read_only_in_handler(uint32_t address)
{
	uint32_t target;

	__set_FAULTMASK(1);
	__ISB();
	__asm__ volatile ("tt %0, %1" : "=r" (target) : "r" (address));
	__set_FAULTMASK(0);
	__ISB();
	if ((target & (TT_REGION_VALID | TT_WRITABLE)) != TT_REGION_VALID)
		smlm_alif_hp_test_fail(&run, "mram in a handler", target);
}

/* Ends the run as failed unless the probe just made took this fault. */
static void
took(const char *what, uint32_t status)
{
	__DSB();
	__ISB();
	if (fault.awaited != 0)
		smlm_alif_hp_test_fail(&run, "no fault", status);
	if (fault.status != status)
		smlm_alif_hp_test_fail(&run, what, fault.status);
	smlm_alif_hp_test_word(&run, what, fault.status);
}

static void
store_to_mram(void)
{
	static volatile uint32_t offset = MRAM_OFFSET;
	uint32_t address = MRAM_BASE + offset, target = address;
	volatile const uint32_t *word =
	    (volatile const uint32_t *)(uintptr_t)address;
	uint32_t before[MRAM_WORDS];

	for (uint32_t i = 0; i < MRAM_WORDS; i++)
		before[i] = word[i];
	/* Ends the run here, with nothing stored, unless a store faults. */
	require_read_only(address, "mram not read-only");
#ifdef SMLM_ALIF_HP_SEED_STORE_DTCM
	target = (uint32_t)(uintptr_t)&fault.elsewhere;
#endif
	fault.awaited = 1;
	__asm__ volatile ("str.w %0, [%1]" : :
	    "r" (before[0]), "r" (target) : "memory");
	took("mram store", SCB_CFSR_DACCVIOL_Msk | SCB_CFSR_MMARVALID_Msk);
	if (fault.address != address)
		smlm_alif_hp_test_fail(&run, "fault address", fault.address);
	/* The word's neighbors, read past the data cache. */
	SCB_CleanInvalidateDCache();
	for (uint32_t i = 0; i < MRAM_WORDS; i++)
		if (word[i] != before[i])
			smlm_alif_hp_test_fail(&run, "mram changed", word[i]);
}

/* An undefined instruction, and a stack pointer moved below the limit. */
static void
other_faults(void)
{
	uint32_t sp;

	fault.awaited = 1;
	__asm__ volatile ("udf.w #0" : : : "memory");
	took("undefined", SCB_CFSR_UNDEFINSTR_Msk);
	fault.awaited = 1;
	__asm__ volatile (
	    "mov %0, sp\n\tsub.w sp, sp, #8192\n\tmov sp, %0"
	    : "=&r" (sp) : : "memory");
	took("stack limit", SCB_CFSR_STKOF_Msk);
}

void
smlm_alif_hp_firmware(void)
{
	smlm_alif_hp_clock_start(0);
	smlm_alif_hp_run_begin(&run, SMLM_ALIF_HP_BUILD);
	smlm_alif_hp_test_word(&run, "regions",
	    (MPU->TYPE & MPU_TYPE_DREGION_Msk) >> MPU_TYPE_DREGION_Pos);
	for (size_t i = 0; i < sizeof registers / sizeof registers[0]; i++)
		require_register(registers[i]);
	require_read_only(MRAM_BASE, "mram not read-only");
	require_read_only(MRAM_LAST_WORD, "mram not read-only");
	require_read_only_in_handler(MRAM_BASE);
	store_to_mram();
	other_faults();
	smlm_alif_hp_run_end(&run, SMLM_RUN_RESULT_PASSED, 0);
}
