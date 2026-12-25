# SPDX-License-Identifier: BSD-2-Clause
#
# The bare-metal port for QEMU's mps3-an547 machine (Arm's AN547 image for
# the MPS3 board, a Cortex-M55 in Corstone SSE-300): its firmware, linked by
# lld, and its tests, which run each firmware under QEMU (qemu_run.rb) and
# the link check on the runtime archive as this toolchain builds it.
# Configured by the top-level Makefile's check-qemu with toolchain.cmake and
# SMLM_PORT=an547.  QEMU tests architecture, never timing.

find_program(SMLM_LLD NAMES ld.lld REQUIRED)
find_program(SMLM_QEMU NAMES qemu-system-arm REQUIRED)
set(SMLM_ARM_RUNTIMES "" CACHE PATH
    "The multilib directory of Arm's toolchain for embedded for this core: \
lib/clang-runtimes/arm-none-eabi/armv8.1m.main_hard_fpdp_nomve_unaligned")
foreach(library libclang_rt.builtins.a libc.a)
	if(NOT EXISTS "${SMLM_ARM_RUNTIMES}/lib/${library}")
		message(FATAL_ERROR "The AN547 firmware links ${library} from "
		    "Arm Toolchain for Embedded: set "
		    "SMLM_ARM_RUNTIMES to its multilib directory for the M55 with "
		    "a double-precision FPU and no MVE, "
		    "<toolchain>/lib/clang-runtimes/arm-none-eabi/"
		    "armv8.1m.main_hard_fpdp_nomve_unaligned; "
		    "\"${SMLM_ARM_RUNTIMES}/lib/${library}\" does not exist")
	endif()
endforeach()

# The port's code: hosted by no C library, with the runtime's warnings.  A
# port may hold static state (an interrupt handler has no argument to carry
# a pointer), so the runtime's link rules do not apply to it.
include(${PROJECT_SOURCE_DIR}/ports/scripted/schedules.cmake)
# One port library over the build's runtime, and one over a runtime whose
# computed-goto loop lies in sections of its own, which an547.ld puts in data
# memory.  The scripted mode (ports/scripted, shared with the other bare-metal
# ports) reads schedules with the runtime's readers.
smlm_runtime_archive(smlmicro_loop_in_ram SMLM_DISPATCH_IS_GOTO
    SMLM_LOOP_IN_RAM)
foreach(runtime IN ITEMS smlmicro smlmicro_loop_in_ram)
	string(REPLACE smlmicro smlm_an547 port ${runtime})
	add_library(${port} STATIC startup.c uart.c clock.c idle.c
	    scripted_port.c ${smlm_scripted}/scripted.c)
	target_compile_options(${port} PRIVATE ${SMLM_FREESTANDING})
	target_include_directories(${port} PRIVATE ${PROJECT_SOURCE_DIR}/src
	    PUBLIC ${smlm_scripted})
	target_link_libraries(${port} PUBLIC ${runtime} smlm_trace_readers
	    PRIVATE smlm_tables)
endforeach()

# The whole-program stack bound of every firmware, on its one stack.
include(${PROJECT_SOURCE_DIR}/ports/arm-m/stack_bound.cmake)

