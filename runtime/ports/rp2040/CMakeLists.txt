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

# TinyUSB, the console's USB device stack, in the same way.
set(SMLM_TINYUSB "" CACHE PATH "TinyUSB as make fetch unpacked it")
if(NOT IS_DIRECTORY "${SMLM_TINYUSB}/src/device")
	message(FATAL_ERROR "The RP2040's build needs TinyUSB: set "
	    "SMLM_TINYUSB to the directory make fetch unpacked it into; "
	    "\"${SMLM_TINYUSB}/src/device\" does not exist")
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

# The qualification of those helpers, by the firmware the M-profile ports
# share, on QEMU's microbit machine, a Cortex-M0 of the same Armv6-M
# instruction set.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/qualify_float_helpers.cmake)
smlm_qualify_float_helpers(MACHINE microbit
    MEMORY ${CMAKE_CURRENT_SOURCE_DIR}/microbit.ld
    MULTILIB armv6m_soft_nofp_size)

# The firmware: startup (startup.c, rp2040.ld) and pico-sdk's PLL and clock
# drivers, compiled from the fetched tree with the port's configuration
# header.  The include path holds the SDK's register, structure and driver
# headers the port uses and no flash or boot ROM header, so no firmware
# source can name a flash routine; firmware_check.rb refuses one in the link
# too.
find_program(SMLM_LLVM_OBJDUMP NAMES llvm-objdump HINTS ${smlm_compiler_dir}
    REQUIRED)
find_program(SMLM_LLVM_NM NAMES llvm-nm HINTS ${smlm_compiler_dir} REQUIRED)
set(smlm_rp2040_sdk_drivers base clocks gpio irq pll resets sync
    sync_spin_lock xosc)
# pico-sdk's base headers include two headers of a C library, assert.h and
# sys/cdefs.h; they come from the C library of the run-time library, whose
# memory functions the firmware links.  With NDEBUG and the SDK's parameter
# assertions off, nothing else of it is called.
set(smlm_rp2040_includes ${smlm_pico_sdk_includes}
    ${SMLM_PICO_SDK}/src/rp2040/hardware_structs/include
    ${SMLM_PICO_SDK}/src/common/pico_util/include
    ${SMLM_ARM_RUNTIMES}/include ${SMLM_ARM_RUNTIMES}/../include)
foreach(driver IN LISTS smlm_rp2040_sdk_drivers)
	list(APPEND smlm_rp2040_includes
	    ${SMLM_PICO_SDK}/src/rp2_common/hardware_${driver}/include)
endforeach()
set(smlm_rp2040_sdk_sources
    ${SMLM_PICO_SDK}/src/rp2_common/hardware_clocks/clocks.c
    ${SMLM_PICO_SDK}/src/rp2_common/hardware_pll/pll.c)
# The SDK's own code is compiled as its authors wrote it, without the
# project's warnings.
set_source_files_properties(${smlm_rp2040_sdk_sources} PROPERTIES
    COMPILE_OPTIONS "-w")

# One port library per startup: the plain one and four seeds, each named
# by its definition: phase 1 hanging after arming, before the crystal's
# start; the guard set up with the MPU left disabled; and, refused by the
# link check, phase 1 calling code that is not in SRAM yet and reset
# linked into SRAM.
set(smlm_rp2040_variants plain early_hang guard_off boot_call
    reset_in_sram)
foreach(variant IN LISTS smlm_rp2040_variants)
	add_library(smlm_rp2040_${variant} STATIC startup.c
	    ${smlm_rp2040_sdk_sources})
	target_compile_options(smlm_rp2040_${variant} PRIVATE
	    ${SMLM_FREESTANDING} -ffunction-sections -fdata-sections)
	target_link_libraries(smlm_rp2040_${variant} PUBLIC smlm_run_lines)
	target_include_directories(smlm_rp2040_${variant} SYSTEM PUBLIC
	    ${smlm_rp2040_includes})
	target_include_directories(smlm_rp2040_${variant} PUBLIC
	    ${CMAKE_CURRENT_SOURCE_DIR})
	if(NOT variant STREQUAL "plain")
		string(TOUPPER ${variant} seed)
		target_compile_definitions(smlm_rp2040_${variant} PRIVATE
		    SMLM_RP2040_SEED_${seed})
	endif()
endforeach()

# The USB console and the frame of a run on it, over TinyUSB: its device
# half, its console class and its RP2040 controller driver, compiled as its
# authors wrote them with the port's tusb_config.h.
set(smlm_rp2040_tinyusb_sources
    ${SMLM_TINYUSB}/src/tusb.c
    ${SMLM_TINYUSB}/src/common/tusb_fifo.c
    ${SMLM_TINYUSB}/src/device/usbd.c
    ${SMLM_TINYUSB}/src/device/usbd_control.c
    ${SMLM_TINYUSB}/src/class/cdc/cdc_device.c
    ${SMLM_TINYUSB}/src/portable/raspberrypi/rp2040/dcd_rp2040.c
    ${SMLM_TINYUSB}/src/portable/raspberrypi/rp2040/rp2040_usb.c
    # The chip's revision, which the controller driver asks for.
    ${SMLM_PICO_SDK}/src/rp2040/pico_platform/platform.c)
set_source_files_properties(${smlm_rp2040_tinyusb_sources} PROPERTIES
    COMPILE_OPTIONS "-w")
add_library(smlm_rp2040_console STATIC console.c run.c
    ${smlm_rp2040_tinyusb_sources})
target_compile_options(smlm_rp2040_console PRIVATE ${SMLM_FREESTANDING}
    -ffunction-sections -fdata-sections)
