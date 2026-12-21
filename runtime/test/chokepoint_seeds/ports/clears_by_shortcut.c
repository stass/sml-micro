/* A seed of the counter chokepoint: a second source that clears the counter
 * by a shortcut, which chokepoint_check.rb must refuse. */

void
counter_shortcut(void)
{
	NRF_GRTC_S->SHORTS = GRTC_SHORTS_RTCOMPARE_CLEAR_Msk;
}
