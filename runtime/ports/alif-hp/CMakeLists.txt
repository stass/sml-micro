# SPDX-License-Identifier: BSD-2-Clause
#
# The Alif DevKit's HP core build: the runtime archive as toolchain.cmake
# builds it for the Cortex-M55-HP under each of the three dispatch
# strategies, with the link check on each; the port library and its
# firmware, linked into ITCM and DTCM, built and checked only, never run
# here; and the port's build checks, each with its seed.  Configured by the
# top-level Makefile's check-alif-hp with toolchain.cmake and
# SMLM_PORT=alif-hp.

if(SMLM_NO_FPU OR SMLM_NO_FPU_DP OR SMLM_PORT_SHARED_WORDS)
	message(FATAL_ERROR "The HP core has an FPU of double precision and "
	    "exclusive access: configure with ports/alif-hp/toolchain.cmake, "
	    "which sets none of SMLM_NO_FPU, SMLM_NO_FPU_DP and "
	    "SMLM_PORT_SHARED_WORDS")
endif()

# The core builds every strategy; one the compiler stops building for it
# is a failure here, not a strategy quietly left out.
if(NOT smlm_dispatch_offered STREQUAL SMLM_DISPATCH_STRATEGIES)
	message(FATAL_ERROR "${CMAKE_C_COMPILER} builds only "
	    "${smlm_dispatch_offered} of the dispatch strategies "
	    "${SMLM_DISPATCH_STRATEGIES} for the Cortex-M55")
endif()

# The core computes both float formats in hardware, so the link check
# admits no floating-point helper.
set(SMLM_SANITIZE OFF)
include(${PROJECT_SOURCE_DIR}/test/link_check.cmake)

set(SMLM_ARM_RUNTIMES "" CACHE PATH
    "The multilib directory of Arm's toolchain for embedded for this core: \
lib/clang-runtimes/arm-none-eabi/armv8.1m.main_hard_fpdp_nomve_unaligned")
foreach(library libclang_rt.builtins.a libc.a)
	if(NOT EXISTS "${SMLM_ARM_RUNTIMES}/lib/${library}")
		message(FATAL_ERROR "The HP firmware links ${library} from Arm "
		    "Toolchain for Embedded: set SMLM_ARM_RUNTIMES to its "
		    "multilib directory armv8.1m.main_hard_fpdp_nomve_unaligned; "
		    "\"${SMLM_ARM_RUNTIMES}/lib/${library}\" does not exist")
	endif()
endforeach()

# CMSIS-Core, unpacked by make fetch after its hash matched the pin: only
# its headers are compiled, and the port supplies the device header they
# ask for (alif_hp.h).
set(SMLM_CMSIS "" CACHE PATH "CMSIS_6 as make fetch unpacked it")
set(smlm_cmsis_core ${SMLM_CMSIS}/CMSIS/Core/Include)
if(NOT EXISTS "${smlm_cmsis_core}/core_cm55.h")
	message(FATAL_ERROR "The HP firmware compiles CMSIS-Core's headers: "
	    "set SMLM_CMSIS to the directory make fetch unpacked it into")
endif()

