# SPDX-License-Identifier: BSD-2-Clause
#
# The firmware that holds one program, for a board with no console: the program
# and its engine are in the archive that SMLMICRO_ARCHIVES names first, and
# flashes.c shows a failure.
cmake_minimum_required(VERSION 3.28)
find_package(Zephyr REQUIRED HINTS $ENV{ZEPHYR_BASE})
project(smlmicro_app)

target_include_directories(app PRIVATE ../..)
target_sources(app PRIVATE flashes.c)
# The records that the bound of the engine thread's stack reads; what is loaded
# is the same without them.
zephyr_ld_options(-Wl,--emit-relocs)
