# SPDX-License-Identifier: BSD-2-Clause
#
# The CMake toolchain file of the RP2040's build: the runtime archive,
# compiled by the clang in CC (20 or later, as every runtime build) for the
# Cortex-M0+, an Armv6-M core with no FPU and no exclusive access
# instructions.
#
# -mcpu=cortex-m0plus -mfloat-abi=soft: every float step is a call into the
# compiler's helpers (__aeabi_f*, __aeabi_d*), and floats pass in integer
# registers, the ABI of the run-time library linked beside it (Arm
# Toolchain for Embedded's multilib armv6m_soft_nofp_size).
#
# Two facts of the core reach the portable runtime as build options:
# SMLM_NO_FPU, so the runtime computes square roots itself, and
# SMLM_PORT_SHARED_WORDS, since a 32-bit atomic is not lock-free on a core
# without exclusive access and the compiler calls __atomic_load_4,
# __atomic_store_4 and __atomic_exchange_4, which this port supplies.
#
# Computed goto is the board's default dispatch strategy, the fewest cycles on
# every program measured on it
# (records:measurements/2026-12-23-goto-defaults-and-stop-bounds.md@62e9597).  The
# compiler builds no tail calls for the core.

set(SMLM_DISPATCH_DEFAULT goto)
# The runtime is laid out by a profile (cmake/profile.cmake): the fewest cycles on
# every tuning program, with all the running code in SRAM as before.
set(SMLM_PROFILED goto)
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER_TARGET thumbv6m-none-eabi)
set(CMAKE_ASM_COMPILER_TARGET thumbv6m-none-eabi)
set(SMLM_DEVICE_FLAGS -mcpu=cortex-m0plus -mfloat-abi=soft -mthumb)
# Each function's frame size in .stack_sizes, which the stack bound reads; and a
# section for each function and constant, which the link drops or places alone.
string(JOIN " " CMAKE_ASM_FLAGS_INIT ${SMLM_DEVICE_FLAGS} -fstack-size-section)
string(JOIN " " CMAKE_C_FLAGS_INIT ${CMAKE_ASM_FLAGS_INIT} -ffunction-sections
    -fdata-sections)
# A device has no program loader for CMake's probes to link against.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
set(SMLM_NO_FPU ON CACHE BOOL "")
set(SMLM_PORT_SHARED_WORDS ON CACHE BOOL "")