get_filename_component(smlm_compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(SMLM_LLD NAMES ld.lld HINTS ${smlm_compiler_dir} REQUIRED)
find_program(SMLM_OBJCOPY NAMES llvm-objcopy HINTS ${smlm_compiler_dir}
    REQUIRED)

# The port library: startup, with the port's freestanding flags.
# CMSIS-Core's headers reach the port's sources and its firmware, never
# the runtime.
add_library(smlm_alif_hp STATIC startup.c)
target_compile_options(smlm_alif_hp PRIVATE ${SMLM_FREESTANDING}
    -ffunction-sections -fdata-sections)
target_include_directories(smlm_alif_hp SYSTEM PUBLIC ${smlm_cmsis_core})
target_include_directories(smlm_alif_hp PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(smlm_alif_hp PUBLIC smlm_run_lines)

# The run's frame: the console, its counter, the receive of the runner's
# line and the frame over them, with the run format's shared lines.  A
# variant of it per seed of the receive (receive.c).
foreach(variant IN ITEMS plain SEED_NO_BOUND SEED_LINE_UNCHECKED)
	add_library(smlm_alif_hp_run_${variant} STATIC console.c receive.c
	    run.c)
	target_compile_options(smlm_alif_hp_run_${variant} PRIVATE
	    ${SMLM_FREESTANDING} -ffunction-sections -fdata-sections)
	target_link_libraries(smlm_alif_hp_run_${variant} PUBLIC smlm_alif_hp)
	if(NOT variant STREQUAL plain)
		target_compile_definitions(smlm_alif_hp_run_${variant} PRIVATE
		    SMLM_ALIF_HP_${variant})
	endif()
endforeach()

# A firmware: its sources over the libraries given, linked with nothing
# implicit (the builtins give the run-time ABI helpers, the C library the
# memory functions alone), by the memory script and the sections script;
# and its load image, the ELF's loadable bytes from the base of ITCM, as
# the binary a debugger writes or a boot entry names.
function(smlm_alif_hp_firmware name)
	cmake_parse_arguments(PARSE_ARGV 1 arg "" "" "SOURCES;LIBRARIES")
	add_executable(${name} ${arg_SOURCES})
	target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING}
	    -ffunction-sections -fdata-sections)
	target_include_directories(${name} SYSTEM PRIVATE ${smlm_cmsis_core})
	target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
	target_link_libraries(${name} PRIVATE ${arg_LIBRARIES}
	    ${SMLM_ARM_RUNTIMES}/lib/libc.a
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
	target_link_options(${name} PRIVATE -nostdlib --ld-path=${SMLM_LLD}
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/alif_hp.ld
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/alif_hp_sections.ld
	    -Wl,--gc-sections -Wl,--orphan-handling=error
	    -Wl,-Map,$<TARGET_FILE:${name}>.map)
	set_target_properties(${name} PROPERTIES SUFFIX .elf LINK_DEPENDS
	    "${CMAKE_CURRENT_SOURCE_DIR}/alif_hp.ld;${CMAKE_CURRENT_SOURCE_DIR}/alif_hp_sections.ld")
	add_custom_command(TARGET ${name} POST_BUILD
	    COMMAND ${SMLM_OBJCOPY} -O binary $<TARGET_FILE:${name}>
	    ${CMAKE_CURRENT_BINARY_DIR}/${name}.bin
	    BYPRODUCTS ${CMAKE_CURRENT_BINARY_DIR}/${name}.bin)
endfunction()

# The park image, the boot entry of a board set up for test runs: its own
# vector table and loop, with no startup and no library.
smlm_alif_hp_firmware(alif_hp_park SOURCES park.c)
target_link_options(alif_hp_park PRIVATE -Wl,--entry=smlm_alif_hp_park)

# The skeleton firmware: startup's reset path, then a record of it that a
# debugger reads.
smlm_alif_hp_firmware(alif_hp_skeleton SOURCES skeleton.c
    LIBRARIES smlm_alif_hp)
target_link_options(alif_hp_skeleton PRIVATE -Wl,--entry=smlm_alif_hp_reset)

# The clock probe, a bring-up firmware of the port's test set and never
# shipped: startup's reset path, then the system counter's count, rate,
# compare, interrupt and sleep, recorded in DTCM for a debugger to save.
smlm_alif_hp_firmware(alif_hp_probe_clock SOURCES probe_clock.c
    LIBRARIES smlm_alif_hp)
target_link_options(alif_hp_probe_clock PRIVATE
    -Wl,--entry=smlm_alif_hp_reset)

# The universal timer probe, of the same set: one channel's counter, rate,
# compare, its request lines, interrupt and sleep.
smlm_alif_hp_firmware(alif_hp_probe_utimer SOURCES probe_utimer.c
    LIBRARIES smlm_alif_hp)
target_link_options(alif_hp_probe_utimer PRIVATE
    -Wl,--entry=smlm_alif_hp_reset)

# A test firmware for the board runner, over one of the frame's variants.
# Its build identifier is the first word of the SHA-256 of its name, as the
# other boards' firmware's, written beside the ELF as ELF.build for the
# runner.
function(smlm_alif_hp_test_firmware name)
	cmake_parse_arguments(PARSE_ARGV 1 arg "" "SOURCE;FRAME;ENTRY" "DEFINITIONS")
	string(SHA256 build ${name})
	string(SUBSTRING ${build} 0 8 build)
	smlm_alif_hp_firmware(${name} SOURCES ${arg_SOURCE}
	    LIBRARIES smlm_alif_hp_run_${arg_FRAME})
	target_compile_definitions(${name} PRIVATE
	    SMLM_ALIF_HP_BUILD=0x${build}u ${arg_DEFINITIONS})
	target_link_options(${name} PRIVATE -Wl,--entry=${arg_ENTRY})
	file(GENERATE OUTPUT $<TARGET_FILE:${name}>.build CONTENT "${build}\n")
endfunction()

# The run frame's firmware (test_frame.c), one per seed of the receive, and
# one that puts a constant in the load token's place.
smlm_alif_hp_test_firmware(alif_hp_frame SOURCE test_frame.c FRAME plain
    ENTRY smlm_alif_hp_reset)
foreach(variant IN ITEMS SEED_NO_BOUND SEED_LINE_UNCHECKED)
	string(TOLOWER alif_hp_frame_${variant} name)
	smlm_alif_hp_test_firmware(${name} SOURCE test_frame.c FRAME ${variant}
	    ENTRY smlm_alif_hp_reset)
endforeach()
smlm_alif_hp_test_firmware(alif_hp_frame_seed_token SOURCE test_frame.c
    FRAME plain ENTRY smlm_alif_hp_reset
    DEFINITIONS SMLM_ALIF_HP_SEED_TOKEN)

# The start's two firmwares (test_start.c), whose vector tables name
# different entries and different stacks.
smlm_alif_hp_test_firmware(alif_hp_start SOURCE test_start.c FRAME plain
    ENTRY smlm_alif_hp_start_entry
    DEFINITIONS SMLM_ALIF_HP_START_SLED=0 SMLM_ALIF_HP_START_BELOW=2)
smlm_alif_hp_test_firmware(alif_hp_start_moved SOURCE test_start.c FRAME plain
    ENTRY smlm_alif_hp_start_entry
    DEFINITIONS SMLM_ALIF_HP_START_SLED=64 SMLM_ALIF_HP_START_BELOW=34)

# No code stores to the MRAM range through a constant address
# (store_check.rb), in any archive or firmware of the build but the seeds.
# Its seeds: a library whose two functions store a word and a double to
# MRAM, built with movw and movt and again with literal pools, each
# refused for both.
add_test(NAME alif_hp_store_check COMMAND ${SMLM_RUBY}
    ${CMAKE_CURRENT_SOURCE_DIR}/store_check.rb ${CMAKE_OBJDUMP}
    --build ${CMAKE_BINARY_DIR} alif_hp_seed_)
foreach(variant IN ITEMS movt literal)
	add_library(alif_hp_seed_store_${variant} STATIC seed_mram_store.c)
	target_compile_options(alif_hp_seed_store_${variant} PRIVATE
	    ${SMLM_FREESTANDING})
	add_test(NAME alif_hp_seed_store_${variant} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_SOURCE_DIR}/store_check.rb ${CMAKE_OBJDUMP}
	    $<TARGET_FILE:alif_hp_seed_store_${variant}>)
	set_tests_properties(alif_hp_seed_store_${variant} PROPERTIES
	    PASS_REGULAR_EXPRESSION
	    "smlm_alif_hp_seed_store at 0x[0-9a-f]+: str[^ ]* stores through .*smlm_alif_hp_seed_store_double at 0x[0-9a-f]+: vstr[^ ]* stores through")
