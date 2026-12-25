# SPDX-License-Identifier: BSD-2-Clause
#
# The CMake toolchain file of the build for a Cortex-M4 with its FPU, an
# Armv7E-M core whose FPv4 FPU has single precision only: the runtime archive,
# compiled by the clang in CC (20 or later, as every runtime build).
#
# -mcpu=cortex-m4 -mfpu=fpv4-sp-d16 -mfloat-abi=hard: the f32 steps, square
# root included, are FPU instructions, and floats pass in FPU registers; the
# real steps are calls into the compiler's helpers (__aeabi_d*), which take
# their operands in integer registers whatever the float ABI.  The run-time
# library linked beside it is Arm Toolchain for Embedded's multilib
# armv7m_hard_fpv4_sp_d16_unaligned_size.
#
# One fact of the core reaches the portable runtime as a build option:
# SMLM_NO_FPU_DP, so the runtime computes a real's square root itself.  The
# core has exclusive access, so the shared words are lock-free atomics.
#
# Computed goto, laid out by its profile, is what a Cortex-M33 runs fastest;
# no board with this core has been measured.

set(SMLM_DISPATCH_DEFAULT goto)
set(SMLM_PROFILED goto)
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER_TARGET thumbv7em-none-eabihf)
set(CMAKE_ASM_COMPILER_TARGET thumbv7em-none-eabihf)
set(SMLM_DEVICE_FLAGS -mcpu=cortex-m4 -mfpu=fpv4-sp-d16 -mfloat-abi=hard
    -mthumb)
# Each function's frame size in .stack_sizes, which the stack bound reads.
string(JOIN " " CMAKE_C_FLAGS_INIT ${SMLM_DEVICE_FLAGS} -fstack-size-section)
set(CMAKE_ASM_FLAGS_INIT "${CMAKE_C_FLAGS_INIT}")
# A device has no program loader for CMake's probes to link against.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(SMLM_NO_FPU_DP ON CACHE BOOL "")
