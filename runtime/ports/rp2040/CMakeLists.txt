# SPDX-License-Identifier: BSD-2-Clause
#
# The RP2040's build: the runtime archive as toolchain.cmake builds it for
# the Cortex-M0+, with the link check on it and the refusal of the shared
# words' assertion; the stage 2 the boot ROM runs from flash; and the one
# firmware, which qualifies the floating-point helpers the archive links, on
# QEMU.  Configured by the top-level Makefile's check-rp2040 with
# toolchain.cmake, SMLM_PORT=rp2040 and the pico-sdk that make fetch
# verified.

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

# pico-sdk, unpacked by make fetch after its hash matched the pin.  Only
# named files of it are compiled; none of its CMake runs.
set(SMLM_PICO_SDK "" CACHE PATH "pico-sdk as make fetch unpacked it")
if(NOT IS_DIRECTORY "${SMLM_PICO_SDK}/src/rp2040")
	message(FATAL_ERROR "The RP2040's build compiles parts of pico-sdk: "
	    "set SMLM_PICO_SDK to the directory make fetch unpacked it into; "
	    "\"${SMLM_PICO_SDK}/src/rp2040\" does not exist")
endif()

# pico-sdk's headers include two files its CMake would generate: the
# configuration header, which this port supplies (sdk/), and the version
# header, made here from the SDK's own template with the version the
# fetched tree states, read as data from its pico_sdk_version.cmake.
file(READ ${SMLM_PICO_SDK}/pico_sdk_version.cmake version_text)
foreach(part MAJOR MINOR REVISION)
	if(NOT version_text MATCHES "set\\(PICO_SDK_VERSION_${part} ([0-9]+)\\)")
		message(FATAL_ERROR "${SMLM_PICO_SDK}/pico_sdk_version.cmake "
		    "states no PICO_SDK_VERSION_${part}")
	endif()
	set(PICO_SDK_VERSION_${part} ${CMAKE_MATCH_1})
endforeach()
set(PICO_SDK_VERSION_STRING
    "${PICO_SDK_VERSION_MAJOR}.${PICO_SDK_VERSION_MINOR}.${PICO_SDK_VERSION_REVISION}")
configure_file(
    ${SMLM_PICO_SDK}/src/common/pico_base_headers/include/pico/version.h.in
    ${CMAKE_CURRENT_BINARY_DIR}/sdk/pico/version.h)
set(smlm_pico_sdk_includes
    ${CMAKE_CURRENT_SOURCE_DIR}/sdk
    ${CMAKE_CURRENT_BINARY_DIR}/sdk
    ${SMLM_PICO_SDK}/src/boards/include
    ${SMLM_PICO_SDK}/src/common/pico_base_headers/include
    ${SMLM_PICO_SDK}/src/rp2040/hardware_regs/include
    ${SMLM_PICO_SDK}/src/rp2040/pico_platform/include
    ${SMLM_PICO_SDK}/src/rp2_common/pico_platform_common/include
    ${SMLM_PICO_SDK}/src/rp2_common/pico_platform_compiler/include
    ${SMLM_PICO_SDK}/src/rp2_common/pico_platform_panic/include
    ${SMLM_PICO_SDK}/src/rp2_common/pico_platform_sections/include)

