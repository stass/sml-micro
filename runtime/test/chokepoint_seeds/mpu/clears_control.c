/* A seed of the protection unit's chokepoint: a driver that turns it off. */

void
clear_control(void)
{
	MPU->CTRL &= ~MPU_CTRL_ENABLE_Msk;
}
