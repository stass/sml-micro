# SPDX-License-Identifier: BSD-2-Clause
#
# The Alif DevKit HP port's host tests: the receive of the runner's line
# (receive.h), a pure decision, built for the machine the build runs on.
# alif_hp_receive runs the run frame's line cases; each seed builds it with
# one decision broken, and the test must fail.  alif_hp_receive_fuzz runs
# the receive's fuzz target (fuzz_receive.h) over inputs drawn from fixed
# seeds; a fuzzing build also links the target for libFuzzer.

set(smlm_alif_hp_dir ${CMAKE_CURRENT_LIST_DIR})

foreach(variant IN ITEMS plain SEED_NO_BOUND SEED_LINE_UNCHECKED)
	set(name alif_hp_receive_${variant})
	add_executable(${name} ${smlm_alif_hp_dir}/test_receive.c
	    ${smlm_alif_hp_dir}/receive.c)
	target_include_directories(${name} PRIVATE ${smlm_alif_hp_dir})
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
target_include_directories(alif_hp_receive_fuzz PRIVATE ${smlm_alif_hp_dir})
target_link_libraries(alif_hp_receive_fuzz PRIVATE smlm_fuzz_run_line)
add_test(NAME alif_hp_receive_fuzz COMMAND alif_hp_receive_fuzz)

if(SMLM_FUZZER)
	add_executable(fuzz_alif_hp_receive
	    ${smlm_alif_hp_dir}/fuzz_receive_entry.c
	    ${smlm_alif_hp_dir}/fuzz_receive.c ${smlm_alif_hp_dir}/receive.c)
	target_include_directories(fuzz_alif_hp_receive PRIVATE
	    ${smlm_alif_hp_dir})
	target_link_libraries(fuzz_alif_hp_receive PRIVATE smlm_run_lines)
	target_link_options(fuzz_alif_hp_receive PRIVATE -fsanitize=fuzzer)
endif()
