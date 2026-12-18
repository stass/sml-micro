# SPDX-License-Identifier: BSD-2-Clause
#
# The POSIX port (smlm_posix.h; design section 21), a library that smlm and
# embedding programs link beside the runtime.  It is host glue, plain C11
# with POSIX threads that a host's own toolchain compiles (design section 14,
# "Building the runtime"), so its sources are built as C11 rather than as the
# runtime's C23.
#
# Its suite runs in every host build: plain, ASan and UBSan, and the
# ThreadSanitizer build (SMLM_TSAN), which builds the port's suite alone.
# Two seeded ports must fail it: an alarm that never fires and one that
# fires at once (design section 21, "Verification").

find_package(Threads REQUIRED)

function(smlm_posix_library name)
	add_library(${name} STATIC ${CMAKE_CURRENT_SOURCE_DIR}/port.c)
	target_include_directories(${name} PUBLIC
	    ${CMAKE_CURRENT_SOURCE_DIR} ${PROJECT_SOURCE_DIR}/include)
	target_compile_options(${name} PRIVATE -std=c11)
	target_compile_definitions(${name} PRIVATE ${ARGN})
	target_link_libraries(${name} PUBLIC Threads::Threads)
endfunction()
smlm_posix_library(smlm_posix)

if(NOT SMLM_HOST_TESTS)
	return()
endif()

# The port as its tests build it: with smlm_posix_port() (port_test.h),
# which hands out the port structure.  The library hosts link has none, so
# no host can make an engine outside smlm_posix_init().
smlm_posix_library(smlm_posix_testing SMLM_POSIX_TESTING)

# The unit-test harness of runtime/test, built here too because the
# ThreadSanitizer build does not add that directory.
add_library(smlm_posix_unit STATIC ${PROJECT_SOURCE_DIR}/test/unit.c)
target_include_directories(smlm_posix_unit PUBLIC ${PROJECT_SOURCE_DIR}/test)

if(SMLM_SANITIZE)
	set(posix_test_env ${sanitizer_env})
elseif(SMLM_TSAN)
	set(posix_test_env "TSAN_OPTIONS=halt_on_error=1:second_deadlock_stack=1")
endif()

function(smlm_posix_test name port)
	add_executable(${name} ${CMAKE_CURRENT_SOURCE_DIR}/test/test_posix.c)
	target_link_libraries(${name} PRIVATE ${port} smlmicro smlm_posix_unit)
endfunction()

smlm_posix_test(test_posix smlm_posix_testing)
add_test(NAME test_posix COMMAND test_posix)
if(posix_test_env)
	set_tests_properties(test_posix PROPERTIES
	    ENVIRONMENT "${posix_test_env}")
endif()

# Each seed fails the case that shows it; the plain build runs them, where
# a failure is the case's own and not a sanitizer's.
if(NOT SMLM_SANITIZE AND NOT SMLM_TSAN)
	foreach(seed IN ITEMS NEVER:alarm_past_fires:run_until_stop
	    EARLY:alarm_never_early:result.reason)
		string(REPLACE ":" ";" parts ${seed})
		list(GET parts 0 fault)
		list(GET parts 1 case)
		list(GET parts 2 check)
		string(TOLOWER ${fault} lower)
		smlm_posix_library(smlm_posix_seed_${lower} SMLM_POSIX_TESTING
		    SMLM_POSIX_SEED_ALARM_${fault})
		smlm_posix_test(test_posix_seed_${lower}
		    smlm_posix_seed_${lower})
		add_test(NAME posix_seed_alarm_${lower}_caught
		    COMMAND test_posix_seed_${lower} ${case})
		set_tests_properties(posix_seed_alarm_${lower}_caught
		    PROPERTIES PASS_REGULAR_EXPRESSION
		    "FAIL ${case}: [^\n]*${check}")
	endforeach()
endif()
