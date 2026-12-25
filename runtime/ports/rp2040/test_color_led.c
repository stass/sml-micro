/*
 * Copyright (c) 2026 Stanislav Sedov <stas@deglitch.com>
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

/*
 * The signal of the board's own color LED, read back from its pad (port_test.h).
 * A state machine of the second programmable I/O block samples the pad at each
 * cycle of the processor, 8 ns apart, and a DMA channel keeps the samples.
 * Every pulse is held to the LEDs' tolerance, the line's rest between two frames
 * to the latch time, and each frame to the color that was set: first with the
 * driver alone; then under a program that shows as fast as it can beside a
 * process that never waits, with the console at work; then with the engine given
 * up while a frame is out; and last a turn of the rainbow, each of its colors in
 * its place.
 */

#include <string.h>

#include "hardware/clocks.h"
#include "hardware/regs/dreq.h"
#include "hardware/regs/intctrl.h"
#include "hardware/resets.h"
#include "hardware/structs/dma.h"
#include "hardware/structs/nvic.h"
#include "hardware/structs/pio.h"
#include "hardware/structs/systick.h"
#include "hardware/sync.h"

#include "generator.h"
#include "port_test.h"
#include "rp2040.h"
#include "start.h"

enum {
	SAMPLE_NS = 1000 / (SYS_CLK_HZ / 1000000),
	WORDS = 2048,		/* half a millisecond, a frame and its rest */
	FEW_WORDS = 160,	/* a frame alone, read well within a tick */
	SAMPLER = 0,		/* the state machine */
	CHANNEL = 2,		/* past the generators' */
	GAP_NS = 5000,		/* a low time that is no bit's */
	PIXELS = 3,		/* of the test's own strip */
	SUM = 85,		/* of the parts of each color of the program */
	CAPTURES = 200,
	RESETS = 50,
	CALLS = 100,
	TURN_US = 256 * 20000,	/* of the rainbow */
	LINE = 1 << PIO0_IRQ_0,
};

/*
 * What captures of frames of some pixels of some bits found, in nanoseconds: the
 * least and the most of each pulse.
 */
typedef enum { ZERO_HIGH, ZERO_LOW, ONE_HIGH, ONE_LOW, PULSES } pulse_t;
typedef struct {
	uint32_t	pixels;
	uint32_t	bits;
	uint32_t	least[PULSES];
	uint32_t	most[PULSES];
	uint32_t	rest;		/* the least low time between frames */
	uint32_t	frames;		/* the whole ones */
	uint32_t	broken;		/* of another count of bits */
	uint32_t	last[PIXELS];	/* the pixels of the last whole one */
	uint32_t	unlike;		/* whose parts do not add up to SUM */
} seen_t;

static uint32_t samples[WORDS];

static const unsigned char racing[] = {
#embed "racing.img"
};
static const unsigned char rainbow[] = {
#embed "rainbow.img"
};

/* The state of the board's color LED. */
static void *led;

static bool
find_led(void)
{
	for (uint32_t i = 0; i < smlm_board.device_count && led == NULL; i++)
		if (smlm_board.devices[i].configure == smlm_color_led_configure)
			led = smlm_board.devices[i].state;
	return (led != NULL);
}

static uint32_t
pad(void)
{
	return (((const smlm_color_led_strip_t *)led)->pin);
}

/* ---- the sampler ---- */

