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

# nrfx and CMSIS-Core, unpacked by make fetch after their hashes matched
# the pins.  Only the MDK's device headers, its system initialization and
# CMSIS-Core's headers are compiled; none of their build files or scripts
# run.
set(SMLM_NRFX "" CACHE PATH "nrfx as make fetch unpacked it")
set(SMLM_CMSIS "" CACHE PATH "CMSIS_6 as make fetch unpacked it")
set(smlm_nrfx_mdk ${SMLM_NRFX}/bsp/stable/mdk)
if(NOT EXISTS "${smlm_nrfx_mdk}/nrf54l/system_nrf54l.c"
    OR NOT EXISTS "${SMLM_CMSIS}/CMSIS/Core/Include/core_cm33.h")
	message(FATAL_ERROR "The nRF54L15's firmware compiles parts of nrfx "
	    "and CMSIS-Core: set SMLM_NRFX and SMLM_CMSIS to the directories "
	    "make fetch unpacked them into")
endif()

# The port library: startup, the console, and nrfx's SystemInit, compiled
# for the nRF54L15's application core at 128 MHz with every debug access
# left open (no ENABLE_APPROTECT, ENABLE_SECUREAPPROTECT or their
# authenticated forms), with the port's freestanding flags.  nrfx's and
# CMSIS's headers are visible to this library alone.  One library per
# frame check: the plain one, and the seed whose range test is left out.
get_filename_component(smlm_compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(SMLM_LLD NAMES ld.lld HINTS ${smlm_compiler_dir} REQUIRED)
set_source_files_properties(${smlm_nrfx_mdk}/nrf54l/system_nrf54l.c
    PROPERTIES COMPILE_OPTIONS "-w")
foreach(variant IN ITEMS plain seed_frame_range)
	add_library(smlm_nrf54l15_${variant} STATIC startup.c console.c
	    ${smlm_nrfx_mdk}/nrf54l/system_nrf54l.c)
	target_compile_options(smlm_nrf54l15_${variant} PRIVATE
	    ${SMLM_FREESTANDING} -ffunction-sections -fdata-sections)
	target_compile_definitions(smlm_nrf54l15_${variant} PRIVATE
	    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
	target_include_directories(smlm_nrf54l15_${variant} SYSTEM PRIVATE
	    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
	    ${SMLM_CMSIS}/CMSIS/Core/Include)
	target_include_directories(smlm_nrf54l15_${variant} PUBLIC
	    ${CMAKE_CURRENT_SOURCE_DIR})
	target_link_libraries(smlm_nrf54l15_${variant} PRIVATE smlm_tables)
endforeach()
target_compile_definitions(smlm_nrf54l15_seed_frame_range PRIVATE
    SMLM_NRF54L15_SEED_FRAME_RANGE)

# A firmware: test_boot.c built for one case over a port library, linked
# with nothing implicit (the builtins give the run-time ABI helpers, the C
# library the memory functions alone), by the memory script and the
# sections script, which check every placement.  Its build identifier is
# the first word of the SHA-256 of its name.
function(smlm_nrf54l15_firmware name case port memory)
	string(SHA256 build ${name})
	string(SUBSTRING ${build} 0 8 build)
	add_executable(${name} test_boot.c)
	target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING})
	target_compile_definitions(${name} PRIVATE SMLM_NRF54L15_CASE_${case}
	    SMLM_NRF54L15_BUILD=0x${build}u ${ARGN})
	target_link_libraries(${name} PRIVATE smlm_nrf54l15_${port}
	    ${SMLM_ARM_RUNTIMES}/lib/libc.a
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
	target_link_options(${name} PRIVATE -nostdlib --ld-path=${SMLM_LLD}
	    -Wl,-T,${memory}
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/nrf54l15_sections.ld
	    -Wl,--gc-sections -Wl,--orphan-handling=error
	    -Wl,-Map,$<TARGET_FILE:${name}>.map)
	set_target_properties(${name} PROPERTIES SUFFIX .elf LINK_DEPENDS
	    "${memory};${CMAKE_CURRENT_SOURCE_DIR}/nrf54l15_sections.ld")
endfunction()

set(smlm_nrf54l15_memory ${CMAKE_CURRENT_SOURCE_DIR}/nrf54l15.ld)
foreach(case IN ITEMS boot fault fault_outside)
	smlm_nrf54l15_firmware(nrf54l15_${case} ${case} plain
	    ${smlm_nrf54l15_memory})
endforeach()
# The frame check's seed, for the board: without the range test, the
# fault_outside firmware reports a return address where nrf54l15_fault
# _outside reports the frame missing.
smlm_nrf54l15_firmware(nrf54l15_seed_frame_range fault_outside
    seed_frame_range ${smlm_nrf54l15_memory})

# The link check's seed: the boot firmware linked with RAM starting at the
# key push area, which the sections script refuses.  It is built only by
# its test, which expects the refusal.
smlm_nrf54l15_firmware(nrf54l15_seed_key_push boot plain
    ${CMAKE_CURRENT_SOURCE_DIR}/seed_key_push.ld)
set_target_properties(nrf54l15_seed_key_push PROPERTIES
    EXCLUDE_FROM_ALL ON)
add_test(NAME nrf54l15_seed_key_push COMMAND ${CMAKE_COMMAND}
    --build ${CMAKE_BINARY_DIR} --target nrf54l15_seed_key_push)
set_tests_properties(nrf54l15_seed_key_push PROPERTIES
    PASS_REGULAR_EXPRESSION "lies in the key management unit's push area")
