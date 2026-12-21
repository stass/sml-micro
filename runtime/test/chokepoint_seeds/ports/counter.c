/* A seed of the counter chokepoint: the one start, which may enable it. */

void
counter_start(void)
{
	NRF_GRTC_S->MODE = GRTC_MODE_SYSCOUNTEREN_Msk;
	NRF_GRTC_S->TASKS_START = 1;
}