# One firmware: a test program over the port and the runtime.  The link
# takes nothing implicitly: the linker script places every section and
# asserts the runtime's writable sections empty, the builtins give the
# run-time ABI helpers, and the C library gives the memory functions alone
# (the runtime and the port call no other).
# A firmware of its sources over the build's runtime, or over the one with
# its loop in data memory when LOOP_IN_RAM is among them.
function(smlm_an547_firmware name)
	cmake_parse_arguments(PARSE_ARGV 1 arg "LOOP_IN_RAM" "" "")
	set(suffix)
	if(arg_LOOP_IN_RAM)
		set(suffix _loop_in_ram)
	endif()
	add_executable(${name} ${arg_UNPARSED_ARGUMENTS})
	target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING})
	target_link_libraries(${name} PRIVATE smlm_an547${suffix}
	    ${SMLM_ARM_RUNTIMES}/lib/libc.a
	    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
	target_link_options(${name} PRIVATE -nostdlib --ld-path=${SMLM_LLD}
	    -Wl,-T,${CMAKE_CURRENT_SOURCE_DIR}/an547.ld -Wl,--gc-sections
	    -Wl,-Map,$<TARGET_FILE:${name}>.map)
	set_target_properties(${name} PROPERTIES SUFFIX .elf
	    LINK_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/an547.ld)
	smlm_stack_bound(${name} MCPU cortex-m55 VECTORS smlm_an547_vectors
	    CODE .text,.loop
	    BOUNDARIES smlm_an547_data_start
	    STACK smlm_an547_stack_limit,smlm_an547_stack_top
	    IR smlmicro${suffix})
endfunction()

# Each firmware's test: its run under QEMU must end with the status given.
function(smlm_an547_test name status)
	add_test(NAME qemu_${name} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_SOURCE_DIR}/qemu_run.rb --qemu ${SMLM_QEMU}
	    --timeout 60 --expect-status ${status}
	    --log ${CMAKE_CURRENT_BINARY_DIR}/${name}.log
	    $<TARGET_FILE:${name}>)
endfunction()