/* Words of samples, from the next time the line is high or from now. */
static void
sample(bool from_high, uint32_t words)
{
	enum { WAIT_HIGH = 0x20a0, IN_PIN = 0x4001, FIRST = 1 };
	pio_sm_hw_t *const sm = &pio1_hw->sm[SAMPLER];
	dma_channel_hw_t *const channel = &dma_hw->ch[CHANNEL];

	unreset_block_wait(RESETS_RESET_PIO1_BITS);
	hw_clear_bits(&pio1_hw->ctrl, 1u << SAMPLER);
	pio1_hw->instr_mem[0] = WAIT_HIGH;
	pio1_hw->instr_mem[FIRST] = IN_PIN;
	sm->clkdiv = 1u << PIO_SM0_CLKDIV_INT_LSB;
	sm->execctrl = FIRST << PIO_SM0_EXECCTRL_WRAP_TOP_LSB |
	    FIRST << PIO_SM0_EXECCTRL_WRAP_BOTTOM_LSB;
	/* Both joins off empty the queue; the first sample ends lowest. */
	sm->shiftctrl = 0;
	sm->shiftctrl = PIO_SM0_SHIFTCTRL_FJOIN_RX_BITS |
	    PIO_SM0_SHIFTCTRL_IN_SHIFTDIR_BITS | PIO_SM0_SHIFTCTRL_AUTOPUSH_BITS;
	sm->pinctrl = pad() << PIO_SM0_PINCTRL_IN_BASE_LSB;
	hw_set_bits(&pio1_hw->ctrl, 1u << (PIO_CTRL_SM_RESTART_LSB + SAMPLER));
	sm->instr = from_high ? 0 : FIRST;
	channel->read_addr = (uint32_t)(uintptr_t)&pio1_hw->rxf[SAMPLER];
	channel->write_addr = (uint32_t)(uintptr_t)samples;
	channel->transfer_count = words;
	channel->ctrl_trig = DREQ_PIO1_RX0 << DMA_CH0_CTRL_TRIG_TREQ_SEL_LSB |
	    CHANNEL << DMA_CH0_CTRL_TRIG_CHAIN_TO_LSB |
	    DMA_CH0_CTRL_TRIG_INCR_WRITE_BITS |
	    DMA_CH0_CTRL_TRIG_DATA_SIZE_VALUE_SIZE_WORD <<
	    DMA_CH0_CTRL_TRIG_DATA_SIZE_LSB |
	    DMA_CH0_CTRL_TRIG_EN_BITS;
	hw_set_bits(&pio1_hw->ctrl, 1u << SAMPLER);
}

static bool
sampled(void)
{
	return ((dma_hw->ch[CHANNEL].ctrl_trig &
	    DMA_CH0_CTRL_TRIG_BUSY_BITS) == 0);
}

/* Waits up to 10 ms for what done tells. */
static bool
within_10_ms(bool (*done)(void))
{
	const uint64_t until = smlm_rp2040_now_us() + 10000;

	while (!done())
		if (smlm_rp2040_now_us() > until)
			return (false);
	return (true);
}

/* ---- what the samples say ---- */

static void
begin(seen_t *seen, uint32_t pixels, uint32_t bits)
{
	*seen = (seen_t){ .pixels = pixels, .bits = bits, .rest = UINT32_MAX };
	for (uint32_t i = 0; i < PULSES; i++)
		seen->least[i] = UINT32_MAX;
}

static void
note(seen_t *seen, pulse_t pulse, uint32_t ns)
{
	if (ns < seen->least[pulse])
		seen->least[pulse] = ns;
	if (ns > seen->most[pulse])
		seen->most[pulse] = ns;
}

/* Whether a pulse that is high for ns is a 1. */
static bool
one(uint32_t ns)
{
	return (ns > (SMLM_COLOR_LED_ZERO_HIGH_NS +
	    SMLM_COLOR_LED_ONE_HIGH_NS) / 2);
}

/*
 * The frames of the samples, from the first pulse if they began with it, else from
 * the first rest.  The last low time has no end and tells nothing but that the
 * frame before it is whole.
 */