target_include_directories(smlm_rp2040_console SYSTEM PRIVATE
    ${SMLM_TINYUSB}/src ${SMLM_TINYUSB}/src/portable/raspberrypi/rp2040
    ${SMLM_PICO_SDK}/src/common/pico_usb_reset_interface_headers/include
    ${SMLM_PICO_SDK}/src/rp2_common/hardware_timer/include)
target_link_libraries(smlm_rp2040_console PUBLIC smlm_rp2040_plain)
target_link_options(smlm_rp2040_console INTERFACE
    -Wl,--wrap=dcd_event_handler)

# A firmware: source over a port library, with the stage 2 at its start,
# linked with nothing implicit (the builtins give the run-time ABI helpers,
# the C library the memory functions alone), and any further arguments its
# definitions.  Its build identifier is the first word of the SHA-256 of its
# name, as the other boards' firmware's, written beside the ELF as ELF.build
# for the runner.  Its stack is 4 KB unless its SMLM_STACK_BYTES property
# says otherwise.  Its link check runs as a test.
function(smlm_rp2040_link name source port deadline_us)
	string(SHA256 build ${name})
	string(SUBSTRING ${build} 0 8 build)
	add_executable(${name} ${source} stage2_block.c)
	target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING}
	    --embed-dir=${CMAKE_CURRENT_BINARY_DIR})
	target_compile_definitions(${name} PRIVATE SMLM_RP2040_BUILD=0x${build}u
	    SMLM_RP2040_RUN_DEADLINE_US=${deadline_us}u ${ARGN})
	add_dependencies(${name} stage2_block)
	target_link_libraries(${name} PRIVATE smlm_rp2040_${port}
	    ${SMLM_ARM_RUNTIMES}/lib/libc.a
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
	target_link_options(${name} PRIVATE -nostdlib --ld-path=${SMLM_LLD}
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/rp2040.ld -Wl,--gc-sections
	    -Wl,--orphan-handling=error
	    -Wl,-Map,$<TARGET_FILE:${name}>.map
	    -Wl,--defsym=SMLM_RP2040_STACK_BYTES=$<IF:$<BOOL:$<TARGET_PROPERTY:${name},SMLM_STACK_BYTES>>,$<TARGET_PROPERTY:${name},SMLM_STACK_BYTES>,4096>)
	set_target_properties(${name} PROPERTIES SUFFIX .elf
	    LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/rp2040.ld)
	file(GENERATE OUTPUT $<TARGET_FILE:${name}>.build CONTENT "${build}\n")
	add_test(NAME firmware_check_${name} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_SOURCE_DIR}/firmware_check.rb --report
	    --indirect ${CMAKE_CURRENT_SOURCE_DIR}/indirect_calls.txt
	    ${SMLM_LLVM_OBJDUMP} ${SMLM_LLVM_NM} $<TARGET_FILE:${name}>)
endfunction()

# test_seeds.c built for one case.  The run deadline is three seconds, so a
# healthy firmware reaches BOOTSEL soon after.
function(smlm_rp2040_firmware name case port)
	smlm_rp2040_link(${name} test_seeds.c ${port} 3000000
	    SMLM_RP2040_CASE_${case} ${ARGN})
endfunction()

foreach(case IN ITEMS healthy hang handler_hang fault guard below_sram clocks)
	smlm_rp2040_firmware(rp2040_${case} ${case} plain)
endforeach()
smlm_rp2040_firmware(rp2040_fault_aligned fault plain SMLM_RP2040_ALIGNED)
smlm_rp2040_firmware(rp2040_early_hang healthy early_hang)
smlm_rp2040_firmware(rp2040_seed_guard_off guard guard_off)

# The console's firmware: its deadline leaves the runner half a minute from
# the load to the end line.
smlm_rp2040_link(rp2040_console test_console.c console 30000000)

# Firmware the link check refuses, each with the finding its test expects.
# The overrun firmware, its seed on a stack above check words and the flash
# probe also run on the board; the others are seeds of the check alone.
function(smlm_rp2040_refused name finding)
	set_tests_properties(firmware_check_${name} PROPERTIES
	    PASS_REGULAR_EXPRESSION "${finding}")
endfunction()

smlm_rp2040_firmware(rp2040_overrun overrun plain)
smlm_rp2040_refused(rp2040_overrun "stack_bound: recursion")
smlm_rp2040_firmware(rp2040_overrun_above overrun_above plain)
smlm_rp2040_refused(rp2040_overrun_above
    "stack_bound: call_on_stack: a write to sp")
# Its calls into the boot ROM's flash routines are what refuse it.
smlm_rp2040_firmware(rp2040_flash_probe flash_probe plain)
smlm_rp2040_refused(rp2040_flash_probe
    "stack_bound: flash_probe: an indirect call")
smlm_rp2040_firmware(rp2040_seed_small_stack healthy plain)
set_target_properties(rp2040_seed_small_stack PROPERTIES SMLM_STACK_BYTES 64)
smlm_rp2040_refused(rp2040_seed_small_stack
    "stack_bound: the deepest path takes")
smlm_rp2040_firmware(rp2040_seed_flash_routine healthy plain)
target_sources(rp2040_seed_flash_routine PRIVATE seed_flash_routine.c)
smlm_rp2040_refused(rp2040_seed_flash_routine
    "no_flash_routine: the firmware links flash_range_erase")
smlm_rp2040_firmware(rp2040_seed_boot_call healthy boot_call)
smlm_rp2040_refused(rp2040_seed_boot_call
    "boot_calls: smlm_rp2040_reset calls clock_get_hz")
smlm_rp2040_firmware(rp2040_seed_reset_in_sram healthy reset_in_sram)
smlm_rp2040_refused(rp2040_seed_reset_in_sram
    "boot_calls: the reset vector names smlm_rp2040_reset")
