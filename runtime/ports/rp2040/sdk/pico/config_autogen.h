/* SPDX-License-Identifier: BSD-2-Clause */

/*
 * The configuration header pico-sdk's headers include, which its own CMake
 * functions would generate and this port supplies instead: the platform
 * definitions the SDK's CMake would pass for the RP2040, and the board,
 * the Adafruit KB2040, whose header selects the flash's stage 2, its clock
 * divider and the crystal's longer start-up delay.
 */
#define PICO_NO_HARDWARE	0
#define PICO_ON_DEVICE		1
#define PICO_BUILD		1
#define PICO_RP2040		1
#define PICO_32BIT		1

#include "boards/adafruit_kb2040.h"
