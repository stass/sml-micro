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
include(${PROJECT_SOURCE_DIR}/ports/arm-m/step_code.cmake)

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

smlm_need_kinds("the board's table and its tests")

# The port library, with the port's freestanding flags: startup, the clock
# with its alarm and idle, the console and the run's frame, over the runtime
# and the run format's shared lines.  One variant of it per seed of a
# decision, one whose compare is written however near by a settling that
# leaves on the write alone, and one whose tick rate is halved.  Each links
# the runtime of the build's dispatch strategy; one more plain library for
# each other strategy, named after it, links that strategy's, for the
# measurement firmware.
# CMSIS-Core's headers reach the port's sources and its firmware, never the
# runtime.
set(smlm_defines_plain "")
set(smlm_defines_seed_no_bound SMLM_ALIF_HP_SEED_NO_BOUND)
set(smlm_defines_seed_line_unchecked SMLM_ALIF_HP_SEED_LINE_UNCHECKED)
set(smlm_defines_seed_keep_timer SMLM_ALIF_HP_SEED_KEEP_TIMER)
set(smlm_defines_seed_idle_no_deadline SMLM_ALIF_HP_SEED_IDLE_NO_DEADLINE)
set(smlm_defines_seed_deadline_only SMLM_ALIF_HP_SEED_DEADLINE_ONLY)
set(smlm_defines_seed_near_compare SMLM_ALIF_HP_DELTA_TICKS=0u
    SMLM_ALIF_HP_SEED_LEAVE_ON_WRITE)
set(smlm_defines_seed_half_rate
    "SMLM_ALIF_HP_TICK_HZ=(SMLM_ALIF_HP_BUS_HZ / 2u)")
set(smlm_defines_seed_no_mram_region SMLM_ALIF_HP_SEED_NO_MRAM_REGION)
set(smlm_defines_seed_no_register_region
    SMLM_ALIF_HP_SEED_NO_REGISTER_REGION)
set(smlm_defines_seed_regions_not_in_handlers
    SMLM_ALIF_HP_SEED_REGIONS_NOT_IN_HANDLERS)
set(smlm_defines_seed_frame_own_stack SMLM_FAULT_SEED_FRAME_OWN_STACK)
set(smlm_defines_seed_frame_range SMLM_FAULT_SEED_FRAME_RANGE)
set(smlm_defines_seed_doorbell_once SMLM_ALIF_HP_SEED_DOORBELL_ONCE)
set(smlm_defines_seed_post_dropped SMLM_ALIF_HP_SEED_POST_DROPPED)
set(smlm_defines_seed_init_unchecked SMLM_ALIF_HP_SEED_INIT_UNCHECKED)
set(smlm_defines_seed_quiesce_stops_clock
    SMLM_ALIF_HP_SEED_QUIESCE_STOPS_CLOCK)
set(smlm_other_strategies ${SMLM_DISPATCH_STRATEGIES})
list(REMOVE_ITEM smlm_other_strategies ${SMLM_DISPATCH})
foreach(variant IN ITEMS plain seed_no_bound seed_line_unchecked
    seed_keep_timer seed_idle_no_deadline seed_deadline_only
    seed_near_compare seed_half_rate seed_no_mram_region
    seed_no_register_region seed_regions_not_in_handlers
    seed_doorbell_once seed_post_dropped seed_init_unchecked
    seed_quiesce_stops_clock seed_frame_own_stack seed_frame_range
    ${smlm_other_strategies})
	set(library smlm_alif_hp_${variant})
	set(runtime smlmicro)
	if(variant IN_LIST smlm_other_strategies)
		set(runtime smlmicro_${variant})
	endif()
	add_library(${library} STATIC startup.c vectors.c utimer.c timer.c clock.c
	    console.c receive.c run.c pin.c input.c board_devkit.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/fault.c)
	target_compile_options(${library} PRIVATE ${SMLM_FREESTANDING}
	    -ffunction-sections -fdata-sections)
	target_compile_definitions(${library} PUBLIC
	    ${smlm_defines_${variant}})
	target_include_directories(${library} SYSTEM PUBLIC ${smlm_cmsis_core})
	target_include_directories(${library} PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/ports/pins)
	target_link_libraries(${library} PUBLIC smlm_run_lines ${runtime}
	    smlm_kinds)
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
    LIBRARIES smlm_alif_hp_plain)