endforeach()
target_compile_options(alif_hp_seed_store_literal PRIVATE -mno-movt)

# The build reads no header from outside its named inputs
# (include_check.rb), so no file of Alif's device pack: the allowed roots
# are the runtime's sources, CMSIS-Core's headers, the compiler's own
# headers and the generated sources.  Every target but the seeds is
# checked.  Its seed: a library whose source includes a stand-in header
# from a directory outside those roots, refused.
execute_process(COMMAND ${CMAKE_C_COMPILER} -print-resource-dir
    OUTPUT_VARIABLE smlm_resource_dir OUTPUT_STRIP_TRAILING_WHITESPACE
    COMMAND_ERROR_IS_FATAL ANY)
set(smlm_include_roots ${PROJECT_SOURCE_DIR}/include ${PROJECT_SOURCE_DIR}/src
    ${PROJECT_SOURCE_DIR}/test ${CMAKE_CURRENT_SOURCE_DIR}
    ${smlm_cmsis_core} ${smlm_resource_dir} ${PROJECT_BINARY_DIR}/gen)
add_test(NAME alif_hp_include_check COMMAND ${SMLM_RUBY}
    ${CMAKE_CURRENT_SOURCE_DIR}/include_check.rb ${CMAKE_MAKE_PROGRAM}
    ${CMAKE_BINARY_DIR} --except alif_hp_seed_ ${smlm_include_roots})
set(smlm_seed_pack ${CMAKE_BINARY_DIR}/seed_pack)
file(WRITE ${smlm_seed_pack}/soc.h
    "/* An empty stand-in for a header of a device pack. */\n")
add_library(alif_hp_seed_pack_include STATIC seed_pack_include.c)
target_compile_options(alif_hp_seed_pack_include PRIVATE ${SMLM_FREESTANDING})
target_include_directories(alif_hp_seed_pack_include PRIVATE ${smlm_seed_pack})
add_test(NAME alif_hp_seed_pack_include COMMAND ${SMLM_RUBY}
    ${CMAKE_CURRENT_SOURCE_DIR}/include_check.rb ${CMAKE_MAKE_PROGRAM}
    ${CMAKE_BINARY_DIR} --only alif_hp_seed_pack_include ${smlm_include_roots})
set_tests_properties(alif_hp_seed_pack_include PROPERTIES
    PASS_REGULAR_EXPRESSION "reads [^ ]*/seed_pack/soc.h, outside the build's allowed include roots")
