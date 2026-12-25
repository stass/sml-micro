# SPDX-License-Identifier: BSD-2-Clause
#
# What a Zephyr firmware of this core links of ours, compiled with the
# runtime by the runtime's compiler: one archive for each case of the port's
# test firmware, beside the runtime's own.  The build identifier is the board
# runner's rule, the first word of the SHA-256 of the firmware's name.  An
# archive needs nothing of Zephyr, and none is built unless a Zephyr target
# asks for it.
include(${PROJECT_SOURCE_DIR}/ports/scripted/schedules.cmake)
set(smlm_zephyr ${CMAKE_CURRENT_LIST_DIR})
set(smlm_arm_m ${PROJECT_SOURCE_DIR}/ports/arm-m)

function(smlm_zephyr_archive name)
	string(SHA256 build zephyr_${name})
	string(SUBSTRING ${build} 0 8 build)
	add_library(smlm_zephyr_${name} STATIC EXCLUDE_FROM_ALL
	    ${smlm_zephyr}/run.c ${smlm_zephyr}/port.c ${ARGN})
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
	smlm_zephyr_archive(script_${name} ${smlm_zephyr}/test_script.c
	    ${smlm_scripted}/scripted.c)
	target_compile_definitions(smlm_zephyr_script_${name} PRIVATE
	    SMLM_ZEPHYR_SCHEDULE="${schedule}")
endfunction()

smlm_zephyr_case(fault FAULT)
smlm_zephyr_case(stack STACK)
# Each seed runs the test that must fail it, over what the firmware's build
# puts in place of a function of the port.
foreach(name IN ITEMS clock seed_alarm)
	smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/test_clock.c)
endforeach()
foreach(name IN ITEMS wake seed_idle seed_window seed_post)
	smlm_zephyr_port_test(${name} TEST ${smlm_zephyr}/test_wake.c)
endforeach()
smlm_zephyr_port_test(post TEST ${smlm_arm_m}/test_post.c)
foreach(name IN LISTS smlm_schedules)
	smlm_zephyr_script(${name} ${smlm_scripted}/schedules/${name}.sched)
endforeach()
smlm_zephyr_script(seed_changed ${smlm_changed_schedule})
if(SMLM_APP_IMAGES)
	foreach(name IN ITEMS app seed_thread seed_priority)
		smlm_zephyr_port_test(${name} APP ${smlm_arm_m}/test_app.c
		    ${SMLM_APP_IMAGES})
	endforeach()
	get_filename_component(images ${SMLM_APP_IMAGES} DIRECTORY)
	smlm_zephyr_port_test(tick TEST ${smlm_arm_m}/test_tick.c
	    ${smlm_arm_m}/tick_images.c)
	target_compile_options(smlm_zephyr_tick PRIVATE --embed-dir=${images})
endif()
