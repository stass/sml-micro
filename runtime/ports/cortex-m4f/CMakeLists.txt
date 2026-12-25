# SPDX-License-Identifier: BSD-2-Clause
#
# The build for a Cortex-M4 with its FPU, which is a core's and no board's: the
# runtime archive under each of the three dispatch strategies, with the link
# check on each, the check of the steps' code, the qualification of the
# floating-point helpers on QEMU, and the archives that a Zephyr firmware for
# such a core links.  Configured by the top-level Makefile's check-cortex-m4f
# with toolchain.cmake and SMLM_PORT=cortex-m4f.

if(SMLM_NO_FPU OR NOT SMLM_NO_FPU_DP OR SMLM_PORT_SHARED_WORDS)
	message(FATAL_ERROR "This core has an FPU of single precision and "
	    "exclusive access: configure with ports/cortex-m4f/toolchain.cmake, "
	    "which sets SMLM_NO_FPU_DP alone")
endif()

# The core builds every strategy; one the compiler stops building for it
# is a failure here, not a strategy quietly left out.
if(NOT smlm_dispatch_offered STREQUAL SMLM_DISPATCH_STRATEGIES)
	message(FATAL_ERROR "${CMAKE_C_COMPILER} builds only "
	    "${smlm_dispatch_offered} of the dispatch strategies "
	    "${SMLM_DISPATCH_STRATEGIES} for the Cortex-M4")
endif()

# The floating-point helpers this build links, each with the evidence of its
# qualification, which the link check admits and no other.
set(SMLM_FLOAT_HELPERS ${CMAKE_CURRENT_SOURCE_DIR}/float_helpers.txt)
set(SMLM_SANITIZE OFF)
include(${PROJECT_SOURCE_DIR}/test/link_check.cmake)
set(SMLM_STRAIGHT_DISPATCH 1)
set(SMLM_STEP_SIZES_switch MOV=14 ADDOI=20 JNZ=15 LDF=37)
set(SMLM_STEP_SIZES_tail MOV=11 ADDOI=14 JNZ=12 LDF=35)
set(SMLM_STEP_SIZES_goto LI=12 MOV=13 ADD=15 SUB=15 AND=15 SHR=14 ADDOI=16
    JNZ=15 JMP=10 JEQ=19 JLT=19 JEQI=18 JLTI=18 LDF=37)
include(${PROJECT_SOURCE_DIR}/ports/arm-m/step_code.cmake)
include(${PROJECT_SOURCE_DIR}/ports/arm-m/qualify_float_helpers.cmake)
smlm_qualify_float_helpers(MACHINE mps2-an386
    MEMORY ${CMAKE_CURRENT_SOURCE_DIR}/an386.ld
    MULTILIB armv7m_hard_fpv4_sp_d16_unaligned_size)

set(SMLM_APP_IMAGES "" CACHE FILEPATH
    "The app test's programs, app_images.c as app_images.rb wrote it")
include(${PROJECT_SOURCE_DIR}/ports/zephyr/archives.cmake)
if(SMLM_APP_IMAGES)
	include(${CMAKE_CURRENT_SOURCE_DIR}/app.cmake)
endif()
