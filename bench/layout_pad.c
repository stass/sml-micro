/*
 * Padding for the benchmark harness's layout probe.
 *
 * A probe build of the bench runners links this object ahead of every
 * other one, so the code after it sits at other addresses and the probe
 * build differs from the plain build by layout alone. Nothing calls the
 * function; its body only takes space: a few kilobytes of volatile
 * stores the compiler cannot fold away.
 */

void smlm_bench_layout_pad(void);

#define PAD_STEP(k) x = x * 3u + (k);
#define PAD_8(k)                                                     \
	PAD_STEP(k) PAD_STEP(k + 1) PAD_STEP(k + 2) PAD_STEP(k + 3)  \
	PAD_STEP(k + 4) PAD_STEP(k + 5) PAD_STEP(k + 6) PAD_STEP(k + 7)
#define PAD_64(k)                                                    \
	PAD_8(k) PAD_8(k + 8) PAD_8(k + 16) PAD_8(k + 24)            \
	PAD_8(k + 32) PAD_8(k + 40) PAD_8(k + 48) PAD_8(k + 56)

void
smlm_bench_layout_pad(void)
{
	volatile unsigned x = 0;

	PAD_64(0u)
	PAD_64(64u)
	PAD_64(128u)
}
