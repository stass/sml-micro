# SPDX-License-Identifier: BSD-2-Clause
#
# The Alif DevKit HP port's host tests: the receive of the runner's line
# (receive.h), a pure decision, built for the machine the build runs on.
# alif_hp_receive runs the run frame's line cases; each seed builds it with
# one decision broken, and the test must fail.  alif_hp_receive_fuzz runs
# the receive's fuzz target (fuzz_receive.h) over inputs drawn from fixed
# seeds; a fuzzing build also links the target for libFuzzer.
# alif_hp_timer runs the engine's timer (timer.h) over a model of the
# counter and its compare, with the port's figures and again with a compare
# write that takes effect after the reading behind it; each seed breaks one
# decision or one figure, and the test must fail.

set(smlm_alif_hp_dir ${CMAKE_CURRENT_LIST_DIR})

foreach(variant IN ITEMS plain SEED_NO_BOUND SEED_LINE_UNCHECKED)
	set(name alif_hp_receive_${variant})
	add_executable(${name} ${smlm_alif_hp_dir}/test_receive.c
	    ${smlm_alif_hp_dir}/receive.c)
	target_include_directories(${name} PRIVATE ${smlm_alif_hp_dir}
	    ${smlm_alif_hp_dir}/../../include)
	target_link_libraries(${name} PRIVATE smlm_fuzz_run_line)
	add_test(NAME ${name} COMMAND ${name})
	if(NOT variant STREQUAL plain)
		target_compile_definitions(${name} PRIVATE
		    SMLM_ALIF_HP_${variant})
		set_tests_properties(${name} PROPERTIES WILL_FAIL ON)
	endif()
endforeach()

add_executable(alif_hp_receive_fuzz ${smlm_alif_hp_dir}/test_receive_fuzz.c
    ${smlm_alif_hp_dir}/fuzz_receive.c ${smlm_alif_hp_dir}/receive.c)
target_include_directories(alif_hp_receive_fuzz PRIVATE ${smlm_alif_hp_dir}
    ${smlm_alif_hp_dir}/../../include)
target_link_libraries(alif_hp_receive_fuzz PRIVATE smlm_fuzz_run_line)
add_test(NAME alif_hp_receive_fuzz COMMAND alif_hp_receive_fuzz)

if(SMLM_FUZZER)
	add_executable(fuzz_alif_hp_receive
	    ${smlm_alif_hp_dir}/fuzz_receive_entry.c
	    ${smlm_alif_hp_dir}/fuzz_receive.c ${smlm_alif_hp_dir}/receive.c)
	target_include_directories(fuzz_alif_hp_receive PRIVATE
	    ${smlm_alif_hp_dir} ${smlm_alif_hp_dir}/../../include)
	target_link_libraries(fuzz_alif_hp_receive PRIVATE smlm_run_lines)
	target_link_options(fuzz_alif_hp_receive PRIVATE -fsanitize=fuzzer)
endif()

# A timer test NAME, with these definitions in the timer and the test.  A
# seed's, given FINDS, passes when the test reports that finding.
function(smlm_alif_hp_timer_test name)
	cmake_parse_arguments(PARSE_ARGV 1 arg "" "FINDS" "DEFINITIONS")
	add_executable(${name} ${smlm_alif_hp_dir}/test_timer.c
	    ${smlm_alif_hp_dir}/timer.c)
	target_include_directories(${name} PRIVATE ${smlm_alif_hp_dir})
	target_compile_definitions(${name} PRIVATE ${arg_DEFINITIONS})
	add_test(NAME ${name} COMMAND ${name})
	if(arg_FINDS)
		set_tests_properties(${name} PROPERTIES
		    PASS_REGULAR_EXPRESSION "${arg_FINDS}")
	endif()
endfunction()

smlm_alif_hp_timer_test(alif_hp_timer)
smlm_alif_hp_timer_test(alif_hp_timer_late_post
    DEFINITIONS SMLM_ALIF_HP_TEST_LATE_POST SMLM_ALIF_HP_POST_TICKS=64u)
smlm_alif_hp_timer_test(alif_hp_timer_seed_late_post_ignored
    DEFINITIONS SMLM_ALIF_HP_TEST_LATE_POST FINDS "stalled: taken late by")
smlm_alif_hp_timer_test(alif_hp_timer_seed_exit_by_delta
    DEFINITIONS SMLM_ALIF_HP_POST_TICKS=256u
    FINDS "every distance: compare writes in one settling")
smlm_alif_hp_timer_test(alif_hp_timer_seed_no_delta
    DEFINITIONS SMLM_ALIF_HP_DELTA_TICKS=0u
    FINDS "every distance: register accesses")
smlm_alif_hp_timer_test(alif_hp_timer_seed_deadline_only
    DEFINITIONS "SMLM_ALIF_HP_HORIZON_TICKS=(UINT64_C(1) << 62)"
    FINDS "never: the time is off by")
smlm_alif_hp_timer_test(alif_hp_timer_seed_leave_on_write
    DEFINITIONS SMLM_ALIF_HP_SEED_LEAVE_ON_WRITE
    FINDS "stalled: taken late by")
smlm_alif_hp_timer_test(alif_hp_timer_seed_take_near
    DEFINITIONS SMLM_ALIF_HP_SEED_TAKE_NEAR
    FINDS "near: taken by the settling that set it")
smlm_alif_hp_timer_test(alif_hp_timer_seed_form_high
    DEFINITIONS SMLM_ALIF_HP_SEED_FORM_HIGH FINDS "form: a reading formed")
smlm_alif_hp_timer_test(alif_hp_timer_seed_clear_last
    DEFINITIONS SMLM_ALIF_HP_SEED_CLEAR_LAST FINDS "stalled: taken late by")