target_link_options(alif_hp_skeleton PRIVATE -Wl,--entry=smlm_alif_hp_reset)

# The clock probe, a bring-up firmware of the port's test set and never
# shipped: startup's reset path, then the system counter's count, rate,
# compare, interrupt and sleep, recorded in DTCM for a debugger to save.
smlm_alif_hp_firmware(alif_hp_probe_clock SOURCES probe_clock.c
    LIBRARIES smlm_alif_hp_plain)
target_link_options(alif_hp_probe_clock PRIVATE
    -Wl,--entry=smlm_alif_hp_reset)

# The universal timer probe, of the same set: one channel's counter, rate,
# compare, its request lines, interrupt and sleep.
smlm_alif_hp_firmware(alif_hp_probe_utimer SOURCES probe_utimer.c
    LIBRARIES smlm_alif_hp_plain)
target_link_options(alif_hp_probe_utimer PRIVATE
    -Wl,--entry=smlm_alif_hp_reset)

# The whole-program stack bound of every firmware but the park image and the
# two probes, whose vector tables are made in DTCM as they run: the main stack holds
# the reset path and the handlers that preempt it, and the fault handler's
# stack, which it moves to before anything is pushed, the fault record's
# path.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/stack_bound.cmake)
function(smlm_alif_hp_stack_bound firmware port top)
	set(runtime smlmicro)
	if(port IN_LIST smlm_other_strategies)
		set(runtime smlmicro_${port})
	endif()
	smlm_stack_bound(${firmware} MCPU cortex-m55 VECTORS smlm_alif_hp_vectors
	    CODE .text
	    STACK smlm_alif_hp_stack_limit,${top}
	    SWITCH smlm_hard_fault,smlm_alif_hp_fault_stack_limit,smlm_alif_hp_fault_stack_top
	    IR ${runtime})
endfunction()

# A test firmware for the board runner: its source and what the tests share,
# over one variant of the port library, PORT, the plain one when not named.
# Its build identifier is the first word of the SHA-256 of its name, as the
# other boards' firmware's, written beside the ELF as ELF.build for the
# runner.
function(smlm_alif_hp_test_firmware name)
	cmake_parse_arguments(PARSE_ARGV 1 arg "" "SOURCE;PORT;ENTRY;STACK_TOP"
	    "DEFINITIONS")
	if(NOT arg_PORT)
		set(arg_PORT plain)
	endif()
	if(NOT arg_ENTRY)
		set(arg_ENTRY smlm_alif_hp_reset)
	endif()
	if(NOT arg_STACK_TOP)
		set(arg_STACK_TOP smlm_alif_hp_stack_top)
	endif()
	string(SHA256 build ${name})
	string(SUBSTRING ${build} 0 8 build)
	smlm_alif_hp_firmware(${name} SOURCES ${arg_SOURCE} test_support.c
	    LIBRARIES smlm_alif_hp_${arg_PORT})
	target_compile_definitions(${name} PRIVATE
	    SMLM_ALIF_HP_BUILD=0x${build}u ${arg_DEFINITIONS})
	target_link_options(${name} PRIVATE -Wl,--entry=${arg_ENTRY})
	file(GENERATE OUTPUT $<TARGET_FILE:${name}>.build CONTENT "${build}\n")
	smlm_alif_hp_stack_bound(${name} ${arg_PORT} ${arg_STACK_TOP})
endfunction()

smlm_alif_hp_stack_bound(alif_hp_skeleton plain smlm_alif_hp_stack_top)

# The run frame's firmware (test_frame.c), one per seed of the receive, one
# that puts a constant in the load token's place, and one that never starts
# the clock.
smlm_alif_hp_test_firmware(alif_hp_frame SOURCE test_frame.c)
smlm_alif_hp_test_firmware(alif_hp_frame_seed_no_bound SOURCE test_frame.c
    PORT seed_no_bound)
