/* A seed of the protection unit's chokepoint: startup, which may set it. */

void
set_regions(void)
{
	MPU->CTRL = MPU_CTRL_ENABLE_Msk;
}
