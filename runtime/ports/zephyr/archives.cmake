# SPDX-License-Identifier: BSD-2-Clause
#
# What a Zephyr firmware of this core links of ours, compiled with the
# runtime by the runtime's compiler: one archive for each case of the port's
# test firmware, beside the runtime's own.  One whose name begins with radio_
# is for a firmware with a radio, and runs its test while that sends.  The build identifier is the board
# runner's rule, the first word of the SHA-256 of the firmware's name.  An
# archive needs nothing of Zephyr, and none is built unless a Zephyr target
# asks for it.
include(${PROJECT_SOURCE_DIR}/ports/scripted/schedules.cmake)
include(${PROJECT_SOURCE_DIR}/ports/arm-m/float_steps.cmake)
include(${PROJECT_SOURCE_DIR}/ports/arm-m/stack_bound.cmake)
set(smlm_zephyr ${CMAKE_CURRENT_LIST_DIR})
set(smlm_arm_m ${PROJECT_SOURCE_DIR}/ports/arm-m)

function(smlm_zephyr_archive name)
	string(SHA256 build zephyr_${name})
	string(SUBSTRING ${build} 0 8 build)
	add_library(smlm_zephyr_${name} STATIC EXCLUDE_FROM_ALL
	    ${smlm_zephyr}/run.c ${smlm_zephyr}/port.c ${ARGN})
	if(name MATCHES "^radio_")
		target_sources(smlm_zephyr_${name} PRIVATE
		    ${smlm_zephyr}/test_radio.c)
		target_compile_definitions(smlm_zephyr_${name} PRIVATE
		    SMLM_ZEPHYR_RADIO)
	endif()
	target_compile_options(smlm_zephyr_${name} PRIVATE ${SMLM_FREESTANDING}
	    -ffunction-sections -fdata-sections)
	target_compile_definitions(smlm_zephyr_${name} PRIVATE
	    SMLM_ZEPHYR_BUILD=0x${build}u)
	target_include_directories(smlm_zephyr_${name} PRIVATE ${smlm_zephyr}
	    ${smlm_arm_m} ${PROJECT_SOURCE_DIR}/src ${smlm_scripted})
	target_link_libraries(smlm_zephyr_${name} PRIVATE smlmicro
	    smlm_run_lines smlm_tables smlm_trace_readers)
endfunction()

# A case of test_zephyr.c.
function(smlm_zephyr_case name case)
	smlm_zephyr_archive(${name} ${smlm_zephyr}/test_zephyr.c ${ARGN})
	target_compile_definitions(smlm_zephyr_${name} PRIVATE
	    SMLM_ZEPHYR_CASE_${case})
endfunction()

# A test to the contract of arm-m/port_test.h, in the sources given.
function(smlm_zephyr_port_test name case)
	smlm_zephyr_case(${name} ${case} ${smlm_zephyr}/port_test_zephyr.c
	    ${smlm_arm_m}/port_test.c ${ARGN})
endfunction()

function(smlm_zephyr_script name schedule)
	smlm_zephyr_archive(${name} ${smlm_zephyr}/test_script.c
	    ${smlm_scripted}/scripted.c)
	target_compile_definitions(smlm_zephyr_${name} PRIVATE
	    SMLM_ZEPHYR_SCHEDULE="${schedule}")
endfunction()

# A fault of arm-m/fault_cases.c.
function(smlm_zephyr_fault name case)
	smlm_zephyr_case(${name} FAULT ${smlm_arm_m}/fault_cases.c)
	target_compile_definitions(smlm_zephyr_${name} PRIVATE
	    SMLM_FAULT_CASE_${case})
endfunction()

smlm_zephyr_fault(fault undefined)
smlm_zephyr_fault(radio_fault undefined)
foreach(case IN ITEMS loop_store data_run)
	smlm_zephyr_fault(${case} ${case})
	smlm_zephyr_fault(seed_unprotected_${case} ${case})
endforeach()
smlm_zephyr_case(stack STACK)
# Each seed runs the test that must fail it, over what the firmware's build
# puts in place of a function of the port.
foreach(name IN ITEMS clock seed_alarm radio_clock radio_seed_lock
    radio_seed_settings)
	smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/test_clock.c)
endforeach()
foreach(name IN ITEMS wake seed_idle seed_window seed_post radio_wake)
	smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/test_wake.c)
endforeach()
foreach(name IN ITEMS radio_sleep radio_seed_domain)
	smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/measure/test_sleep.c)
endforeach()
smlm_zephyr_port_test(post TEST ${smlm_arm_m}/test_post.c)
smlm_zephyr_port_test(radio_post TEST ${smlm_arm_m}/test_post.c)
foreach(name IN ITEMS float seed_registers seed_helper radio_float)
	smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/test_float.c
	    ${smlm_float_step_pass})
	target_include_directories(smlm_zephyr_${name} PRIVATE
	    ${smlm_float_step_dir})
endforeach()
foreach(name IN LISTS smlm_schedules)
	smlm_zephyr_script(script_${name}
	    ${smlm_scripted}/schedules/${name}.sched)
	smlm_zephyr_script(radio_script_${name}
	    ${smlm_scripted}/schedules/${name}.sched)
