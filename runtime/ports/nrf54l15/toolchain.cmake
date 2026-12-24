# SPDX-License-Identifier: BSD-2-Clause
#
# The CMake toolchain file of the nRF54L15's build: the runtime archive,
# compiled by the clang in CC (20 or later, as every runtime build) for the
# Cortex-M33, an Armv8-M Mainline core with an FPv5 FPU of single precision
# only.
#
# -mcpu=cortex-m33 -mfpu=fpv5-sp-d16 -mfloat-abi=hard: the f32 steps, square
# root included, are FPU instructions, and floats pass in FPU registers;
# the real steps are calls into the compiler's helpers (__aeabi_d*), which
# take their operands in integer registers whatever the float ABI.  The
# run-time library linked beside it is Arm Toolchain for Embedded's
# multilib armv8m.main_hard_fp_unaligned_size.
#
# One fact of the core reaches the portable runtime as a build option:
# SMLM_NO_FPU_DP, so the runtime computes a real's square root itself.  The
# core has exclusive access, so the shared words are lock-free atomics.
#
# Computed goto is the board's default dispatch strategy, the fewest cycles by
# geometric mean over the programs measured on it, each strategy laid out by
# its own profile
# (records:measurements/2026-12-23-byte-form-against-the-baseline.md@d40a292).

set(SMLM_DISPATCH_DEFAULT goto)
# The core fetches its code through a small cache, so the runtime is laid out
# by a profile (cmake/profile.cmake).
set(SMLM_PROFILED goto)
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER_TARGET thumbv8m.main-none-eabihf)
set(CMAKE_ASM_COMPILER_TARGET thumbv8m.main-none-eabihf)
set(SMLM_DEVICE_FLAGS -mcpu=cortex-m33 -mfpu=fpv5-sp-d16 -mfloat-abi=hard
    -mthumb)
# Each function's frame size in .stack_sizes, which the stack bound reads.
string(JOIN " " CMAKE_C_FLAGS_INIT ${SMLM_DEVICE_FLAGS} -fstack-size-section)
set(CMAKE_ASM_FLAGS_INIT "${CMAKE_C_FLAGS_INIT}")
# A device has no program loader for CMake's probes to link against.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(SMLM_NO_FPU_DP ON CACHE BOOL "")
# RAM is fetched without the cache, so the interpreter's loop runs there.
set(SMLM_LOOP_IN_RAM ON CACHE BOOL "")