static void
look(seen_t *seen, bool from_start, uint32_t words)
{
	bool level = from_start, follows = from_start, whole = false;
	uint32_t run = 0, high = 0, bits = 0;
	uint32_t value[PIXELS] = { 0 };

	for (uint32_t i = 0; i < words * 32; i++) {
		const bool now = (samples[i / 32] >> i % 32 & 1u) != 0;

		run++;
		/* The rest after a frame, whose last bit has only a high time. */
		if (!level && !now && run * SAMPLE_NS == GAP_NS) {
			whole = follows && bits == seen->pixels * seen->bits;
			if (whole) {
				memcpy(seen->last, value, sizeof(value));
				seen->frames++;
				seen->unlike += (value[0] >> 16) +
				    (value[0] >> 8 & 0xff) +
				    (value[0] & 0xff) != SUM;
			} else if (follows)
				seen->broken++;
			follows = true;
			bits = 0;
			memset(value, 0, sizeof(value));
		}
		if (level == now)
			continue;
		if (level) {
			high = (run - 1) * SAMPLE_NS;
			if (follows && bits < seen->pixels * seen->bits) {
				note(seen, one(high) ? ONE_HIGH : ZERO_HIGH, high);
				value[bits / seen->bits] =
				    value[bits / seen->bits] << 1 | one(high);
			}
			bits++;
		} else if (run * SAMPLE_NS > GAP_NS) {
			/* The samples have the whole rest after a whole frame. */
			if (whole && (run - 1) * SAMPLE_NS < seen->rest)
				seen->rest = (run - 1) * SAMPLE_NS;
		} else if (follows)
			note(seen, one(high) ? ONE_LOW : ZERO_LOW,
			    (run - 1) * SAMPLE_NS);
		level = now;
		run = 1;
	}
}

static bool
judge(const char *name, const seen_t *seen)
{
	static const struct {
		const char	*least;
		const char	*most;
		uint32_t	 wanted;
	} pulses[PULSES] = {
		[ZERO_HIGH] = { "0 high, least ns", "0 high, most ns",
		    SMLM_COLOR_LED_ZERO_HIGH_NS },
		[ZERO_LOW] = { "0 low, least ns", "0 low, most ns",
		    SMLM_COLOR_LED_ZERO_LOW_NS },
		[ONE_HIGH] = { "1 high, least ns", "1 high, most ns",
		    SMLM_COLOR_LED_ONE_HIGH_NS },
		[ONE_LOW] = { "1 low, least ns", "1 low, most ns",
		    SMLM_COLOR_LED_ONE_LOW_NS },
	};
	bool ok = true;

	smlm_port_test_value(name, "frames", seen->frames);
	smlm_port_test_value(name, "rest, least ns", seen->rest);
	for (uint32_t i = 0; i < PULSES; i++) {
		smlm_port_test_value(name, pulses[i].least, seen->least[i]);
		smlm_port_test_value(name, pulses[i].most, seen->most[i]);
		ok &= SMLM_COLOR_LED_WITHIN(seen->least[i], pulses[i].wanted) &&
		    SMLM_COLOR_LED_WITHIN(seen->most[i], pulses[i].wanted);
	}
	if (!ok)
		return (smlm_port_test_fail(name, "a pulse out of tolerance", 0));
	if (seen->broken != 0 || seen->frames == 0)
		return (smlm_port_test_fail(name, "broken frames",
		    seen->broken));
	return (seen->rest >= SMLM_COLOR_LED_LATCH_NS ||
	    smlm_port_test_fail(name, "the latch cut short", seen->rest));
}

/* ---- the driver alone ---- */

/* Out of line, so that one function calls through the driver's table. */
[[gnu::noinline]] static uint32_t
call_strip(void *state, uint32_t operation, uint32_t first, uint32_t second)
{
	return ((uint32_t)smlm_color_led_calls[operation](state, first, second,
	    0));
}

static uint32_t
set(uint32_t color)
{
	return (call_strip(led,
	    SMLM_KINDS_OPERATION_ColorLed_strip_set, 0, color));
}

static uint32_t
show(void)
{
	return (call_strip(led,
	    SMLM_KINDS_OPERATION_ColorLed_strip_show, 0, 0));
}

static bool
configured(uint32_t end)
{
	static const int64_t parameters[] = {
		[SMLM_KINDS_PARAMETER_ColorLed_strip_order] =
		    SMLM_KINDS_WORD_ColorLed_strip_order_grb,
		[SMLM_KINDS_PARAMETER_ColorLed_strip_pixels] = 1,
	};

	smlm_color_led_configure(led, parameters, NULL, end);
	return (set(0) == SMLM_KINDS_ERROR_ColorLed_strip_set_Busy &&
	    within_10_ms(smlm_rp2040_quiet));
}

/*
 * Two frames of each color, the second started as soon as the first has ended: a
 * 0 and a 1 in every place, and three parts that differ.
 */
