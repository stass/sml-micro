# SPDX-License-Identifier: BSD-2-Clause
#
# The host test of what the M-profile ports share: the check of a
# measurement window (measure_window.h), a pure decision, built for the
# machine the build runs on.  Its seed builds it with the expected count
# wrapping as the cycle counter does, and the test must fail.

foreach(variant IN ITEMS plain SEED_WRAPPED_WINDOW)
	set(name measure_window_${variant})
	add_executable(${name} ${CMAKE_CURRENT_LIST_DIR}/test_measure_window.c)
	add_test(NAME ${name} COMMAND ${name})
	if(NOT variant STREQUAL plain)
		target_compile_definitions(${name} PRIVATE
		    SMLM_MEASURE_${variant})
		set_tests_properties(${name} PROPERTIES WILL_FAIL ON)
	endif()
endforeach()
