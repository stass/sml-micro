# SPDX-License-Identifier: BSD-2-Clause
#
# The nRF54L15's build: the runtime archive as toolchain.cmake builds it for
# the Cortex-M33 under each of the three dispatch strategies, with the link
# check on each, and the firmware that qualifies the floating-point helpers
# the archive links, on QEMU.  Configured by the top-level Makefile's
# check-nrf54l15 with toolchain.cmake and SMLM_PORT=nrf54l15.

if(SMLM_NO_FPU OR NOT SMLM_NO_FPU_DP OR SMLM_PORT_SHARED_WORDS)
	message(FATAL_ERROR "The nRF54L15's core has an FPU of single "
	    "precision and exclusive access: configure with "
	    "ports/nrf54l15/toolchain.cmake, which sets SMLM_NO_FPU_DP alone")
endif()

# The core builds every strategy; one the compiler stops building for it
# is a failure here, not a strategy quietly left out.
if(NOT smlm_dispatch_offered STREQUAL SMLM_DISPATCH_STRATEGIES)
	message(FATAL_ERROR "${CMAKE_C_COMPILER} builds only "
	    "${smlm_dispatch_offered} of the dispatch strategies "
	    "${SMLM_DISPATCH_STRATEGIES} for the Cortex-M33")
endif()

# The floating-point helpers this build links, each with the evidence of its
# qualification (float_helpers.txt), which the link check admits and no
# other.
set(SMLM_FLOAT_HELPERS ${CMAKE_CURRENT_SOURCE_DIR}/float_helpers.txt)
set(SMLM_SANITIZE OFF)
include(${PROJECT_SOURCE_DIR}/test/link_check.cmake)

# The qualification of those helpers, by the firmware the M-profile ports
# share, on QEMU's mps2-an505 machine, a Cortex-M33 with an FPU of single
# precision as on the nRF54L15.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/qualify_float_helpers.cmake)
smlm_qualify_float_helpers(MACHINE mps2-an505
    MEMORY ${CMAKE_CURRENT_SOURCE_DIR}/an505.ld
    MULTILIB armv8m.main_hard_fp_unaligned_size)