smlm_alif_hp_test_firmware(alif_hp_frame_seed_line_unchecked
    SOURCE test_frame.c PORT seed_line_unchecked)
smlm_alif_hp_test_firmware(alif_hp_frame_seed_token SOURCE test_frame.c
    DEFINITIONS SMLM_ALIF_HP_SEED_TOKEN)
smlm_alif_hp_test_firmware(alif_hp_frame_seed_no_clock SOURCE test_frame.c
    DEFINITIONS SMLM_ALIF_HP_SEED_NO_CLOCK)

# The stack bound's seed: the frame's firmware with a frame larger than the
# main stack, built only by its test, which expects the bound's refusal.
smlm_alif_hp_test_firmware(alif_hp_frame_seed_deep SOURCE test_frame.c
    DEFINITIONS SMLM_ALIF_HP_SEED_DEEP)
set_target_properties(alif_hp_frame_seed_deep alif_hp_frame_seed_deep_stack
    PROPERTIES EXCLUDE_FROM_ALL ON)
add_test(NAME alif_hp_frame_seed_deep COMMAND ${CMAKE_COMMAND}
    --build ${CMAKE_BINARY_DIR} --target alif_hp_frame_seed_deep_stack)
set_tests_properties(alif_hp_frame_seed_deep PROPERTIES
    PASS_REGULAR_EXPRESSION "stack bound: stack_below_bound: ")

# The clock's firmwares: the alarm's deadlines (test_clock.c), the rate
# against the host's clock (test_rate.c), over a wait that spans three wraps
# of the counter, the idle (test_idle.c), and startup's quiescence
# (test_quiet.c), each with its seeds.
smlm_alif_hp_test_firmware(alif_hp_clock SOURCE test_clock.c)
smlm_alif_hp_test_firmware(alif_hp_clock_seed_no_delta SOURCE test_clock.c
    PORT seed_near_compare)
smlm_alif_hp_test_firmware(alif_hp_rate SOURCE test_rate.c
    DEFINITIONS SMLM_ALIF_HP_WAIT_SECONDS=24)
smlm_alif_hp_test_firmware(alif_hp_rate_seed_deadline_only SOURCE test_rate.c
    PORT seed_deadline_only DEFINITIONS SMLM_ALIF_HP_WAIT_SECONDS=24)
smlm_alif_hp_test_firmware(alif_hp_rate_seed_half_rate SOURCE test_rate.c
    PORT seed_half_rate DEFINITIONS SMLM_ALIF_HP_WAIT_SECONDS=3)
smlm_alif_hp_test_firmware(alif_hp_idle SOURCE test_idle.c)
smlm_alif_hp_test_firmware(alif_hp_idle_seed_no_deadline SOURCE test_idle.c
    PORT seed_idle_no_deadline)
smlm_alif_hp_test_firmware(alif_hp_quiet SOURCE test_quiet.c)
smlm_alif_hp_test_firmware(alif_hp_quiet_seed_keep_timer SOURCE test_quiet.c
    PORT seed_keep_timer)

# The faults (test_fault.c over arm-m/fault_cases.c), and their seeds: a
# handler that reads its own stack for the frame, a frame read without the
# range test, and an overrun with no stack limit set.
function(smlm_alif_hp_fault name case port)
	smlm_alif_hp_test_firmware(alif_hp_${name} SOURCE test_fault.c
	    PORT ${port} DEFINITIONS SMLM_FAULT_CASE_${case} ${ARGN})
	target_sources(alif_hp_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/fault_cases.c)
endfunction()
smlm_alif_hp_fault(fault undefined plain)
smlm_alif_hp_fault(fault_seed_own_stack undefined seed_frame_own_stack)
smlm_alif_hp_fault(fault_outside outside plain)
smlm_alif_hp_fault(fault_outside_seed_no_range outside seed_frame_range)
smlm_alif_hp_fault(stack_limit stack_limit plain)
smlm_alif_hp_fault(stack_limit_seed_no_limit stack_limit plain
    SMLM_FAULT_SEED_NO_STACK_LIMIT)