static bool
alone(void)
{
	static const uint32_t colors[] = { 0xaaaaaa, 0x555555, 0x000000,
	    0xffffff, 0x112233 };
	static const uint32_t sent[] = { 0xaaaaaa, 0x555555, 0x000000,
	    0xffffff, 0x221133 };
	seen_t seen;

	begin(&seen, 1, 24);
	if (!configured(SMLM_KINDS_END_ColorLed_strip_hold))
		return (smlm_port_test_fail("alone", "not configured", 0));
	for (uint32_t i = 0; i < sizeof(colors) / sizeof(colors[0]); i++) {
		sample(true, WORDS);
		if (set(colors[i]) != 0 || show() != 0 ||
		    set(0) != SMLM_KINDS_ERROR_ColorLed_strip_set_Busy ||
		    show() != SMLM_KINDS_ERROR_ColorLed_strip_show_Busy)
			return (smlm_port_test_fail("alone", "answers", i));
		if (!within_10_ms(smlm_rp2040_quiet) || show() != 0 ||
		    !within_10_ms(sampled) || !within_10_ms(smlm_rp2040_quiet))
			return (smlm_port_test_fail("alone", "no end", i));
		look(&seen, true, WORDS);
		if (seen.last[0] != sent[i])
			return (smlm_port_test_fail("alone", "sent",
			    seen.last[0]));
		smlm_port_test_pass();
	}
	smlm_port_test_value("alone", "sent",
			    seen.last[0]);
	return (judge("alone", &seen));
}

/*
 * A strip of three pixels, of three bytes and of four, on the board's pad and the
 * generator that the board has not: a pixel ends where the next begins, and each
 * order's bytes come as they should.
 */
SMLM_RP2040_GENERATOR(longer, 1, PIXELS);

static bool
longer_strip(void)
{
	static const uint32_t colors[PIXELS] = { 0xff112233, 0x00ffffff,
	    0xaa5500ff };
	static const struct {
		uint32_t	order;
		uint32_t	bits;
		uint32_t	wire[PIXELS];
	} orders[] = {
		{ SMLM_KINDS_WORD_ColorLed_strip_order_rgb, 24,
		    { 0x112233, 0xffffff, 0x5500ff } },
		{ SMLM_KINDS_WORD_ColorLed_strip_order_grbw, 32,
		    { 0x221133ff, 0xffffff00, 0x0055ffaa } },
	};
	smlm_color_led_strip_t three = { .generator = &longer, .pin = pad() };
	int64_t parameters[SMLM_KINDS_PARAMETERS_ColorLed_strip] = {
		[SMLM_KINDS_PARAMETER_ColorLed_strip_pixels] = PIXELS };
	seen_t seen;

	for (uint32_t i = 0; i < sizeof(orders) / sizeof(orders[0]); i++) {
		begin(&seen, PIXELS, orders[i].bits);
		parameters[SMLM_KINDS_PARAMETER_ColorLed_strip_order] =
		    orders[i].order;
		smlm_color_led_configure(&three, parameters, NULL,
		    SMLM_KINDS_END_ColorLed_strip_hold);
		if (!within_10_ms(smlm_rp2040_quiet))
			return (smlm_port_test_fail("longer", "no end", i));
		for (uint32_t p = 0; p < PIXELS; p++)
			if (call_strip(&three,
			    SMLM_KINDS_OPERATION_ColorLed_strip_set, p,
			    colors[p]) != 0)
				return (smlm_port_test_fail("longer", "set", p));
		sample(true, WORDS);
		if (call_strip(&three, SMLM_KINDS_OPERATION_ColorLed_strip_show,
		    0, 0) != 0 || !within_10_ms(smlm_rp2040_quiet) ||
		    call_strip(&three, SMLM_KINDS_OPERATION_ColorLed_strip_show,
		    0, 0) != 0 || !within_10_ms(sampled) ||
		    !within_10_ms(smlm_rp2040_quiet))
			return (smlm_port_test_fail("longer", "show", i));
		look(&seen, true, WORDS);
		for (uint32_t p = 0; p < PIXELS; p++)
			if (seen.last[p] != orders[i].wire[p])
				return (smlm_port_test_fail("longer", "sent",
				    seen.last[p]));
		if (!judge("longer", &seen))
			return (false);
	}
	return (true);
}

