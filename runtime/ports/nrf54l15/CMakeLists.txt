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
set(SMLM_STRAIGHT_DISPATCH 1)
if(SMLM_LOOP_IN_RAM)
	set(SMLM_STEP_SIZES_goto LI=12 MOV=13 ADD=15 SUB=15 AND=15 SHR=14 ADDOI=16
	    JNZ=15 JMP=10 JEQ=19 JLT=19 JEQI=18 JLTI=18 LDF=37)
endif()
include(${PROJECT_SOURCE_DIR}/ports/arm-m/step_code.cmake)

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

smlm_need_kinds("the board's table and its tests")

# The port library: startup, the console, and nrfx's SystemInit, compiled
# for the nRF54L15's application core at 128 MHz with every debug access
# left open (no ENABLE_APPROTECT, ENABLE_SECUREAPPROTECT or their
# authenticated forms), with the port's freestanding flags.  nrfx's and
# CMSIS's headers are visible to this library alone.  One library per
# seeded fault: the plain one; the frame check without its range test; the
# fault handler reading the frame from its own stack; the run frame
# acting on a runner's line whose checksum is wrong; the reset path
# leaving the receive running; the core at 64 MHz; and RAM's access left
# as the core's default map has it.  Each links the
# runtime of the build's dispatch strategy; one more plain library for each
# other strategy, named after it, links that strategy's, for the
# measurement firmware.  SMLM_RUNTIME names the archive each links.
get_filename_component(smlm_compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(SMLM_LLD NAMES ld.lld HINTS ${smlm_compiler_dir} REQUIRED)
set_source_files_properties(${smlm_nrfx_mdk}/nrf54l/system_nrf54l.c
    PROPERTIES COMPILE_OPTIONS "-w")
# The code comes from the RRAM through a small cache, so a copy's loops stay as
# short as they are written.
set_source_files_properties(${PROJECT_SOURCE_DIR}/ports/arm-m/memory.c
    PROPERTIES COMPILE_OPTIONS -fno-unroll-loops)
set(smlm_other_strategies ${SMLM_DISPATCH_STRATEGIES})
list(REMOVE_ITEM smlm_other_strategies ${SMLM_DISPATCH})
foreach(variant IN ITEMS plain seed_frame_range seed_frame_own_stack
    seed_line_unchecked seed_high_first seed_cut_time seed_keep_receive
    seed_half_speed seed_ram_unprotected ${smlm_other_strategies})
	set(core_mhz 128)
	if(variant STREQUAL seed_half_speed)
		set(core_mhz 64)
	endif()
	set(runtime smlmicro)
	if(variant IN_LIST smlm_other_strategies)
		set(runtime smlmicro_${variant})
	endif()
	add_library(smlm_nrf54l15_${variant} STATIC startup.c console.c run.c
	    clock.c counter.c idle.c pin.c input.c board_pdk.c
	    ${smlm_nrfx_mdk}/nrf54l/system_nrf54l.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/fault.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/memory.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c)
	target_compile_options(smlm_nrf54l15_${variant} PRIVATE
	    ${SMLM_FREESTANDING} -ffunction-sections -fdata-sections)
	target_compile_definitions(smlm_nrf54l15_${variant} PRIVATE
	    NRF54L15_XXAA NRF_APPLICATION
	    NRF_CONFIG_CPU_FREQ_MHZ=${core_mhz})
	target_include_directories(smlm_nrf54l15_${variant} SYSTEM PRIVATE
	    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
	    ${SMLM_CMSIS}/CMSIS/Core/Include)
	target_include_directories(smlm_nrf54l15_${variant} PUBLIC
	    ${CMAKE_CURRENT_SOURCE_DIR} ${PROJECT_SOURCE_DIR}/ports/arm-m
	    ${PROJECT_SOURCE_DIR}/ports/pins)
	target_link_libraries(smlm_nrf54l15_${variant} PUBLIC smlm_run_lines
	    ${runtime} smlm_kinds)
	set_target_properties(smlm_nrf54l15_${variant} PROPERTIES
	    SMLM_RUNTIME ${runtime})
endforeach()
target_compile_definitions(smlm_nrf54l15_seed_frame_range PRIVATE
    SMLM_FAULT_SEED_FRAME_RANGE)
target_compile_definitions(smlm_nrf54l15_seed_frame_own_stack PRIVATE
    SMLM_FAULT_SEED_FRAME_OWN_STACK)
target_compile_definitions(smlm_nrf54l15_seed_line_unchecked PRIVATE
    SMLM_NRF54L15_SEED_LINE_UNCHECKED)
target_compile_definitions(smlm_nrf54l15_seed_high_first PRIVATE
    SMLM_NRF54L15_SEED_HIGH_FIRST)
target_compile_definitions(smlm_nrf54l15_seed_cut_time PRIVATE
    SMLM_NRF54L15_SEED_CUT_TIME)
target_compile_definitions(smlm_nrf54l15_seed_keep_receive PRIVATE
    SMLM_NRF54L15_SEED_KEEP_RECEIVE)
target_compile_definitions(smlm_nrf54l15_seed_ram_unprotected PRIVATE
    SMLM_NRF54L15_SEED_RAM_UNPROTECTED)

# The whole-program stack bound of every firmware: the main stack holds the
# reset path and the handlers that preempt it, and the HardFault handler's
# stack, which it moves to before anything is pushed, the fault record's
# path.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/stack_bound.cmake)
set(smlm_nrf54l15_stack_bound MCPU cortex-m33 VECTORS smlm_nrf54l15_vectors
    CODE .text,.loop
    BOUNDARIES smlm_nrf54l15_loop_start
    STACK smlm_nrf54l15_stack_limit,smlm_nrf54l15_stack_top
    SWITCH smlm_hard_fault,smlm_nrf54l15_fault_stack_limit,smlm_nrf54l15_fault_stack_top)

# A firmware: test_boot.c built for one case over a port library, linked
# with nothing implicit (the builtins give the run-time ABI helpers, the port
# library memcpy, memmove and memset by words, the C library memcmp), by the
# memory script and the sections script, which check every placement, and
# checked by the stack bound, whose evidence is the IR of the runtime the port library links, and
# of the program itself where it dispatches (seed_steps.c).
# Its build identifier is the first word of the SHA-256 of its name, written
# beside the ELF as ELF.build for the board runner.
function(smlm_nrf54l15_firmware name source case port memory)
	string(SHA256 build ${name})
	string(SUBSTRING ${build} 0 8 build)
	add_executable(${name} ${source})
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
	get_target_property(evidence smlm_nrf54l15_${port} SMLM_RUNTIME)
	if(source STREQUAL seed_steps.c)
		list(APPEND evidence ${name})
	endif()
	smlm_stack_bound(${name} ${smlm_nrf54l15_stack_bound} IR ${evidence})
	file(GENERATE OUTPUT $<TARGET_FILE:${name}>.build CONTENT "${build}\n")
endfunction()

set(smlm_nrf54l15_memory ${CMAKE_CURRENT_SOURCE_DIR}/nrf54l15.ld)
foreach(case IN ITEMS pass restart early_reset watchdog lockup trace_line dma
    upper_ram)
	smlm_nrf54l15_firmware(nrf54l15_${case} test_boot.c ${case} plain
	    ${smlm_nrf54l15_memory})
endforeach()
# The faults (arm-m/fault_cases.c), and their seeds, for the board: a frame
# read without the range test, which gives a return address where the frame is
# to be missing; a handler that reads its own stack for the frame, so the
# record names no address of the undefined instruction; and an overrun with
# no limit set, which writes over the guard below the stack; and RAM's access
# not set, where a store into code and a call of data both pass.
function(smlm_nrf54l15_fault name case port)
	smlm_nrf54l15_firmware(nrf54l15_${name} test_boot.c fault ${port}
	    ${smlm_nrf54l15_memory} SMLM_FAULT_CASE_${case} ${ARGN}
	    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
	target_sources(nrf54l15_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/fault_cases.c)
	target_include_directories(nrf54l15_${name} SYSTEM PRIVATE
	    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
	    ${SMLM_CMSIS}/CMSIS/Core/Include)
endfunction()
smlm_nrf54l15_fault(fault undefined plain)
smlm_nrf54l15_fault(fault_outside outside plain)
smlm_nrf54l15_fault(stack_limit stack_limit plain)
foreach(case IN ITEMS loop_store data_run)
	smlm_nrf54l15_fault(${case} ${case} plain)
	smlm_nrf54l15_fault(seed_${case} ${case} seed_ram_unprotected)
endforeach()
smlm_nrf54l15_fault(seed_frame_range outside seed_frame_range)
smlm_nrf54l15_fault(seed_frame_own_stack undefined seed_frame_own_stack)
smlm_nrf54l15_fault(seed_no_stack_limit stack_limit plain
    SMLM_FAULT_SEED_NO_STACK_LIMIT)
# The Run frame's seed: a firmware that skips the line's checksum, which
# runs its test on a damaged start line.
smlm_nrf54l15_firmware(nrf54l15_seed_line_unchecked test_boot.c pass
    seed_line_unchecked ${smlm_nrf54l15_memory})

# The port's time over an engine, and its quiescence (test_port.c).  The
# Alarm case's seeds,
# for the board: the compare's high half written before its low half, which
# leaves the channel disabled, so the passed time never stops a run; and
# times cut to the counter's 52 bits, so the distant time fires at once.
# The Startup quiescence case's seed: a reset path that drains the
# transmitter and leaves the receive running, which takes the runner's
# bytes in the second life.
foreach(case IN ITEMS clock quiet)
	smlm_nrf54l15_firmware(nrf54l15_${case} test_port.c ${case} plain
	    ${smlm_nrf54l15_memory})
endforeach()
# A firmware of one of the ports' shared tests (arm-m/test_<test>.c, to the
# contract of arm-m/port_test.h), over port_test_nrf54l15.c; what follows the
# test's name is its definitions.
function(smlm_nrf54l15_port_test name test)
	smlm_nrf54l15_firmware(nrf54l15_${name} port_test_nrf54l15.c ${test}
	    plain ${smlm_nrf54l15_memory} ${ARGN})
	target_sources(nrf54l15_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_${test}.c)
	target_include_directories(nrf54l15_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(nrf54l15_${name} PRIVATE smlm_tables
	    smlm_nrf54l15_test_device)
endfunction()
smlm_nrf54l15_port_test(loop loop)
smlm_nrf54l15_port_test(post post)
# The compiled programs of the ports' shared app test, when a build is given
# them: the Makefile's check-nrf54l15 has app_images.rb write their source.
# Their seeds: a word expected that no program returned, apps never started,
# and a heap that holds what should fill it.
set(SMLM_APP_IMAGES "" CACHE FILEPATH
    "The app test's programs, app_images.c as app_images.rb wrote it")
if(SMLM_APP_IMAGES)
	smlm_nrf54l15_port_test(app app)
	target_sources(nrf54l15_app PRIVATE ${SMLM_APP_IMAGES})
	foreach(seed IN ITEMS wrong_word no_start room_enough)
		string(TOUPPER ${seed} definition)
		smlm_nrf54l15_port_test(app_seed_${seed} app
		    SMLM_APP_SEED_${definition})
		target_sources(nrf54l15_app_seed_${seed} PRIVATE ${SMLM_APP_IMAGES})
	endforeach()
	# Every pin of the board's table (arm-m/test_pins.c), with its seed; and
	# the blinking pin (arm-m/test_blink.c), whose images lie beside the app
	# test's.  Its seeds: for the board, an end policy that leaves the pin as
	# it is; and, built only by its test, which expects the stack bound's
	# refusal, a driver whose function no target of the bound names.
	get_filename_component(images ${SMLM_APP_IMAGES} DIRECTORY)
	# How late a timer's ticks are and how long the core sleeps between them.
	smlm_nrf54l15_port_test(tick tick)
	target_sources(nrf54l15_tick PRIVATE tick_nrf54l15.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure_dwt.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_program.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/tick_images.c)
	target_compile_options(nrf54l15_tick PRIVATE --embed-dir=${images})
	target_compile_definitions(nrf54l15_tick PRIVATE
	    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
	target_include_directories(nrf54l15_tick SYSTEM PRIVATE
	    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
	    ${SMLM_CMSIS}/CMSIS/Core/Include)
	foreach(name IN ITEMS pins seed_wrong_pin blink blink_seed_held
	    seed_stack_driver_unnamed)
		set(test blink)
		if(name MATCHES "pin$|pins")
			set(test pins)
		endif()
		smlm_nrf54l15_port_test(${name} ${test})
		target_sources(nrf54l15_${name} PRIVATE test_pin.c
		    ${images}/blink_images.c)
		target_compile_definitions(nrf54l15_${name} PRIVATE
		    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
		target_include_directories(nrf54l15_${name} SYSTEM PRIVATE
		    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
		    ${SMLM_CMSIS}/CMSIS/Core/Include)
	endforeach()
	# The input pins, whose pads the test drives itself, with a program that
	# follows one of them (arm-m/test_input.c); and its seeds, a handler that
	# rings no doorbell, whose loop sleeps on, and one pin of a port served as
	# if the others were not there.
	foreach(name IN ITEMS input seed_input_unrung seed_input_alone)
		smlm_nrf54l15_port_test(${name} input)
		target_sources(nrf54l15_${name} PRIVATE input.c test_pin.c
		    test_input_pad.c
		    ${PROJECT_SOURCE_DIR}/ports/readymade/start.c)
		target_compile_options(nrf54l15_${name} PRIVATE
		    --embed-dir=${images}/nrf54l15)
		target_compile_definitions(nrf54l15_${name} PRIVATE
		    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
		target_include_directories(nrf54l15_${name} PRIVATE
		    ${PROJECT_SOURCE_DIR}/ports/readymade)
		target_include_directories(nrf54l15_${name} SYSTEM PRIVATE
		    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
		    ${SMLM_CMSIS}/CMSIS/Core/Include)
		target_link_libraries(nrf54l15_${name} PRIVATE smlm_slot)
	endforeach()
	target_compile_definitions(nrf54l15_seed_input_unrung PRIVATE
	    SMLM_NRF54L15_SEED_INPUT_UNRUNG)
	target_compile_definitions(nrf54l15_seed_input_alone PRIVATE
	    SMLM_NRF54L15_SEED_INPUT_ALONE)
	set_property(SOURCE ${PROJECT_SOURCE_DIR}/ports/arm-m/test_input.c
	    APPEND PROPERTY OBJECT_DEPENDS ${images}/nrf54l15/button.img)
	target_compile_definitions(nrf54l15_seed_wrong_pin PRIVATE
	    SMLM_PINS_SEED_WRONG_PIN)
	target_compile_definitions(nrf54l15_blink_seed_held PRIVATE
	    SMLM_BLINK_SEED_HELD)
	set(seed nrf54l15_seed_stack_driver_unnamed)
	target_compile_definitions(${seed} PRIVATE SMLM_BLINK_SEED_UNNAMED)
	set_target_properties(${seed} ${seed}_stack PROPERTIES
	    EXCLUDE_FROM_ALL ON)
	add_test(NAME ${seed} COMMAND ${CMAKE_COMMAND} --build ${CMAKE_BINARY_DIR}
	    --target ${seed}_stack)
	set_tests_properties(${seed} PROPERTIES PASS_REGULAR_EXPRESSION
	    "stack bound: undeclared_target: the address of unnamed_call")
endif()
include(${PROJECT_SOURCE_DIR}/ports/zephyr/archives.cmake)
foreach(seed IN ITEMS high_first cut_time)
	smlm_nrf54l15_firmware(nrf54l15_seed_${seed} test_port.c clock
	    seed_${seed} ${smlm_nrf54l15_memory})
endforeach()
smlm_nrf54l15_firmware(nrf54l15_seed_keep_receive test_port.c quiet
    seed_keep_receive ${smlm_nrf54l15_memory})
# The upper RAM case's seed: the pattern's last word changed after its
# read-back, which the run after finds.
smlm_nrf54l15_firmware(nrf54l15_seed_ram_lost test_boot.c upper_ram plain
    ${smlm_nrf54l15_memory} SMLM_NRF54L15_SEED_RAM_LOST)
# The quiet and dma cases read UARTE20's registers themselves.
foreach(name IN ITEMS quiet seed_keep_receive dma)
	target_compile_definitions(nrf54l15_${name} PRIVATE
	    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
	target_include_directories(nrf54l15_${name} SYSTEM PRIVATE
	    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
	    ${SMLM_CMSIS}/CMSIS/Core/Include)
endforeach()
# The test device of the shared tests and the quiet and costs cases, a GRTC
# channel playing a device: outside the port library, so no other firmware
# links it, and linked to none, so a firmware of a seeded port library takes
# it too.
add_library(smlm_nrf54l15_test_device STATIC test_device.c)
target_compile_options(smlm_nrf54l15_test_device PRIVATE
    ${SMLM_FREESTANDING} -ffunction-sections -fdata-sections)
target_compile_definitions(smlm_nrf54l15_test_device PRIVATE
    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
target_include_directories(smlm_nrf54l15_test_device SYSTEM PRIVATE
    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
    ${SMLM_CMSIS}/CMSIS/Core/Include)
target_include_directories(smlm_nrf54l15_test_device PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR} ${PROJECT_SOURCE_DIR}/include)
foreach(case IN ITEMS quiet seed_keep_receive)
	target_link_libraries(nrf54l15_${case} PRIVATE smlm_nrf54l15_test_device)
endforeach()
foreach(name IN ITEMS clock quiet seed_high_first seed_cut_time
    seed_keep_receive)
	target_include_directories(nrf54l15_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(nrf54l15_${name} PRIVATE smlm_tables)
endforeach()

# The measurement firmware (test_figures.c over the shared measure.c and
# measure_loop.c): the port's costs, and the interpreter's under each
# dispatch strategy.  Its seeds, for the board: the cycle counter off for
# part of a window, the counter disabled in Secure state, the core at
# 64 MHz, and a stack painted with another word than its mark looks for.
function(smlm_nrf54l15_figures name case port)
	smlm_nrf54l15_firmware(nrf54l15_${name} test_figures.c ${case} ${port}
	    ${smlm_nrf54l15_memory} ${ARGN})
	target_sources(nrf54l15_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure_dwt.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure_loop.c)
	target_compile_definitions(nrf54l15_${name} PRIVATE
	    NRF54L15_XXAA NRF_APPLICATION NRF_CONFIG_CPU_FREQ_MHZ=128)
	target_include_directories(nrf54l15_${name} SYSTEM PRIVATE
	    ${smlm_nrfx_mdk} ${smlm_nrfx_mdk}/nrf54l
	    ${SMLM_CMSIS}/CMSIS/Core/Include)
	target_include_directories(nrf54l15_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m
	    ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(nrf54l15_${name} PRIVATE smlm_tables
	    smlm_nrf54l15_test_device)
endfunction()
smlm_nrf54l15_figures(costs costs plain)
smlm_nrf54l15_figures(seed_counter_paused costs plain
    SMLM_MEASURE_SEED_COUNTER_PAUSED)
smlm_nrf54l15_figures(seed_cycdiss costs plain SMLM_MEASURE_SEED_CYCDISS)
smlm_nrf54l15_figures(seed_half_speed costs seed_half_speed)
smlm_nrf54l15_figures(seed_unpainted dispatch plain
    SMLM_MEASURE_SEED_UNPAINTED)
foreach(strategy IN LISTS SMLM_DISPATCH_STRATEGIES)
	set(port ${strategy})
	if(strategy STREQUAL SMLM_DISPATCH)
		set(port plain)
	endif()
	smlm_nrf54l15_figures(dispatch_${strategy} dispatch ${port})
endforeach()

# The same over compiled programs, when a build is given them.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/programs.cmake)
smlm_measure_programs(nrf54l15 32768 2048)

# The link check's seed: the pass firmware linked with RAM starting at the
# key push area, which the sections script refuses.  It is built only by
# its test, which expects the refusal.
# The scripted mode (ports/scripted, shared with the other bare-metal
# ports): one firmware per schedule and one of the changed schedule, whose
# traces the board suite compares with smlm's.
include(${PROJECT_SOURCE_DIR}/ports/scripted/schedules.cmake)
add_library(smlm_nrf54l15_scripted STATIC scripted_port.c
    ${smlm_scripted}/scripted.c)
target_compile_options(smlm_nrf54l15_scripted PRIVATE ${SMLM_FREESTANDING}
    -ffunction-sections -fdata-sections)
target_include_directories(smlm_nrf54l15_scripted PRIVATE
    ${PROJECT_SOURCE_DIR}/src PUBLIC ${smlm_scripted})
target_link_libraries(smlm_nrf54l15_scripted PUBLIC smlm_nrf54l15_plain
    smlm_trace_readers PRIVATE smlm_tables)
function(smlm_nrf54l15_script name schedule)
	smlm_nrf54l15_firmware(nrf54l15_script_${name} test_script.c script plain
	    ${smlm_nrf54l15_memory} SMLM_NRF54L15_SCHEDULE="${schedule}")
	target_link_libraries(nrf54l15_script_${name} PRIVATE
	    smlm_nrf54l15_scripted)
endfunction()
foreach(name IN LISTS smlm_schedules)
	smlm_nrf54l15_script(${name} ${smlm_scripted}/schedules/${name}.sched)
endforeach()
smlm_nrf54l15_script(seed_changed ${smlm_changed_schedule})

smlm_nrf54l15_firmware(nrf54l15_seed_key_push test_boot.c pass plain
    ${CMAKE_CURRENT_SOURCE_DIR}/seed_key_push.ld)
set_target_properties(nrf54l15_seed_key_push nrf54l15_seed_key_push_stack
    PROPERTIES EXCLUDE_FROM_ALL ON)
add_test(NAME nrf54l15_seed_key_push COMMAND ${CMAKE_COMMAND}
    --build ${CMAKE_BINARY_DIR} --target nrf54l15_seed_key_push)
set_tests_properties(nrf54l15_seed_key_push PROPERTIES
    PASS_REGULAR_EXPRESSION "lies in the key management unit's push area")

# The stack bound's seeds (seed_stack.c), each built only by its test,
# which expects the bound's refusal for its rule.
add_library(smlm_nrf54l15_seed_unrecorded STATIC seed_stack_unrecorded.c)
target_compile_options(smlm_nrf54l15_seed_unrecorded PRIVATE
    ${SMLM_FREESTANDING} -fno-stack-size-section)
set_target_properties(smlm_nrf54l15_seed_unrecorded PROPERTIES
    EXCLUDE_FROM_ALL ON)
foreach(row IN ITEMS recursion missing_stack_record undeclared_indirect
    undeclared_target stack_below_bound thunk|recursion
    code_in_data|unnamed_code data_in_code)
	string(REGEX REPLACE "^.*\\|" "" refused ${row})
	string(REGEX REPLACE "\\|.*$" "" rule ${row})
	set(seed nrf54l15_seed_stack_${rule})
	smlm_nrf54l15_firmware(${seed} seed_stack.c pass plain
	    ${smlm_nrf54l15_memory} SMLM_NRF54L15_SEED_STACK_${rule})
	target_link_libraries(${seed} PRIVATE smlm_nrf54l15_seed_unrecorded)
	set_target_properties(${seed} ${seed}_stack PROPERTIES
	    EXCLUDE_FROM_ALL ON)
	add_test(NAME ${seed} COMMAND ${CMAKE_COMMAND} --build ${CMAKE_BINARY_DIR}
	    --target ${seed}_stack)
	set_tests_properties(${seed} PROPERTIES
	    PASS_REGULAR_EXPRESSION "stack bound: ${refused}: ")
endforeach()

# The stack bound's seeds of dispatch (seed_steps.c): the unplanted firmware
# is accepted, and each fault is refused for its own reason, which names the
# function it is planted in.
set(smlm_steps_none "")
set(smlm_steps_kept_frame "stack bound: recursion: .*step_add, step_sub")
set(smlm_steps_unmarked "stack bound: unproven_tail_cycle: .*step_add, step_sub")
set(smlm_steps_held_elsewhere
    "stack bound: undeclared_target: the address of step_halt is taken at")
set(smlm_steps_entry_read
    "stack bound: undeclared_target: the address of step_add is taken at")
set(smlm_steps_large_frame "stack bound: stack_below_bound: the main stack")
set(smlm_steps_writable_table
    "stack bound: undeclared_indirect: step_add calls or jumps")
set(smlm_steps_altered_table
    "stack bound: undeclared_indirect: step_add calls or jumps")
set(smlm_steps_kept_table
    "stack bound: undeclared_target: the address of step_add is taken at")
set(smlm_steps_assembly_table
    "stack bound: undeclared_target: the address of step_add is taken at")
set(smlm_steps_declared_step
    "stack bound: undeclared_indirect: step_declared calls or jumps")
set(smlm_steps_aliased_step
    "stack bound: undeclared_indirect: step_add calls or jumps")
set(smlm_steps_branched_step
    "stack bound: undeclared_indirect: step_add calls or jumps")
set(smlm_steps_unknown_call
    "stack bound: undeclared_target: the address of step_add is taken at")
set(smlm_steps_goto_anywhere
    "stack bound: unknown_goto_targets: seed_place jumps")
set(smlm_steps_label_held
    "stack bound: label_without_goto: .* inside seed_place,")
foreach(fault IN ITEMS none kept_frame unmarked held_elsewhere entry_read
    large_frame writable_table altered_table kept_table assembly_table
    declared_step aliased_step branched_step unknown_call goto_anywhere
    label_held)
	set(seed nrf54l15_seed_steps_${fault})
	smlm_nrf54l15_firmware(${seed} seed_steps.c pass plain
	    ${smlm_nrf54l15_memory} SMLM_NRF54L15_SEED_STEPS_${fault})
	set_target_properties(${seed} ${seed}_stack PROPERTIES
	    EXCLUDE_FROM_ALL ON)
	add_test(NAME ${seed} COMMAND ${CMAKE_COMMAND} --build ${CMAKE_BINARY_DIR}
	    --target ${seed}_stack)
	if(smlm_steps_${fault})
		set_tests_properties(${seed} PROPERTIES
		    PASS_REGULAR_EXPRESSION "${smlm_steps_${fault}}")
	endif()
endforeach()