# The ports' shared tests of the host loop and of posting
# (arm-m/port_test.h), over port_test_alif_hp.c.  Their seeds: an idle that
# looks at the doorbell only before it sleeps, a post that says it posted and
# did not, an initialization over any source, and a quiesce that leaves the
# clock's interrupt off.
function(smlm_alif_hp_port_test name case port)
	smlm_alif_hp_test_firmware(alif_hp_${name} SOURCE port_test_alif_hp.c
	    PORT ${port})
	target_sources(alif_hp_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_${case}.c)
	target_include_directories(alif_hp_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(alif_hp_${name} PRIVATE smlm_tables)
endfunction()
smlm_alif_hp_port_test(loop loop plain)
smlm_alif_hp_port_test(loop_seed_doorbell_once loop seed_doorbell_once)
smlm_alif_hp_port_test(post post plain)
smlm_alif_hp_port_test(post_seed_dropped post seed_post_dropped)
smlm_alif_hp_port_test(post_seed_init_unchecked post seed_init_unchecked)
smlm_alif_hp_port_test(post_seed_quiesce_stops_clock post
    seed_quiesce_stops_clock)

# The compiled programs of the ports' shared app test (arm-m/test_app.c),
# when a build is given them: the Makefile's check-alif-hp has app_images.rb
# write their source.  Their seeds: a word expected that no program returned,
# apps never started, and a heap that holds what should fill it.
set(SMLM_APP_IMAGES "" CACHE FILEPATH
    "The app test's programs, app_images.c as app_images.rb wrote it")
if(SMLM_APP_IMAGES)
	smlm_alif_hp_port_test(app app plain)
	target_sources(alif_hp_app PRIVATE ${SMLM_APP_IMAGES})
	foreach(seed IN ITEMS wrong_word no_start room_enough)
		smlm_alif_hp_port_test(app_seed_${seed} app plain)
		target_sources(alif_hp_app_seed_${seed} PRIVATE ${SMLM_APP_IMAGES})
		string(TOUPPER ${seed} definition)
		target_compile_definitions(alif_hp_app_seed_${seed} PRIVATE
		    SMLM_APP_SEED_${definition})
	endforeach()
	get_filename_component(smlm_app_images_dir ${SMLM_APP_IMAGES} DIRECTORY)
	# Every pin of the board's table (arm-m/test_pins.c), with its seed; and
	# the blinking pin (arm-m/test_blink.c), whose images lie beside the app
	# test's.  Its seeds: for the board, an end policy that leaves the pin as
	# it is; and, built only by its test, which expects the stack bound's
	# refusal, a driver whose function no target of the bound names.
	foreach(name IN ITEMS pins seed_wrong_pin blink blink_seed_held
	    seed_stack_driver_unnamed)
		set(test blink)
		if(name MATCHES "pin$|pins")
			set(test pins)
		endif()
		smlm_alif_hp_port_test(${name} ${test} plain)
		target_sources(alif_hp_${name} PRIVATE test_pin.c
		    ${smlm_app_images_dir}/blink_images.c)
	endforeach()
	# The input pins, whose pads the test holds itself, with a program that
	# follows one of them (arm-m/test_input.c); and its seeds, a handler that
	# rings no doorbell, whose loop sleeps on, and one pin of a port served as
	# if the others were not there.
	foreach(name IN ITEMS input seed_input_unrung seed_input_alone)
		smlm_alif_hp_port_test(${name} input plain)
		target_sources(alif_hp_${name} PRIVATE input.c test_pin.c
		    test_input_pad.c
		    ${PROJECT_SOURCE_DIR}/ports/readymade/start.c)
		target_include_directories(alif_hp_${name} PRIVATE
		    ${PROJECT_SOURCE_DIR}/ports/readymade)
		target_compile_options(alif_hp_${name} PRIVATE
		    --embed-dir=${smlm_app_images_dir}/alif-hp)
		target_link_libraries(alif_hp_${name} PRIVATE smlm_slot)
	endforeach()
	target_compile_definitions(alif_hp_seed_input_unrung PRIVATE
	    SMLM_ALIF_HP_SEED_INPUT_UNRUNG)
	target_compile_definitions(alif_hp_seed_input_alone PRIVATE
	    SMLM_ALIF_HP_SEED_INPUT_ALONE)
	set_property(SOURCE ${PROJECT_SOURCE_DIR}/ports/arm-m/test_input.c
	    APPEND PROPERTY OBJECT_DEPENDS
	    ${smlm_app_images_dir}/alif-hp/button.img)
	target_compile_definitions(alif_hp_seed_wrong_pin PRIVATE
	    SMLM_PINS_SEED_WRONG_PIN)
	target_compile_definitions(alif_hp_blink_seed_held PRIVATE
	    SMLM_BLINK_SEED_HELD)
	set(seed alif_hp_seed_stack_driver_unnamed)
	target_compile_definitions(${seed} PRIVATE SMLM_BLINK_SEED_UNNAMED)
	set_target_properties(${seed} ${seed}_stack PROPERTIES
	    EXCLUDE_FROM_ALL ON)
	add_test(NAME ${seed} COMMAND ${CMAKE_COMMAND} --build ${CMAKE_BINARY_DIR}
	    --target ${seed}_stack)
	set_tests_properties(${seed} PROPERTIES PASS_REGULAR_EXPRESSION
	    "stack bound: undeclared_target: the address of unnamed_call")
endif()

# The scripted mode (ports/scripted, shared with the other bare-metal
# ports): one firmware per schedule and one of the changed schedule, whose
# traces the board suite compares with smlm's.
include(${PROJECT_SOURCE_DIR}/ports/scripted/schedules.cmake)
function(smlm_alif_hp_script name schedule)
	smlm_alif_hp_test_firmware(alif_hp_script_${name} SOURCE test_script.c
	    DEFINITIONS SMLM_ALIF_HP_SCHEDULE="${schedule}")
	target_sources(alif_hp_script_${name} PRIVATE
	    ${smlm_scripted}/scripted.c)
	target_include_directories(alif_hp_script_${name} PRIVATE
	    ${smlm_scripted} ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(alif_hp_script_${name} PRIVATE
	    smlm_trace_readers smlm_tables)
endfunction()
foreach(name IN LISTS smlm_schedules)
	smlm_alif_hp_script(${name} ${smlm_scripted}/schedules/${name}.sched)
endforeach()
smlm_alif_hp_script(seed_changed ${smlm_changed_schedule})

# The memory regions' firmware (test_regions.c), one per region left out of
# startup, one whose regions leave out the fault handlers, and one whose
# store goes to DTCM.
smlm_alif_hp_test_firmware(alif_hp_regions SOURCE test_regions.c)
foreach(seed IN ITEMS no_mram_region no_register_region
    regions_not_in_handlers)
	smlm_alif_hp_test_firmware(alif_hp_regions_seed_${seed}
	    SOURCE test_regions.c PORT seed_${seed})
endforeach()
smlm_alif_hp_test_firmware(alif_hp_regions_seed_store_dtcm
    SOURCE test_regions.c DEFINITIONS SMLM_ALIF_HP_SEED_STORE_DTCM)

# The measurement firmware (test_figures.c over the shared measure.c and
# measure_loop.c): the port's costs, and the interpreter's under each
# dispatch strategy.  The costs' vector table names the test's handler for
# the timer, over the port's.  Its seeds: the cycle counter off for part of a
# window, and a port that states half its clock's rate.
function(smlm_alif_hp_figures name case port)
	smlm_alif_hp_test_firmware(alif_hp_${name} SOURCE test_figures.c
	    PORT ${port} DEFINITIONS SMLM_ALIF_HP_CASE_${case} ${ARGN})
	target_sources(alif_hp_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure_dwt.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure_loop.c)
	target_include_directories(alif_hp_${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(alif_hp_${name} PRIVATE smlm_tables)
	if(case STREQUAL costs)
		target_link_options(alif_hp_${name} PRIVATE
		    -Wl,--wrap=smlm_alif_hp_timer_irq)
	endif()
endfunction()
smlm_alif_hp_figures(costs costs plain)
smlm_alif_hp_figures(costs_seed_counter_paused costs plain
    SMLM_MEASURE_SEED_COUNTER_PAUSED)
smlm_alif_hp_figures(costs_seed_half_rate costs seed_half_rate)
foreach(strategy IN LISTS SMLM_DISPATCH_STRATEGIES)
	set(port ${strategy})
	if(strategy STREQUAL SMLM_DISPATCH)
		set(port plain)
	endif()
	smlm_alif_hp_figures(dispatch_${strategy} dispatch ${port})
endforeach()

# The same over compiled programs, when a build is given them.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/programs.cmake)
smlm_measure_programs(alif_hp 131072 16384)

# The start's two firmwares (test_start.c), whose vector tables name
# different entries, after sleds of a number of no-ops, and different stacks,
# below the main stack's top by a number of words.
function(smlm_alif_hp_start name sled below)
	smlm_alif_hp_test_firmware(${name} SOURCE test_start.c
	    ENTRY smlm_alif_hp_start_entry STACK_TOP smlm_alif_hp_start_top
	    DEFINITIONS SMLM_ALIF_HP_START_SLED=${sled}
	    SMLM_ALIF_HP_START_BELOW=${below})
	math(EXPR bytes "4 * ${below}")
	target_link_options(${name} PRIVATE
	    -Wl,--defsym=smlm_alif_hp_start_top=smlm_alif_hp_stack_top-${bytes})
endfunction()
smlm_alif_hp_start(alif_hp_start 0 2)
smlm_alif_hp_start(alif_hp_start_moved 64 34)

# Startup alone writes the memory protection unit, over the port's sources.
# Its seed: a tree with a source that clears the unit's enable and one that
# calls CMSIS-Core's function to, both refused.
set(smlm_chokepoint ${SMLM_RUBY} ${PROJECT_SOURCE_DIR}/test/chokepoint_check.rb)
add_test(NAME alif_hp_mpu_chokepoint COMMAND ${smlm_chokepoint} mpu
    ${CMAKE_CURRENT_SOURCE_DIR} startup.c)
add_test(NAME alif_hp_mpu_chokepoint_seed_refused COMMAND ${smlm_chokepoint}
    mpu ${PROJECT_SOURCE_DIR}/test/chokepoint_seeds/mpu startup.c)
set_tests_properties(alif_hp_mpu_chokepoint_seed_refused PROPERTIES
    PASS_REGULAR_EXPRESSION
    "calls_disable.c: names ARM_MPU_Disable.*clears_control.c: names MPU->CTRL")

# The build reads no header from outside its named inputs
# (include_check.rb), so no file of Alif's device pack: the allowed roots
# are the runtime's sources, CMSIS-Core's headers, the compiler's own
# headers, the generated sources, the table of kinds that smlmc wrote, the
# schedule changed for its seed and the compiled programs.  Every target but the
# seeds is checked.  Its seed: a library whose source includes a stand-in header
# from a directory outside those roots, refused.
execute_process(COMMAND ${CMAKE_C_COMPILER} -print-resource-dir
    OUTPUT_VARIABLE smlm_resource_dir OUTPUT_STRIP_TRAILING_WHITESPACE
    COMMAND_ERROR_IS_FATAL ANY)
set(smlm_include_roots ${PROJECT_SOURCE_DIR}/include ${PROJECT_SOURCE_DIR}/src
    ${PROJECT_SOURCE_DIR}/test ${PROJECT_SOURCE_DIR}/ports/arm-m
    ${PROJECT_SOURCE_DIR}/ports/pins ${PROJECT_SOURCE_DIR}/ports/readymade
    ${SMLM_KINDS} ${smlm_scripted} ${smlm_changed_schedule}
    ${CMAKE_CURRENT_SOURCE_DIR}
    ${smlm_cmsis_core} ${smlm_resource_dir} ${PROJECT_BINARY_DIR}/gen
    ${smlm_app_images_dir})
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
