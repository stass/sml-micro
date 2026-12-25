# SPDX-License-Identifier: BSD-2-Clause
#
# The RP2040's build: the runtime archive as toolchain.cmake builds it for
# the Cortex-M0+, with the link check on it and the refusal of the shared
# words' assertion; the stage 2 the boot ROM runs from flash; the firmware
# that qualifies the floating-point helpers the archive links, on QEMU; and
# the board's firmware, each checked by its stack bound and its link check.  Configured by the top-level Makefile's check-rp2040 with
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

# The code that a running program reaches lies in SRAM, which a program's memory
# then lacks, so all of the runtime but the interpreter's loop is compiled for
# size, here and as the IR that the stack bound reads.
get_target_property(smlm_rp2040_small smlmicro SOURCES)
list(FILTER smlm_rp2040_small EXCLUDE REGEX "/interp\\.c$")
foreach(directory IN ITEMS ${CMAKE_SOURCE_DIR} ${CMAKE_CURRENT_SOURCE_DIR})
	set_property(SOURCE ${smlm_rp2040_small} DIRECTORY ${directory}
	    APPEND PROPERTY COMPILE_OPTIONS -Os)
endforeach()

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
	    ${SMLM_FREESTANDING})
	target_link_libraries(smlm_rp2040_${variant} PUBLIC smlm_run_lines)
	target_include_directories(smlm_rp2040_${variant} SYSTEM PUBLIC
	    ${smlm_rp2040_includes})
	target_include_directories(smlm_rp2040_${variant} PUBLIC
	    ${CMAKE_CURRENT_SOURCE_DIR} ${PROJECT_SOURCE_DIR}/include)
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
    COMPILE_OPTIONS "-w;-Os")
add_library(smlm_rp2040_console STATIC console.c run.c
    ${smlm_rp2040_tinyusb_sources})
target_compile_options(smlm_rp2040_console PRIVATE ${SMLM_FREESTANDING})
target_include_directories(smlm_rp2040_console SYSTEM PRIVATE
    ${SMLM_TINYUSB}/src ${SMLM_TINYUSB}/src/portable/raspberrypi/rp2040
    ${SMLM_PICO_SDK}/src/common/pico_usb_reset_interface_headers/include
    ${SMLM_PICO_SDK}/src/rp2_common/hardware_timer/include)
target_link_libraries(smlm_rp2040_console PUBLIC smlm_rp2040_plain)
target_link_options(smlm_rp2040_console INTERFACE
    -Wl,--wrap=dcd_event_handler)

smlm_need_kinds("the tables of the RP2040's boards")

# The engine on the board: the runtime with the port's clock, alarm, idle
# and shared words, over the console.  The seeds: a passed time that is
# armed with no test of the clock after, a match taken for the time itself,
# whatever its lap, a sleep that nothing bounds before the next feed, and an
# engine that hangs in its clock.  The next two have a test device interrupt inside the stop's exchange,
# and the second of them has the exchange leave interrupts on.  The last two are of
# the color LED's generator: pulses too short, and a latch time cut.
foreach(variant IN ITEMS engine passed_unseen lap_unseen sleep_unbounded
    engine_hang exchange_probed exchange_unmasked fast_pulses short_latch)
	add_library(smlm_rp2040_${variant} STATIC clock.c idle.c shared_words.c
	    pin.c input.c pwm.c analog.c color_led.c board_kb2040.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/analog_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/color_led.c)
	target_include_directories(smlm_rp2040_${variant} PUBLIC
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/ports/pins)
	# The drivers keep some bytes for each pin: the GPIOs and no more.
	target_compile_definitions(smlm_rp2040_${variant} PUBLIC SMLM_PINS=30)
	target_compile_options(smlm_rp2040_${variant} PRIVATE
	    ${SMLM_FREESTANDING})
	target_link_libraries(smlm_rp2040_${variant} PUBLIC
	    smlm_rp2040_console smlmicro smlm_kinds)
	if(NOT variant STREQUAL "engine")
		string(TOUPPER ${variant} seed)
		target_compile_definitions(smlm_rp2040_${variant} PRIVATE
		    SMLM_RP2040_SEED_${seed})
	endif()