/* What each function takes, in cycles, with no handler between. */
static bool
costs(void)
{
	enum { SET, SHOW, RESET, NOTHING, PARTS };
	static const char *const names[PARTS] = { "set, cycles",
	    "show, cycles", "reset under off, cycles", "reading, cycles" };
	uint32_t most[PARTS] = { 0 };

	if (!configured(SMLM_KINDS_END_ColorLed_strip_off))
		return (smlm_port_test_fail("costs", "not configured", 0));
	systick_hw->rvr = 0xffffff;
	systick_hw->csr = 5;
	for (uint32_t i = 0; i < CALLS; i++)
		for (uint32_t part = 0; part < PARTS; part++) {
			const uint32_t mask = save_and_disable_interrupts();
			const uint32_t from = systick_hw->cvr;
			uint32_t taken;

			if (part == SET)
				(void)set(i);
			else if (part == SHOW)
				(void)show();
			else if (part == RESET)
				smlm_color_led_reset(led);
			taken = (from - systick_hw->cvr) & 0xffffff;
			restore_interrupts(mask);
			if (taken > most[part])
				most[part] = taken;
			if (!within_10_ms(smlm_rp2040_quiet))
				return (smlm_port_test_fail("costs", "no end",
				    part));
			smlm_port_test_pass();
		}
	systick_hw->csr = 0;
	for (uint32_t part = 0; part < PARTS; part++)
		smlm_port_test_value("costs", names[part], most[part]);
	return (!smlm_port_test_pin_driven(pad()) ||
	    smlm_port_test_fail("costs", "driven after off", pad()));
}

/* ---- under an engine ---- */

static smlm_engine_t *
loaded(const unsigned char *program, size_t bytes)
{
	const smlm_image_t image = { .bytes = program, .size = bytes };
	smlm_engine_t *engine;
	smlm_config_t config;

	if (!smlm_ready_config(smlm_rp2040_arena().bytes, smlm_kinds_table,
	    SMLM_KINDS_COUNT, &smlm_board, &config))
		return (NULL);
	engine = smlm_port_test_engine(&config);
	if (engine == NULL || smlm_ready_load(engine, &image) != SMLM_OK)
		return (NULL);
	return (engine);
}

static void
turn(smlm_engine_t *engine, uint32_t fuel)
{
	smlm_port_test_pass();
	smlm_rp2040_doorbell_clear();
	(void)smlm_run(engine, fuel, SMLM_NEVER);
}

static bool
frame_out(void)
{
	return ((nvic_hw->iser & LINE) != 0);
}

static bool
no_frame_out(void)
{
	return (!frame_out());
}

/* Ends the engine and waits until the LED is dark. */
static bool
ended(smlm_engine_t *engine)
{
	smlm_reset_devices(engine);
	smlm_port_test_quiesce();
	return (within_10_ms(smlm_rp2040_quiet));
}

/* The bytes on the wire of the color at the place hue of the rainbow. */
static uint32_t
rainbow_at(uint32_t hue)
{
	if (hue < 85)
		return (hue << 16 | (85 - hue) << 8);
	if (hue < 170)
		return ((170 - hue) << 16 | (hue - 85));
	return ((hue - 170) << 8 | (255 - hue));
}

/* A whole turn of the rainbow, every frame of it, from the first of the program. */
static bool
turns_the_rainbow(void)
{
	smlm_engine_t *const engine = loaded(rainbow, sizeof(rainbow));
	const uint64_t from = smlm_rp2040_now_us();
	seen_t seen;

	begin(&seen, 1, 24);
	if (engine == NULL)
		return (smlm_port_test_fail("rainbow", "no engine", 0));
	/* The configuration's frame, and past it. */
	turn(engine, 1);
	if (!within_10_ms(no_frame_out))
		return (smlm_port_test_fail("rainbow", "no end", 0));
	for (uint32_t hue = 0; hue < 256; hue++) {
		sample(true, FEW_WORDS);
		while (!sampled()) {
			turn(engine, 1000);
			if (smlm_rp2040_now_us() - from > 8 * TURN_US)
				return (smlm_port_test_fail("rainbow",
				    "no frame", hue));
		}
		look(&seen, true, FEW_WORDS);
		if (seen.frames != hue + 1 || seen.last[0] != rainbow_at(hue))
			return (smlm_port_test_fail("rainbow", "another color",
			    seen.last[0]));
	}
	smlm_port_test_value("rainbow", "a turn, us",
	    (uint32_t)(smlm_rp2040_now_us() - from));
	return (ended(engine) ||
	    smlm_port_test_fail("rainbow", "not ended", 0));
}

