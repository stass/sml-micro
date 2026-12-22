# SPDX-License-Identifier: BSD-2-Clause
#
# The nRF54L15 port's host tests: its pure decisions, built for the machine
# the build runs on: the GRTC's (grtc.h) and the EasyDMA range check
# (dma.h), at the bounds of the linked RAM.  Each seed builds the same test
# with one decision broken, and the test must fail.

function(smlm_nrf54l15_host_test test)
	foreach(variant IN ITEMS plain ${ARGN})
		set(name nrf54l15_${test}_${variant})
		add_executable(${name} ${CMAKE_CURRENT_FUNCTION_LIST_DIR}/test_${test}.c)
		target_include_directories(${name} PRIVATE
		    ${CMAKE_CURRENT_FUNCTION_LIST_DIR} ${PROJECT_SOURCE_DIR}/include)
		add_test(NAME ${name} COMMAND ${name})
		if(NOT variant STREQUAL plain)
			target_compile_definitions(${name} PRIVATE
			    SMLM_NRF54L15_${variant})
			set_tests_properties(${name} PROPERTIES WILL_FAIL ON)
		endif()
	endforeach()
endfunction()

smlm_nrf54l15_host_test(grtc SEED_IGNORE_OVERFLOW SEED_CUT_TIME)
smlm_nrf54l15_host_test(dma SEED_DMA_END)
smlm_nrf54l15_host_test(window SEED_WRAPPED_WINDOW)
