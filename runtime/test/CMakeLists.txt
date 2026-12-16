# SPDX-License-Identifier: BSD-2-Clause
#
# The runtime's host tests.  Every test_*.c is one executable on the runner
# in unit.c, and one CTest test.

# The interface header compiles alone, with the runtime's flags.
add_library(header_alone OBJECT header_alone.c)
target_link_libraries(header_alone PRIVATE smlmicro)
target_compile_options(header_alone PRIVATE ${SMLM_FREESTANDING})

# With the runtime's flags a C library header does not compile; without them
# it does, so the refusal comes from the flags.
set(libc_header ${CMAKE_CURRENT_SOURCE_DIR}/compile_seeds/libc_header.c)
list(JOIN SMLM_FREESTANDING "|" freestanding_flags)
add_test(NAME freestanding_refuses_libc_header COMMAND ${CMAKE_COMMAND}
    -DCOMPILER=${CMAKE_C_COMPILER}
    "-DFLAGS=-std=c11|${freestanding_flags}"
    -DSOURCE=${libc_header}
    -DEXPECT=stdio.h
    -P ${CMAKE_CURRENT_SOURCE_DIR}/expect_compile_error.cmake)
add_test(NAME hosted_finds_libc_header COMMAND ${CMAKE_C_COMPILER}
    -std=c11 -fsyntax-only ${libc_header})

add_library(smlm_unit STATIC unit.c)

if(SMLM_SANITIZE)
	# Strict: stack use after return and initialization order are errors,
	# and so are leaks where LeakSanitizer exists (Linux).
	set(asan_options "detect_stack_use_after_return=1")
	string(APPEND asan_options ":check_initialization_order=1")
	string(APPEND asan_options ":strict_init_order=1")
	string(APPEND asan_options ":strict_string_checks=1")
	if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
		string(APPEND asan_options ":detect_leaks=1")
	endif()
	set(sanitizer_env
	    "ASAN_OPTIONS=${asan_options}"
	    "UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1")
endif()

file(GLOB unit_tests CONFIGURE_DEPENDS test_*.c)
foreach(source IN LISTS unit_tests)
	get_filename_component(name "${source}" NAME_WE)
	add_executable(${name} ${source})
	target_link_libraries(${name} PRIVATE smlm_unit smlmicro)
	add_test(NAME ${name} COMMAND ${name})
	if(SMLM_SANITIZE)
		set_tests_properties(${name} PROPERTIES
		    ENVIRONMENT "${sanitizer_env}")
	endif()
endforeach()

# The link rules hold for the runtime as it ships; sanitizer instrumentation
# adds writable data of its own, so they are checked on the plain build.
if(NOT SMLM_SANITIZE)
	find_program(SMLM_RUBY ruby REQUIRED)
	execute_process(COMMAND ${SMLM_RUBY} -e
	    "exit(Gem::Version.new(RUBY_VERSION) >= Gem::Version.new('3.2'))"
	    RESULT_VARIABLE ruby_too_old)
	if(ruby_too_old)
		message(FATAL_ERROR "${SMLM_RUBY}: the link check needs Ruby 3.2 or later")
	endif()
	if(NOT CMAKE_OBJDUMP)
		message(FATAL_ERROR "the link check needs objdump; CMake found none")
	endif()

	foreach(seed static_state thread_state unprefixed_global)
		add_library(link_seed_${seed} STATIC link_seeds/${seed}.c)
		target_compile_options(link_seed_${seed} PRIVATE
		    ${SMLM_FREESTANDING})
	endforeach()

	add_test(NAME link_check COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_SOURCE_DIR}/link_check.rb)
	set_tests_properties(link_check PROPERTIES ENVIRONMENT
	    "OBJDUMP=${CMAKE_OBJDUMP};SMLM_RUNTIME=$<TARGET_FILE:smlmicro>;SMLM_SEED_STATIC_STATE=$<TARGET_FILE:link_seed_static_state>;SMLM_SEED_THREAD_STATE=$<TARGET_FILE:link_seed_thread_state>;SMLM_SEED_UNPREFIXED_GLOBAL=$<TARGET_FILE:link_seed_unprefixed_global>")
endif()
