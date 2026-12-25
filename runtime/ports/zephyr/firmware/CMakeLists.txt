# SPDX-License-Identifier: BSD-2-Clause
#
# The Zephyr port's test firmware.  What it runs is in the archive of its case,
# which SMLMICRO_ARCHIVES names.  SMLM_SEED makes what the case's list of
# threads must refuse: `thread`, one more at the engine's priority;
# `priority`, the engine's own thread at another.
cmake_minimum_required(VERSION 3.28)
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(smlmicro_test)

if(SMLM_SEED)
	target_sources(app PRIVATE seed_${SMLM_SEED}.c)
else()
	target_sources(app PRIVATE empty.c)
endif()