smlm_an547_firmware(an547_engine test_engine.c)
smlm_an547_test(an547_engine 0)
smlm_an547_firmware(an547_engine_loop_in_ram LOOP_IN_RAM test_engine.c)
smlm_an547_test(an547_engine_loop_in_ram 0)
smlm_an547_firmware(an547_fault test_fault.c)
smlm_an547_test(an547_fault 3)
smlm_an547_firmware(an547_clock test_clock.c)
smlm_an547_test(an547_clock 0)
# The ports' shared tests (arm-m/port_test.h), over port_test_an547.c.  The
# post test reads the engine's ring, as the runtime's host tests do.
foreach(case IN ITEMS loop post)
	smlm_an547_firmware(an547_${case} port_test_an547.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_${case}.c)
	target_include_directories(an547_${case} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(an547_${case} PRIVATE smlm_tables)
	smlm_an547_test(an547_${case} 0)
endforeach()
smlm_an547_firmware(an547_reset test_reset.c)
smlm_an547_test(an547_reset 0)

# The compiled programs of the ports' shared app test (arm-m/test_app.c), in
# the source that the Makefile has app_images.rb write; and its seeds, a word
# expected that no program returned, apps never started, and a heap that
# holds what should fill it, each failing at its own line.
set(SMLM_APP_IMAGES "" CACHE FILEPATH
    "The app test's programs, app_images.c as app_images.rb wrote it")
if(NOT EXISTS "${SMLM_APP_IMAGES}")
	message(FATAL_ERROR "The app test loads compiled programs: set "
	    "SMLM_APP_IMAGES to their source (make check C=qemu writes it)")
endif()
function(smlm_an547_app name)
	cmake_parse_arguments(PARSE_ARGV 1 arg "LOOP_IN_RAM" "" "")
	set(loop)
	if(arg_LOOP_IN_RAM)
		set(loop LOOP_IN_RAM)
	endif()
	smlm_an547_firmware(${name} ${loop} port_test_an547.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_app.c ${SMLM_APP_IMAGES})
	target_compile_definitions(${name} PRIVATE ${arg_UNPARSED_ARGUMENTS})
	target_include_directories(${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(${name} PRIVATE smlm_run_lines smlm_tables)
endfunction()
# What programs that state no size reserve (arm-m/test_default_memory.c), whose
# images lie beside the app test's; and its seed, a larger default memory.
get_filename_component(images ${SMLM_APP_IMAGES} DIRECTORY)
foreach(seed IN ITEMS "" _seed_raised)
	set(name an547_default_memory${seed})
	smlm_an547_firmware(${name} port_test_an547.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c
	    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_default_memory.c
	    ${PROJECT_SOURCE_DIR}/ports/readymade/start.c)
	target_compile_options(${name} PRIVATE --embed-dir=${images})
	target_include_directories(${name} PRIVATE
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src
	    ${PROJECT_SOURCE_DIR}/ports/readymade)
	target_link_libraries(${name} PRIVATE smlm_slot smlm_tables)
endforeach()
target_compile_definitions(an547_default_memory_seed_raised PRIVATE
    SMLM_DEFAULT_MEMORY_SEED_RAISED)
smlm_an547_test(an547_default_memory 0)
smlm_an547_test(an547_default_memory_seed_raised 1)
set_tests_properties(qemu_an547_default_memory_seed_raised PROPERTIES
    PASS_REGULAR_EXPRESSION "nine processes: room")
function(smlm_an547_app_seed seed line)
	string(TOUPPER ${seed} definition)
	smlm_an547_app(an547_app_seed_${seed} SMLM_APP_SEED_${definition})
	smlm_an547_test(an547_app_seed_${seed} 1)
	set_tests_properties(qemu_an547_app_seed_${seed} PROPERTIES
	    PASS_REGULAR_EXPRESSION "${line} [0-9a-f]+")
endfunction()
smlm_an547_app(an547_app)
smlm_an547_test(an547_app 0)
smlm_an547_app(an547_app_loop_in_ram LOOP_IN_RAM)
smlm_an547_test(an547_app_loop_in_ram 0)
smlm_an547_app_seed(wrong_word "list: returned")
smlm_an547_app_seed(no_start "list: not ended")
smlm_an547_app_seed(room_enough "heap_limit_beside_return: ended by")

# The scripted mode: one firmware per schedule of ports/scripted/schedules/,
# which test_script.c links in by #embed, each replayed under QEMU and by
# smlm of this host, whose traces script_check.rb compares byte for byte.  The
# Makefile builds that smlm for the host and names it in SMLM_HOST_SMLM.
# Statuses: the firmware's (scripted.h, SMLM_SCRIPTED_) and smlm's
# (tools/smlm/host_loop.h: 0, 118 refused, 120 diverged).
set(SMLM_HOST_SMLM "" CACHE FILEPATH "smlm built for this host")
if(NOT EXISTS "${SMLM_HOST_SMLM}")
	message(FATAL_ERROR "The scripted mode's tests compare with smlm on "
	    "this host: set SMLM_HOST_SMLM to it (make check C=qemu builds it)")
endif()
function(smlm_an547_script name status smlm_status)
	set(schedule ${smlm_scripted}/schedules/${name}.sched)
	smlm_an547_firmware(an547_script_${name} test_script.c)
	target_compile_definitions(an547_script_${name} PRIVATE
	    SMLM_AN547_SCHEDULE="${schedule}")
	add_test(NAME qemu_script_${name} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_SOURCE_DIR}/script_check.rb --qemu ${SMLM_QEMU}
	    --timeout 60 --smlm ${SMLM_HOST_SMLM} --schedule ${schedule}
	    --log ${CMAKE_CURRENT_BINARY_DIR}/an547_script_${name}.log
	    --expect-status ${status} --expect-smlm-status ${smlm_status}
	    $<TARGET_FILE:an547_script_${name}>)
endfunction()
smlm_an547_script(follow 0 0)
smlm_an547_script(malformed 2 118)
smlm_an547_script(ring_full 2 118)
smlm_an547_script(diverge 4 120)
smlm_an547_script(load 2 118)

set(SMLM_SANITIZE OFF)
include(${PROJECT_SOURCE_DIR}/test/link_check.cmake)
# The machine instructions of a copy of a slot, an addition of a constant, a
# branch on zero and a field read, each with its jump to the next step.
set(SMLM_STEP_SIZES_switch MOV=14 ADDOI=20 JNZ=15 LDF=37)
set(SMLM_STEP_SIZES_goto MOV=13 ADDOI=16 JNZ=15 LDF=37)
set(SMLM_STEP_SIZES_tail MOV=11 ADDOI=14 JNZ=12 LDF=35)
include(${PROJECT_SOURCE_DIR}/ports/arm-m/step_code.cmake)
