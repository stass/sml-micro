# SPDX-License-Identifier: BSD-2-Clause
#
# The CMake toolchain file of the Alif DevKit's HP core build: the runtime
# archive and the port's firmware, compiled by the clang in CC (20 or
# later, as every runtime build) for the Cortex-M55-HP, which has the
# scalar FPU in single and double precision and MVE for integers and
# floats.
#
# -mcpu=cortex-m55+nomve: the core's scalar FPU, and no MVE instruction in
# the runtime or the port, whose objects are built without it; startup
# still gives the core access to the vector registers.  -mfloat-abi=hard
# passes floats in FPU registers, the ABI of the run-time library linked
# beside it, Arm Toolchain for Embedded's multilib
# armv8.1m.main_hard_fpdp_nomve_unaligned.  The core has hardware for both
# float formats and exclusive access, so no build option of the portable
# runtime changes.
#
# Tail calls are the board's default dispatch strategy, the fewest cycles by
# geometric mean over the programs measured on it, with interpreter, bytecode
# and data in the tightly coupled memories
# (records:measurements/2026-12-23-byte-form-against-the-baseline.md@d40a292).

set(SMLM_DISPATCH_DEFAULT tail)
# The runtime is laid out by a profile (cmake/profile.cmake): fewer cycles here
# too, though this core runs the code from ITCM.
set(SMLM_PROFILED tail)
set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER_TARGET thumbv8.1m.main-none-eabihf)
set(SMLM_DEVICE_FLAGS -mcpu=cortex-m55+nomve -mfloat-abi=hard -mthumb)
# Each function's frame size in .stack_sizes, which the stack bound reads.
string(JOIN " " CMAKE_C_FLAGS_INIT ${SMLM_DEVICE_FLAGS} -fstack-size-section)
# A device has no program loader for CMake's probes to link against.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