endforeach()

# A firmware: source over a port library, with the stage 2 at its start,
# linked with nothing implicit (the builtins give the run-time ABI helpers,
# the C library the memory functions alone), and any further arguments its
# definitions.  Its build identifier is the first word of the SHA-256 of its
# name, as the other boards' firmware's, written beside the ELF as ELF.build
# for the runner.  Its stack is 4 KB unless its SMLM_STACK_BYTES property
# says otherwise.  Its link leaves the engine's arena at least 128 KiB, or
# what its SMLM_ARENA_BYTES property says.  What runs once stays in flash, as the
# port's list names it, unless its SMLM_ALL_IN_RAM property is set; the board's table
# does in every link.  Its link
# check runs as a test; its stack bound is smlm_rp2040_bound's.
set(smlm_rp2040_once ${CMAKE_CURRENT_BINARY_DIR}/once)
set(smlm_rp2040_once_none ${CMAKE_CURRENT_BINARY_DIR}/once_none)
foreach(part IN ITEMS once_code once_constants)
	file(CONFIGURE OUTPUT ${smlm_rp2040_once_none}/${part}.ld CONTENT "")
endforeach()
file(MAKE_DIRECTORY ${smlm_rp2040_once})
function(smlm_rp2040_link name source port deadline_us)
	string(SHA256 build ${name})
	string(SUBSTRING ${build} 0 8 build)
	add_executable(${name} ${source} stage2_block.c)
	target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING}
	    --embed-dir=${CMAKE_CURRENT_BINARY_DIR})
	target_compile_definitions(${name} PRIVATE SMLM_RP2040_BUILD=0x${build}u
	    SMLM_RP2040_RUN_DEADLINE_US=${deadline_us} ${ARGN})
	add_dependencies(${name} stage2_block)
	target_link_libraries(${name} PRIVATE smlm_rp2040_${port}
	    ${SMLM_ARM_RUNTIMES}/lib/libc.a
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
	target_link_options(${name} PRIVATE -nostdlib --ld-path=${SMLM_LLD}
	    -Wl,-L,$<IF:$<BOOL:$<TARGET_PROPERTY:${name},SMLM_ALL_IN_RAM>>,${smlm_rp2040_once_none},${smlm_rp2040_once}>
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/rp2040.ld -Wl,--gc-sections
	    -Wl,--orphan-handling=error
	    -Wl,-Map,$<TARGET_FILE:${name}>.map
	    -Wl,--defsym=SMLM_RP2040_STACK_BYTES=$<IF:$<BOOL:$<TARGET_PROPERTY:${name},SMLM_STACK_BYTES>>,$<TARGET_PROPERTY:${name},SMLM_STACK_BYTES>,4096>
	    -Wl,--defsym=SMLM_RP2040_ARENA_BYTES=$<IF:$<BOOL:$<TARGET_PROPERTY:${name},SMLM_ARENA_BYTES>>,$<TARGET_PROPERTY:${name},SMLM_ARENA_BYTES>,131072>)
	set_target_properties(${name} PROPERTIES SUFFIX .elf
	    LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/rp2040.ld;${smlm_rp2040_once}/once_code.ld;${smlm_rp2040_once}/once_constants.ld")
	file(GENERATE OUTPUT $<TARGET_FILE:${name}>.build CONTENT "${build}\n")
	add_test(NAME firmware_check_${name} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_SOURCE_DIR}/firmware_check.rb
	    ${SMLM_LLVM_OBJDUMP} ${SMLM_LLVM_NM} $<TARGET_FILE:${name}>
	    $<TARGET_FILE:${name}>.map
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a
	    $<$<BOOL:$<TARGET_PROPERTY:${name},SMLM_READY_MADE>>:${smlm_tables_dir}/smlm_slot.h>)
endfunction()

# The stack bound of a firmware (arm-m/stack_bound.rb), a build step.  With
# a finding, the bound must refuse the firmware for it: a test builds the
# bound and wants its text.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/stack_bound.cmake)
# What runs while a program does, and so lies in SRAM, is the engine's entry, the
# idle that a wake ends and the handlers; where the measurement runs a program with
# no engine, the interpreter's entry and what stands between two of its calls.  The
# pass of the ready-made firmware's loop between two runs may wait for flash.  So
# may the functions that write a trace: no bound on a stop is stated for an engine
# that traces.
set(smlm_rp2040_image MCPU cortex-m0plus VECTORS smlm_rp2040_vectors
    CODE .boot,.load,.text
    BOUNDARIES smlm_rp2040_sram_start,smlm_rp2040_stack_top)
set(smlm_rp2040_stack STACK smlm_rp2040_stack_limit,smlm_rp2040_stack_top)
set(smlm_rp2040_running RUNNING smlm_run,smlm_rp2040_idle_until
    SPARED smlm_trace_)
function(smlm_rp2040_bound name)
	set(bound ${smlm_rp2040_image} ${smlm_rp2040_stack} ONCE .load
	    RUNNING smlm_run,smlm_rp2040_idle_until,smlm_interpret,smlm_measure_between_calls
	    SPARED smlm_trace_)
	if(ARGC EQUAL 1)
		smlm_stack_bound(${name} ${bound})
		return()
	endif()
	smlm_stack_bound(${name} ${bound} SEED)
	add_test(NAME ${name}_stack COMMAND ${CMAKE_COMMAND}
	    --build ${CMAKE_BINARY_DIR} --target ${name}_stack)
	set_tests_properties(${name}_stack PROPERTIES
	    PASS_REGULAR_EXPRESSION "stack bound: ${ARGV1}")
endfunction()

# test_seeds.c built for one case.  The run deadline is three seconds, so a
# healthy firmware reaches BOOTSEL soon after.
function(smlm_rp2040_firmware name case port)
	smlm_rp2040_link(${name} test_seeds.c ${port} 3000000
	    SMLM_RP2040_CASE_${case} ${ARGN})
endfunction()

foreach(case IN ITEMS healthy hang handler_hang fault guard below_sram clocks)
	smlm_rp2040_firmware(rp2040_${case} ${case} plain)
	smlm_rp2040_bound(rp2040_${case})
endforeach()
smlm_rp2040_firmware(rp2040_fault_aligned fault plain SMLM_RP2040_ALIGNED)
smlm_rp2040_firmware(rp2040_early_hang healthy early_hang)
smlm_rp2040_firmware(rp2040_seed_guard_off guard guard_off)
foreach(name IN ITEMS fault_aligned early_hang seed_guard_off)
	smlm_rp2040_bound(rp2040_${name})
endforeach()

# The console's firmware: its deadline leaves the runner half a minute from
# the load to the end line.
smlm_rp2040_link(rp2040_console test_console.c console 30000000)
smlm_rp2040_bound(rp2040_console)

# A firmware of a test to the contract of the ports' shared tests
# (arm-m/port_test.h), over port_test_rp2040.c.  Its deadline leaves the
# long idle and the runner their time.
function(smlm_rp2040_port_test name test port)
	smlm_rp2040_link(rp2040_${name} port_test_rp2040.c ${port} 60000000
	    ${ARGN})
	target_sources(rp2040_${name} PRIVATE ${test}
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c)
	target_include_directories(rp2040_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(rp2040_${name} PRIVATE smlm_tables)
	smlm_rp2040_bound(rp2040_${name})
endfunction()
foreach(test IN ITEMS loop post)
	smlm_rp2040_port_test(${test}
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_${test}.c engine)
endforeach()
# The port's time and its long idle, with their seeds, for the board.
smlm_rp2040_port_test(clock test_clock.c engine)
smlm_rp2040_port_test(exchange test_clock.c exchange_probed
    SMLM_RP2040_EXCHANGE)
smlm_rp2040_port_test(seed_exchange_unmasked test_clock.c exchange_unmasked
    SMLM_RP2040_EXCHANGE)
foreach(seed IN ITEMS passed_unseen lap_unseen sleep_unbounded)
	smlm_rp2040_port_test(seed_${seed} test_clock.c ${seed})
endforeach()

# Every pin of the board's table through the driver, with its seed; and the same
# firmware with the Pico's table, which takes the place of the KB2040's.
set(pins ${PROJECT_SOURCE_DIR}/ports/arm-m/test_pins.c test_pin.c)
smlm_rp2040_port_test(pins "${pins}" engine)
smlm_rp2040_port_test(seed_wrong_pin "${pins}" engine SMLM_PINS_SEED_WRONG_PIN)
smlm_rp2040_port_test(pins_pico "${pins};board_pico.c" engine)

# The PWM outputs, each wave measured through its pad by a state machine, with
# the seeds of a high time one count off and of a period written while the wave
# runs.
smlm_rp2040_port_test(pwm test_pwm.c engine)
smlm_rp2040_port_test(seed_high_one_off "test_pwm.c;pwm.c" engine
    SMLM_RP2040_SEED_HIGH_ONE_OFF)
smlm_rp2040_port_test(seed_wave_at_once "test_pwm.c;pwm.c" engine
    SMLM_RP2040_SEED_WAVE_AT_ONCE)
# No engine runs in these: the room is the test's own.
set_target_properties(rp2040_pwm rp2040_seed_high_one_off
    rp2040_seed_wave_at_once PROPERTIES SMLM_ARENA_BYTES 98304)

# The analog inputs, at the rails that the pads give themselves, with the seeds of
# the converter's own count handed out, of another board's reference, of a wait
# for the converter's flag, and of a conversion begun while another is at work.
set(analog test_analog.c)
smlm_rp2040_port_test(analog ${analog} engine)
smlm_rp2040_port_test(seed_analog_count
    "${analog};${PROJECT_SOURCE_DIR}/ports/pins/analog_driver.c" engine
    SMLM_ANALOG_SEED_COUNT)
smlm_rp2040_port_test(seed_analog_reference "${analog};board_kb2040.c" engine
    SMLM_ANALOG_SEED_REFERENCE)
smlm_rp2040_port_test(seed_analog_unbounded "${analog};analog.c" engine
    SMLM_RP2040_SEED_WAIT_UNBOUNDED)
smlm_rp2040_port_test(seed_analog_overdue "${analog};analog.c" engine
    SMLM_RP2040_SEED_OVERDUE_TAKEN)
set_target_properties(rp2040_analog rp2040_seed_analog_count
    rp2040_seed_analog_reference rp2040_seed_analog_unbounded
    rp2040_seed_analog_overdue PROPERTIES SMLM_ARENA_BYTES 98304)

# The float vectors through the runtime's own steps, with its seed.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/float_steps.cmake)
smlm_rp2040_port_test(float_steps "${smlm_float_step_sources}" engine)
smlm_rp2040_port_test(seed_float_word "${smlm_float_step_sources}" engine
    SMLM_FLOAT_STEPS_SEED_WRONG_WORD)
foreach(name IN ITEMS float_steps seed_float_word)
	target_include_directories(rp2040_${name} PRIVATE
	    ${smlm_float_step_dir})
endforeach()

# The compiled programs of the ports' shared app test, when a build is given
# them, as the Makefile's check-rp2040 does, with the test's seeds.
set(SMLM_APP_IMAGES "" CACHE FILEPATH
    "The app test's programs, app_images.c as app_images.rb wrote it")
if(SMLM_APP_IMAGES)
	set(app ${PROJECT_SOURCE_DIR}/ports/arm-m/test_app.c ${SMLM_APP_IMAGES})
	smlm_rp2040_port_test(app "${app}" engine)
	foreach(seed IN ITEMS wrong_word no_start room_enough)
		string(TOUPPER ${seed} definition)
		smlm_rp2040_port_test(app_seed_${seed} "${app}" engine
		    SMLM_APP_SEED_${definition})
	endforeach()
	smlm_rp2040_port_test(seed_engine_hang "${app}" engine_hang)

	# The blinking pin (arm-m/test_blink.c), whose images lie beside the app
	# test's.  Its seeds: for the board, an end policy that leaves the pin as
	# it is; and, built only by its test, which expects the stack bound's
	# refusal, a driver whose function no target of the bound names.
	get_filename_component(images ${SMLM_APP_IMAGES} DIRECTORY)
	set(blink ${PROJECT_SOURCE_DIR}/ports/arm-m/test_blink.c test_pin.c
	    ${images}/blink_images.c)
	smlm_rp2040_port_test(blink "${blink}" engine)
	smlm_rp2040_port_test(blink_seed_held "${blink}" engine
	    SMLM_BLINK_SEED_HELD)
	set(seed rp2040_seed_stack_driver_unnamed)
	smlm_rp2040_port_test(seed_stack_driver_unnamed "${blink}" engine
	    SMLM_BLINK_SEED_UNNAMED)
	# Room for two apps of 16 KiB, beside the code of a refusal's text.
	set_target_properties(rp2040_blink rp2040_blink_seed_held ${seed}
	    PROPERTIES SMLM_ARENA_BYTES 98304)
	set_target_properties(${seed} ${seed}_stack PROPERTIES
	    EXCLUDE_FROM_ALL ON)
	set_tests_properties(firmware_check_${seed} PROPERTIES DISABLED ON)
	add_test(NAME ${seed} COMMAND ${CMAKE_COMMAND} --build ${CMAKE_BINARY_DIR}
	    --target ${seed}_stack)
	set_tests_properties(${seed} PROPERTIES PASS_REGULAR_EXPRESSION
	    "stack bound: undeclared_target: the address of unnamed_call")
endif()

# The decisions and words of the ready-made firmware, for the firmware below that
# loads a program as it does.
add_library(smlm_readymade STATIC
    ${PROJECT_SOURCE_DIR}/ports/readymade/start.c
    ${PROJECT_SOURCE_DIR}/ports/readymade/report.c)
target_compile_options(smlm_readymade PRIVATE ${SMLM_FREESTANDING})
target_include_directories(smlm_readymade PUBLIC
    ${PROJECT_SOURCE_DIR}/ports/readymade)
target_link_libraries(smlm_readymade PUBLIC smlm_slot smlmicro)

# What programs that state no size reserve, with the board's table, and the time
# their load takes (arm-m/test_default_memory.c), in the smallest arena.
if(SMLM_APP_IMAGES)
	smlm_rp2040_port_test(default_memory
	    "${PROJECT_SOURCE_DIR}/ports/arm-m/test_default_memory.c;test_pin.c"
	    engine)
	target_compile_options(rp2040_default_memory PRIVATE
	    --embed-dir=${images})
	target_compile_definitions(rp2040_default_memory PRIVATE
	    SMLM_DEFAULT_MEMORY_BOARD)
	target_link_libraries(rp2040_default_memory PRIVATE smlm_readymade)
	set_target_properties(rp2040_default_memory PROPERTIES
	    SMLM_ARENA_BYTES 131072)
	set_property(SOURCE ${PROJECT_SOURCE_DIR}/ports/arm-m/test_default_memory.c
	    APPEND PROPERTY OBJECT_DEPENDS
	    "${images}/numbers.img;${images}/nine.img")
endif()

# The input pins, whose pads the test drives itself, with a program that follows one
# of them; and its seed, a handler that rings no doorbell, whose loop sleeps on.
if(SMLM_APP_IMAGES)
	foreach(test IN ITEMS "input|" "seed_input_unrung|SMLM_RP2040_SEED_INPUT_UNRUNG")
		string(REPLACE "|" ";" test "${test}")
		list(GET test 0 name)
		list(GET test 1 seed)
		smlm_rp2040_port_test(${name} "test_input.c;input.c;test_pin.c"
		    engine ${seed})
		target_compile_options(rp2040_${name} PRIVATE
		    --embed-dir=${images})
		target_link_libraries(rp2040_${name} PRIVATE smlm_readymade)
		set_target_properties(rp2040_${name} PROPERTIES
		    SMLM_ARENA_BYTES 98304)
	endforeach()
	set_property(SOURCE test_input.c APPEND PROPERTY OBJECT_DEPENDS
	    ${images}/button.img)
endif()

# The signal of the board's color LED, read back from its pad, with the program
# that shows without end, which lies beside the app test's; and its seeds: pulses
# too short, and a frame that is reported while the line still has to rest.  The
# samples and the engine's arena share the memory.
function(smlm_rp2040_color_led_test name port)
	smlm_rp2040_port_test(${name} "test_color_led.c;test_pin.c" ${port})
	target_compile_options(rp2040_${name} PRIVATE --embed-dir=${images})
	target_link_libraries(rp2040_${name} PRIVATE smlm_readymade)
	set_target_properties(rp2040_${name} PROPERTIES SMLM_ARENA_BYTES 98304)
	set_property(SOURCE test_color_led.c APPEND PROPERTY OBJECT_DEPENDS
	    ${images}/racing.img ${images}/rainbow.img)
endfunction()
if(SMLM_APP_IMAGES)
	smlm_rp2040_color_led_test(color_led engine)
	smlm_rp2040_color_led_test(seed_fast_pulses fast_pulses)
	smlm_rp2040_color_led_test(seed_short_latch short_latch)
endif()

# The ready-made firmware (ready.c) of a board, over the port's engine: the one
# firmware with an app slot, and with no run deadline.  Beside the two boards', the
# KB2040's that also counts in the witness the changes of the pin D7, and seeds: for
# the board, one that faults; and for the link check, one that reads the console,
# one that waits for a reader, one without an identity line, one that reaches the
# slot, one that keeps the slot's header, and a test firmware that has the start
# decision.
function(smlm_rp2040_ready name table board)
	smlm_rp2040_link(rp2040_${name} ready.c engine SMLM_NEVER
	    "SMLM_READY_BOARD=\"${board}\""
	    "SMLM_READY_RELEASE=\"${PROJECT_VERSION}\"" ${ARGN})
	target_sources(rp2040_${name} PRIVATE ${table})
	target_link_libraries(rp2040_${name} PRIVATE smlm_readymade)
	# The stack is a little above its bound, and the arena's floor is the memory
	# that a program may count on: a build that leaves less is refused.
	set_target_properties(rp2040_${name} PROPERTIES SMLM_READY_MADE ON
	    SMLM_STACK_BYTES 3328 SMLM_ARENA_BYTES 166912)
	smlm_rp2040_bound(rp2040_${name})
endfunction()

# The link of the ready-made firmware with all its code in RAM, from which the
# build derives what every firmware of the port leaves in flash; it is no firmware
# for a board.
smlm_rp2040_ready(ready_in_ram board_kb2040.c "KB2040")
set_target_properties(rp2040_ready_in_ram PROPERTIES SMLM_ALL_IN_RAM ON
    SMLM_ARENA_BYTES 8 LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/rp2040.ld)
smlm_once_code(rp2040_ready_in_ram ${smlm_rp2040_image}
    ${smlm_rp2040_running} WRITE ${smlm_rp2040_once}/once_code.ld
    WRITE_CONSTANTS ${smlm_rp2040_once}/once_constants.ld)
smlm_once_code_test(once_code_rp2040_ready_in_ram rp2040_ready_in_ram
    ${smlm_rp2040_image} ${smlm_rp2040_running} PLACED .boot,.load)
set_tests_properties(once_code_rp2040_ready_in_ram PROPERTIES
    PASS_REGULAR_EXPRESSION "once_in_ram: nothing that runs reaches")

smlm_rp2040_ready(ready_pico board_pico.c "Raspberry Pi Pico")
smlm_rp2040_ready(ready board_kb2040.c "KB2040")
smlm_once_code_test(once_code_rp2040_ready rp2040_ready
    ${smlm_rp2040_image} ${smlm_rp2040_running} PLACED .boot,.load)
smlm_rp2040_ready(ready_watched board_kb2040.c "KB2040"
    SMLM_READY_WATCH_PIN=7)
smlm_rp2040_ready(ready_seed_fault board_kb2040.c "KB2040"
    SMLM_READY_SEED_FAULT)
foreach(seed_finding IN ITEMS "reads|console_input: the firmware links"
    "waits|console_waits: the firmware links smlm_rp2040_console_write"
    "identity|identity_place: no identity line"
    "reaches_slot|reaches_slot: the firmware ends at"
    "slot_header|slot_header: the firmware does not erase")
	string(REPLACE "|" ";" seed_finding "${seed_finding}")
	list(GET seed_finding 0 seed)
	list(GET seed_finding 1 finding)
	string(TOUPPER ${seed} definition)
	smlm_rp2040_ready(ready_seed_${seed} board_kb2040.c "KB2040"
	    SMLM_READY_SEED_${definition})
	set_tests_properties(firmware_check_rp2040_ready_seed_${seed} PROPERTIES
	    PASS_REGULAR_EXPRESSION "${finding}")
endforeach()
target_sources(rp2040_ready_seed_reaches_slot PRIVATE seed_reaches_slot.c)
# One with an interrupt that runs what the list leaves in flash, for the stack
# bound.
smlm_rp2040_link(rp2040_ready_seed_rechecks ready.c engine SMLM_NEVER
    "SMLM_READY_BOARD=\"KB2040\"" "SMLM_READY_RELEASE=\"${PROJECT_VERSION}\""
    SMLM_READY_SEED_RECHECKS)
target_link_libraries(rp2040_ready_seed_rechecks PRIVATE smlm_readymade)
set_target_properties(rp2040_ready_seed_rechecks PROPERTIES SMLM_READY_MADE ON)
smlm_rp2040_bound(rp2040_ready_seed_rechecks
    "running_from_flash: smlm_ready_start lies in .load")
smlm_rp2040_link(rp2040_seed_app_slot ready.c engine SMLM_NEVER
    "SMLM_READY_BOARD=\"KB2040\""
    "SMLM_READY_RELEASE=\"${PROJECT_VERSION}\"")
target_link_libraries(rp2040_seed_app_slot PRIVATE smlm_readymade)
set_tests_properties(firmware_check_rp2040_seed_app_slot PROPERTIES
    PASS_REGULAR_EXPRESSION "app_slot: the firmware links smlm_ready_start")

# The measurement firmware of compiled programs (test_figures.c over the
# shared measure.c), when a build is given them: over the runtime of the
# strategy that library names, plain for the platform's own; case, which the
# shared build passes to every port, is always programs.  It has no
# engine, so no arena: a heap of 96 KiB takes that memory.  Its deadline is
# longer than any set of programs that is measured.
function(smlm_rp2040_figures name case library)
	set(runtime smlmicro)
	if(NOT library STREQUAL "plain")
		set(runtime smlmicro_${library})
	endif()
	smlm_rp2040_link(rp2040_${name} test_figures.c console 600000000
	    ${ARGN})
	set_target_properties(rp2040_${name} PROPERTIES SMLM_ARENA_BYTES 8)
	target_sources(rp2040_${name} PRIVATE shared_words.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure.c)
	target_include_directories(rp2040_${name} SYSTEM PRIVATE
	    ${SMLM_PICO_SDK}/src/rp2_common/cmsis/stub/CMSIS/Core/Include
	    ${SMLM_PICO_SDK}/src/rp2_common/cmsis/stub/CMSIS/Device/RP2040)
	target_include_directories(rp2040_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(rp2040_${name} PRIVATE ${runtime} smlm_tables)
	smlm_rp2040_bound(rp2040_${name})
endfunction()
include(${PROJECT_SOURCE_DIR}/ports/arm-m/programs.cmake)
smlm_measure_programs(rp2040 24576 2048)

# The scripted mode (ports/scripted): a firmware for each schedule and one of
# the changed schedule, whose traces are compared with smlm's.  The mode keeps
# 64 KB of its own for a schedule's records, which the arena gives up.
include(${PROJECT_SOURCE_DIR}/ports/scripted/schedules.cmake)
add_library(smlm_rp2040_scripted STATIC ${smlm_scripted}/scripted.c)
target_compile_options(smlm_rp2040_scripted PRIVATE ${SMLM_FREESTANDING})
target_include_directories(smlm_rp2040_scripted PRIVATE
    ${PROJECT_SOURCE_DIR}/src PUBLIC ${smlm_scripted})
target_link_libraries(smlm_rp2040_scripted PUBLIC smlm_rp2040_engine
    smlm_trace_readers PRIVATE smlm_tables)
# Its clock reads the trace as the program runs and sizes the arenas there, so
# it does run code that lies in flash; its time is the trace's.
function(smlm_rp2040_script name schedule)
	smlm_rp2040_link(rp2040_script_${name} test_script.c scripted 30000000
	    SMLM_RP2040_SCHEDULE="${schedule}")
	set_target_properties(rp2040_script_${name} PROPERTIES
	    SMLM_ARENA_BYTES 32768)
	smlm_stack_bound(rp2040_script_${name} ${smlm_rp2040_image}
	    ${smlm_rp2040_stack})
endfunction()
foreach(name IN LISTS smlm_schedules)
	smlm_rp2040_script(${name} ${smlm_scripted}/schedules/${name}.sched)
endforeach()
smlm_rp2040_script(seed_changed ${smlm_changed_schedule})

# The arena's floor: a firmware whose stack leaves the arena less is refused
# by its link, which its test runs.
smlm_rp2040_link(rp2040_seed_small_arena test_console.c console 30000000)
set_target_properties(rp2040_seed_small_arena PROPERTIES
    SMLM_STACK_BYTES 140000 EXCLUDE_FROM_ALL ON)
set_tests_properties(firmware_check_rp2040_seed_small_arena PROPERTIES
    DISABLED ON)
add_test(NAME rp2040_seed_small_arena COMMAND ${CMAKE_COMMAND}
    --build ${CMAKE_BINARY_DIR} --target rp2040_seed_small_arena)
set_tests_properties(rp2040_seed_small_arena PROPERTIES
    PASS_REGULAR_EXPRESSION "leave the arena less than its floor")

# Firmware the stack bound or the link check refuses, each with the finding its test expects.
# The overrun firmware, its seed on a stack above check words and the flash
# probe also run on the board; the others are seeds of the check alone.
function(smlm_rp2040_refused name finding)
	set_tests_properties(firmware_check_${name} PROPERTIES
	    PASS_REGULAR_EXPRESSION "${finding}")
endfunction()

smlm_rp2040_firmware(rp2040_overrun overrun plain)
smlm_rp2040_bound(rp2040_overrun "recursion")
smlm_rp2040_firmware(rp2040_overrun_above overrun_above plain)
smlm_rp2040_bound(rp2040_overrun_above "unknown_stack_write: call_on_stack")
# Its calls into the boot ROM's flash routines are what refuse it.
smlm_rp2040_firmware(rp2040_flash_probe flash_probe plain)
smlm_rp2040_bound(rp2040_flash_probe "undeclared_indirect: flash_probe")
smlm_rp2040_refused(rp2040_flash_probe
    "no_flash_routine: the firmware links flash_probe")
# Enough for the handlers, and for reset's path only when the linker's thunk
# into the third phase is not followed: its size lies between the two bounds,
# 220 and 300 bytes.
smlm_rp2040_firmware(rp2040_seed_small_stack healthy plain)
set_target_properties(rp2040_seed_small_stack PROPERTIES SMLM_STACK_BYTES 256)
smlm_rp2040_bound(rp2040_seed_small_stack "stack_below_bound: the main stack")
smlm_rp2040_firmware(rp2040_seed_flash_routine healthy plain)
target_sources(rp2040_seed_flash_routine PRIVATE seed_flash_routine.c)
smlm_rp2040_refused(rp2040_seed_flash_routine
    "no_flash_routine: the firmware links flash_range_erase")
# One more definition of a qualified helper, which the link takes before the
# library's.
smlm_rp2040_port_test(seed_float_helper "${smlm_float_step_sources}" engine)
target_sources(rp2040_seed_float_helper PRIVATE seed_float_helper.c)
target_include_directories(rp2040_seed_float_helper PRIVATE
    ${smlm_float_step_dir})
smlm_rp2040_refused(rp2040_seed_float_helper
    "helper_origin: __aeabi_i2f comes from .*seed_float_helper.c.obj")
smlm_rp2040_firmware(rp2040_seed_boot_call healthy boot_call)
smlm_rp2040_refused(rp2040_seed_boot_call
    "boot_calls: smlm_rp2040_reset calls clock_get_hz")
smlm_rp2040_firmware(rp2040_seed_reset_in_sram healthy reset_in_sram)
smlm_rp2040_refused(rp2040_seed_reset_in_sram
    "boot_calls: the reset vector names smlm_rp2040_reset")
