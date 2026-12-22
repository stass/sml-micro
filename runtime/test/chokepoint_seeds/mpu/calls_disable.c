/* A seed of the protection unit's chokepoint: CMSIS-Core's way to do it. */

void
turn_off(void)
{
	ARM_MPU_Disable();
}
