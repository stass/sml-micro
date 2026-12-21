# SPDX-License-Identifier: BSD-2-Clause
#
# The RP2040's build: the runtime archive as toolchain.cmake builds it for
# the Cortex-M0+, with the link check on it and the refusal of the shared
# words' assertion.  Configured by the top-level Makefile's check-rp2040
# with toolchain.cmake and SMLM_PORT=rp2040.  The port's firmware is built
# here as well once the port exists.

if(NOT SMLM_NO_FPU OR NOT SMLM_PORT_SHARED_WORDS)
	message(FATAL_ERROR "The RP2040's core has no FPU and no exclusive "
	    "access: configure with ports/rp2040/toolchain.cmake, which sets "
	    "SMLM_NO_FPU and SMLM_PORT_SHARED_WORDS")
endif()

# The shared words' assertion bites on this core: ring.c compiled without
# the statement that the port supplies the access functions is refused.
set(freestanding_flags ${SMLM_FREESTANDING})
list(REMOVE_ITEM freestanding_flags -DSMLM_PORT_SHARED_WORDS)
list(JOIN freestanding_flags "|" freestanding_flags)
list(JOIN SMLM_DEVICE_FLAGS "|" device_flags)
add_test(NAME shared_words_need_port COMMAND ${CMAKE_COMMAND}
    "-DCOMMAND=${CMAKE_C_COMPILER}|--target=${CMAKE_C_COMPILER_TARGET}|${device_flags}|${SMLM_C_STANDARD}|-fsyntax-only|${freestanding_flags}|-I${PROJECT_SOURCE_DIR}/include|-I${PROJECT_SOURCE_DIR}/src|-I${smlm_tables_dir}"
    -DSOURCE=${PROJECT_SOURCE_DIR}/src/ring.c
    "-DEXPECT=lock-free, or the port's access functions"
    -P ${PROJECT_SOURCE_DIR}/test/expect_compile_error.cmake)

# The floating-point helpers this build links, each with the evidence of its
# qualification (float_helpers.txt), which the link check admits and no
# other.
set(SMLM_FLOAT_HELPERS ${CMAKE_CURRENT_SOURCE_DIR}/float_helpers.txt)
set(SMLM_SANITIZE OFF)
include(${PROJECT_SOURCE_DIR}/test/link_check.cmake)