static bool
beside_a_busy_process(void)
{
	smlm_engine_t *const engine = loaded(racing, sizeof(racing));
	seen_t seen;

	begin(&seen, 1, 24);
	if (engine == NULL)
		return (smlm_port_test_fail("beside", "no engine", 0));
	/* Past the configuration's frame, which has no color. */
	for (uint32_t i = 0; i < 20; i++)
		turn(engine, 1000);
	for (uint32_t i = 0; i < CAPTURES; i++) {
		sample(false, WORDS);
		while (!sampled())
			turn(engine, 100 + i % 50);
		if (i % 10 == 0)
			smlm_port_test_say("beside: the console at work");
		look(&seen, false, WORDS);
	}
	if (!ended(engine))
		return (smlm_port_test_fail("beside", "no end", 0));
	return ((seen.unlike == 0 || smlm_port_test_fail("beside",
	    "frames of two colors", seen.unlike)) && judge("beside", &seen));
}

/*
 * An engine given up while a frame is out: the machine takes no other until that
 * frame, whole, and the dark one after it have ended, and then nothing runs.
 */
static bool
given_up(void)
{
	smlm_config_t config = { .normal_bytes = 4096 };
	smlm_engine_t *engine, *refused;
	seen_t seen;

	for (uint32_t i = 0; i < RESETS; i++) {
		begin(&seen, 1, 24);
		engine = loaded(racing, sizeof(racing));
		if (engine == NULL)
			return (smlm_port_test_fail("given up", "no engine", i));
		for (uint32_t turns = 0; turns < 20; turns++)
			turn(engine, 1000);
		if (!within_10_ms(no_frame_out))
			return (smlm_port_test_fail("given up", "no end", i));
		/* In turns far shorter than a frame, which is so whole. */
		sample(true, WORDS);
		while (!frame_out())
			turn(engine, 20 + i);
		smlm_reset_devices(engine);
		smlm_port_test_quiesce();
		if (smlm_rp2040_quiet() ||
		    smlm_port_test_init(&refused, &config) != SMLM_ERR_PORT)
			return (smlm_port_test_fail("given up", "quiet", i));
		if (!within_10_ms(smlm_rp2040_quiet) || !within_10_ms(sampled))
			return (smlm_port_test_fail("given up", "no end", i));
		look(&seen, true, WORDS);
		if (seen.broken != 0 || seen.frames != 2 || seen.last[0] != 0)
			return (smlm_port_test_fail("given up", "not dark",
			    seen.last[0]));
		if (smlm_port_test_pin_driven(pad()) || frame_out() ||
		    (dma_hw->ch[0].ctrl_trig & DMA_CH0_CTRL_TRIG_BUSY_BITS) != 0)
			return (smlm_port_test_fail("given up", "at work", i));
	}
	smlm_port_test_value("given up", "engines", RESETS);
	return (true);
}

bool
smlm_port_test_run(void)
{
	bool ok;

	if (!find_led())
		return (smlm_port_test_fail("strip", "none on the board", 0));
	ok = smlm_port_test_report("alone", alone());
	ok &= smlm_port_test_report("longer", longer_strip());
	ok &= smlm_port_test_report("costs", costs());
	ok &= smlm_port_test_report("beside", beside_a_busy_process());
	ok &= smlm_port_test_report("given up", given_up());
	ok &= smlm_port_test_report("rainbow", turns_the_rainbow());
	return (ok);
}

void
smlm_port_test_device_irq(void)
{
	smlm_port_test_device_off();
}
