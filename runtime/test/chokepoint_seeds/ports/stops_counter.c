/* A seed of the counter chokepoint: a second source that stops the counter,
 * which chokepoint_check.rb must refuse. */

void
counter_stop(void)
{
	NRF_GRTC_S->TASKS_STOP = 1;
}
