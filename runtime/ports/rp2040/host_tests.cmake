# SPDX-License-Identifier: BSD-2-Clause
#
# The RP2040 port's host test: the bound on the USB host's control requests
# (control.h), built for the machine the build runs on.  The seed builds the
# same test with the bound dropped, and the test must fail.

foreach(variant IN ITEMS plain SEED_DIRECTION_IGNORED)
	set(name rp2040_control_${variant})
	add_executable(${name} ${CMAKE_CURRENT_LIST_DIR}/test_control.c)
	target_include_directories(${name} PRIVATE ${CMAKE_CURRENT_LIST_DIR})
	add_test(NAME ${name} COMMAND ${name})
	if(NOT variant STREQUAL plain)
		target_compile_definitions(${name} PRIVATE SMLM_RP2040_${variant})
		set_tests_properties(${name} PROPERTIES WILL_FAIL ON)
	endif()
endforeach()