# The stage 2: the boot ROM copies the first 256 bytes of flash into SRAM
# and runs them only when their CRC-32 holds; they set up the flash for
# execute-in-place and enter the firmware.  pico-sdk's source, which the
# board header points at the W25Q080's, is assembled and linked by the
# SDK's linker script, which places it where the boot ROM runs it and
# refuses code longer than 252 bytes.  The port's generator (stage2.rb)
# pads it and appends the CRC, and its test compares the block with the one
# pico-sdk's own tool made (stage2_w25q080.hex).
enable_language(ASM)
get_filename_component(smlm_compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(SMLM_LLD NAMES ld.lld HINTS ${smlm_compiler_dir} REQUIRED)
find_program(SMLM_OBJCOPY NAMES llvm-objcopy HINTS ${smlm_compiler_dir}
    REQUIRED)
set(stage2_dir ${SMLM_PICO_SDK}/src/rp2040/boot_stage2)
add_executable(stage2 ${stage2_dir}/compile_time_choice.S)
target_include_directories(stage2 SYSTEM PRIVATE ${smlm_pico_sdk_includes}
    ${stage2_dir}/include ${stage2_dir}/asminclude)
target_link_options(stage2 PRIVATE -nostdlib --ld-path=${SMLM_LLD}
    -Wl,-T,${stage2_dir}/boot_stage2.ld)
set_target_properties(stage2 PROPERTIES SUFFIX .elf LINKER_LANGUAGE C
    LINK_DEPENDS ${stage2_dir}/boot_stage2.ld)
add_custom_command(OUTPUT stage2_code.bin
    COMMAND ${SMLM_OBJCOPY} -O binary $<TARGET_FILE:stage2> stage2_code.bin
    DEPENDS stage2 VERBATIM)
add_custom_command(OUTPUT stage2_block.bin
    COMMAND ${SMLM_RUBY} ${CMAKE_CURRENT_SOURCE_DIR}/stage2.rb
        stage2_code.bin stage2_block.bin
    DEPENDS stage2_code.bin ${CMAKE_CURRENT_SOURCE_DIR}/stage2.rb VERBATIM)
add_custom_target(stage2_block ALL DEPENDS stage2_block.bin)
add_test(NAME stage2 COMMAND ${SMLM_RUBY}
    ${CMAKE_CURRENT_SOURCE_DIR}/test_stage2.rb
    ${CMAKE_CURRENT_BINARY_DIR}/stage2_block.bin)
# The qualification of those helpers: a firmware for QEMU's microbit
# machine, a Cortex-M0 of the same Armv6-M instruction set, linked with the
# run-time library this port links (SMLM_ARM_RUNTIMES, the multilib's
# directory).  It applies each listed helper to the float vectors of its
# step (smlm_float_helper_vectors.h, generated from them and the list) and
# ends with status 0 when every result matches.  Its seeded build, whose
# results stand for a helper that flushes subnormals, must end with status
# 1.  A line of the list marked qualified states the number of vectors the
# generator gives its helper, which the generator checks.
find_program(SMLM_LLD NAMES ld.lld REQUIRED)
find_program(SMLM_QEMU NAMES qemu-system-arm REQUIRED)
set(SMLM_ARM_RUNTIMES "" CACHE PATH
    "The multilib directory of Arm's toolchain for embedded for this core: \
lib/clang-runtimes/arm-none-eabi/armv6m_soft_nofp_size")
foreach(library libclang_rt.builtins.a libc.a)
	if(NOT EXISTS "${SMLM_ARM_RUNTIMES}/lib/${library}")
		message(FATAL_ERROR "The qualification firmware links "
		    "${library} from Arm's toolchain for embedded: set "
		    "SMLM_ARM_RUNTIMES to its multilib directory for Armv6-M "
		    "with no FPU, <toolchain>/lib/clang-runtimes/arm-none-eabi/"
		    "armv6m_soft_nofp_size; "
		    "\"${SMLM_ARM_RUNTIMES}/lib/${library}\" does not exist")
	endif()
endforeach()

set(helper_vectors_dir ${CMAKE_CURRENT_BINARY_DIR}/gen/float_helpers)
add_custom_command(
    OUTPUT ${helper_vectors_dir}/smlm_float_helper_vectors.h
    COMMAND ${SMLM_RUBY} ${smlm_root}/tools/gen/float_helper_vectors.rb
        ${SMLM_FLOAT_HELPERS} ${helper_vectors_dir}
    DEPENDS ${smlm_tables_inputs} ${SMLM_FLOAT_HELPERS}
        ${smlm_root}/spec/isa/samples.rb
        ${smlm_root}/spec/isa/float_vectors.rb
        ${smlm_root}/spec/isa/float_vectors.txt
    COMMENT "Generating the float helpers' vectors"
    VERBATIM)

# The firmware links nothing implicitly: the linker script places every
# section and asserts the writable ones empty, the builtins give the
# helpers, and the C library the memory functions alone.
set(qualify_builds qualify_float_helpers qualify_float_helpers_seed_flush)
foreach(build IN LISTS qualify_builds)
	add_executable(${build} qualify_float_helpers.c
	    ${helper_vectors_dir}/smlm_float_helper_vectors.h)
	target_compile_options(${build} PRIVATE ${SMLM_FREESTANDING})
	target_include_directories(${build} PRIVATE ${helper_vectors_dir})
	target_link_libraries(${build} PRIVATE
	    ${SMLM_ARM_RUNTIMES}/lib/libc.a
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
	target_link_options(${build} PRIVATE -nostdlib --ld-path=${SMLM_LLD}
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/microbit.ld -Wl,--gc-sections)
	set_target_properties(${build} PROPERTIES SUFFIX .elf
	    LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/microbit.ld)
endforeach()
target_compile_definitions(qualify_float_helpers_seed_flush PRIVATE
    SMLM_QUALIFY_SEED_FLUSH)

set(qualify_statuses 0 1)
foreach(build status IN ZIP_LISTS qualify_builds qualify_statuses)
	add_test(NAME qemu_${build} COMMAND ${SMLM_RUBY}
	    ${PROJECT_SOURCE_DIR}/ports/an547/qemu_run.rb --qemu ${SMLM_QEMU}
	    --machine microbit --timeout 60 --expect-status ${status}
	    --log ${CMAKE_CURRENT_BINARY_DIR}/${build}.log
	    $<TARGET_FILE:${build}>)
endforeach()
