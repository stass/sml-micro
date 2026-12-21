/* SPDX-License-Identifier: BSD-2-Clause */

/*
 * The configuration header pico-sdk's headers include, which its own CMake
 * functions would generate and this port supplies instead: the board is
 * the Adafruit KB2040, whose header selects the flash's stage 2 and its
 * clock divider.
 */
#include "boards/adafruit_kb2040.h"
