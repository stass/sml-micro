# SPDX-License-Identifier: BSD-2-Clause
#
# The CMake toolchain file of the bare-metal Cortex-M55 build: the runtime
# archive and the AN547 port's firmware, compiled by the clang in CC (20 or
# later, as every runtime build) for the M55 with its FPU and without MVE.
#
# -mcpu=cortex-m55+nomve: the core with its scalar FPU in single and double
# precision and no M-profile vector extension, so the compiler emits no MVE
# instruction in the runtime or the port; +nomve removes the integer and the
# floating-point vector
# extension both.  -mfloat-abi=hard passes floats in FPU registers, the ABI
# of the run-time library linked beside it.
#
# The final link is lld's (SMLM_LLD, ld.lld 20 or later), with the run-time
# ABI helpers (__aeabi_) and the memory functions from Arm's toolchain for
# embedded (SMLM_ARM_RUNTIMES, the multilib directory of the same core
# configuration).

set(CMAKE_SYSTEM_NAME Generic)
set(CMAKE_SYSTEM_PROCESSOR arm)
set(CMAKE_C_COMPILER_TARGET thumbv8.1m.main-none-eabihf)
set(SMLM_DEVICE_FLAGS -mcpu=cortex-m55+nomve -mfloat-abi=hard -mthumb)
# Each function's frame size in .stack_sizes, which the stack bound reads.
string(JOIN " " CMAKE_C_FLAGS_INIT ${SMLM_DEVICE_FLAGS} -fstack-size-section)
# A device has no program loader for CMake's probes to link against.
set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