endforeach()
smlm_zephyr_script(script_seed_changed ${smlm_changed_schedule})
# The compiled programs' cycles, with a heap and a stack as large as the
# bare-metal port's.
if(SMLM_BENCH_PROGRAMS)
	set(smlm_program_radio_programs SMLM_ZEPHYR_RADIO_WAITS)
	foreach(name IN ITEMS programs radio_programs)
		smlm_zephyr_archive(${name} ${smlm_zephyr}/measure/test_programs.c
		    ${smlm_arm_m}/measure.c ${smlm_arm_m}/measure_programs.c
		    ${SMLM_BENCH_PROGRAMS})
		target_compile_definitions(smlm_zephyr_${name} PRIVATE
		    SMLM_MEASURE_HEAP_WORDS=32768 SMLM_MEASURE_PROCESS_WORDS=2048
			    ${smlm_program_${name}})
		target_include_directories(smlm_zephyr_${name} PRIVATE
		    ${smlm_zephyr}/measure ${PROJECT_SOURCE_DIR}/test)
		target_include_directories(smlm_zephyr_${name} SYSTEM PRIVATE
		    ${SMLM_CMSIS}/CMSIS/Core/Include)
	endforeach()
endif()
# The evidence of the bound of the engine thread's stack.
smlm_stack_ir(smlmicro)
if(SMLM_APP_IMAGES)
	foreach(name IN ITEMS app seed_thread seed_priority radio_app)
		smlm_zephyr_port_test(${name} APP ${smlm_arm_m}/test_app.c
		    ${SMLM_APP_IMAGES})
	endforeach()
	get_filename_component(images ${SMLM_APP_IMAGES} DIRECTORY)
	foreach(name IN ITEMS tick radio_tick)
		smlm_zephyr_port_test(${name} TEST ${smlm_arm_m}/test_tick.c
		    ${smlm_arm_m}/test_program.c ${smlm_arm_m}/tick_images.c)
		target_compile_options(smlm_zephyr_${name} PRIVATE
		    --embed-dir=${images})
	endforeach()
	# A test of the devices of the board's table.  Port P2, the last, has 11 pins.
	function(smlm_zephyr_device_test name test seed)
		smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/${test}
		    ${smlm_zephyr}/pins.c ${smlm_zephyr}/pwm.c ${smlm_zephyr}/analog.c
		    ${smlm_zephyr}/test_to_end.c
		    ${smlm_zephyr}/nrf54l15/board.c
		    ${PROJECT_SOURCE_DIR}/ports/pins/pin_driver.c
		    ${PROJECT_SOURCE_DIR}/ports/pins/input_driver.c
		    ${PROJECT_SOURCE_DIR}/ports/pins/pwm_driver.c
		    ${PROJECT_SOURCE_DIR}/ports/pins/analog_driver.c ${ARGN})
		target_include_directories(smlm_zephyr_${name} PRIVATE
		    ${smlm_zephyr}/nrf54l15 ${PROJECT_SOURCE_DIR}/ports/pins)
		target_compile_options(smlm_zephyr_${name} PRIVATE
		    --embed-dir=${images})
		target_compile_definitions(smlm_zephyr_${name} PRIVATE ${seed}
		    SMLM_PINS=75)
		target_link_libraries(smlm_zephyr_${name} PRIVATE smlm_kinds)
	endfunction()
	# The outputs on PWM channels.  The seeds: a wave whose period and pulse
	# are exchanged; a level that is a wave one step short of its period; and a
	# new period written under a wave.
	foreach(name IN ITEMS lights radio_lights lights_exchanged
	    lights_level_short lights_period_at_once)
		string(REPLACE lights SMLM_ZEPHYR_SEED seed ${name})
		string(TOUPPER ${seed} seed)
		smlm_zephyr_device_test(${name} test_lights.c ${seed}
		    ${smlm_zephyr}/led1_images.c)
	endforeach()
	# The plain pins, with a program that follows one of them.  The seeds: a
	# change behind the look that is not told, an end that leaves its asking,
	# and a report that rings no doorbell.
	smlm_zephyr_device_test(pins test_plain_pins.c "")
	smlm_zephyr_device_test(radio_pins test_plain_pins.c "")
	smlm_zephyr_device_test(pins_change_untold test_plain_pins.c
	    SMLM_INPUT_SEED_CHANGE_UNTOLD)
	smlm_zephyr_device_test(pins_reset_keeps test_plain_pins.c
	    SMLM_INPUT_SEED_RESET_KEEPS)
	smlm_zephyr_device_test(pins_unrung test_plain_pins.c
	    SMLM_ZEPHYR_SEED_UNRUNG)
	# The analog input, with a program that dims LED1 by it.  The seed is in the
	# firmware around it: a converter connected to another pad.
	foreach(name IN ITEMS analog radio_analog seed_input)
		smlm_zephyr_device_test(${name} test_analog.c "")
	endforeach()
	# Each starts the radio itself, behind what it takes without one.
	foreach(name IN ITEMS stop masked seed_hold)
		set(test ${name})
		if(name STREQUAL "seed_hold")
			set(test masked)
		endif()
		smlm_zephyr_port_test(radio_${name} TEST
		    ${smlm_zephyr}/test_${test}.c ${smlm_arm_m}/test_program.c)
		target_compile_options(smlm_zephyr_radio_${name} PRIVATE
		    --embed-dir=${images})
		target_compile_definitions(smlm_zephyr_radio_${name} PRIVATE
		    SMLM_ZEPHYR_RADIO_WAITS)
	endforeach()
endif()
