# SPDX-License-Identifier: BSD-2-Clause
#
# The nRF54L15 port's host tests: the GRTC's decisions (grtc.h), which are
# pure, built for the machine the build runs on.  Each seed builds the same
# test with one decision broken, and the test must fail.

foreach(variant IN ITEMS plain SEED_IGNORE_OVERFLOW SEED_CUT_TIME)
	set(name nrf54l15_grtc_${variant})
	add_executable(${name} ${CMAKE_CURRENT_LIST_DIR}/test_grtc.c)
	target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_LIST_DIR}
	    ${PROJECT_SOURCE_DIR}/include)
	add_test(NAME ${name} COMMAND ${name})
	if(NOT variant STREQUAL plain)
		target_compile_definitions(${name} PRIVATE
		    SMLM_NRF54L15_${variant})
		set_tests_properties(${name} PROPERTIES WILL_FAIL ON)
	endif()
endforeach()
