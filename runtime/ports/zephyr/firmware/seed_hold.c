/* SPDX-License-Identifier: BSD-2-Clause */
/*
 * Seed: a clock that masks interrupts for less than the controller allows, and
 * for more than the controller's own time leaves of it.
 */

#define	LONGER_US	(-50)
#include "seed_lock.c"
