# SPDX-License-Identifier: BSD-2-Clause
#
# The link check (link_check.rb) of every runtime archive a build ships, for
# the host tests (CMakeLists.txt here) and for a device build
# (ports/<port>/CMakeLists.txt), so the rules hold on the target's own
# toolchain as on the host's.

# The link rules hold for the runtime as it ships; sanitizer instrumentation
# adds writable data of its own, so they are checked on the plain build.
# They are checked on the archive that ships as each offered strategy builds
# it: smlmicro for the strategy this build selects, and an archive of the
# same configuration for each other strategy, so that the firmware
# configuration of a strategy no platform selects yet compiles and keeps
# the rules here, not first on the platform that selects it.
if(NOT SMLM_SANITIZE)
	if(NOT CMAKE_OBJDUMP)
		message(FATAL_ERROR "the link check needs objdump; CMake found none")
	endif()

	# What the toolchain references for code with no floating point: the
	# imports unlisted_import admits (link_imports.c).
	add_library(link_imports STATIC ${CMAKE_CURRENT_LIST_DIR}/link_imports.c)
	target_compile_options(link_imports PRIVATE ${SMLM_FREESTANDING})
	foreach(seed static_state thread_state unprefixed_global
	    unlisted_import)
		add_library(link_seed_${seed} STATIC
		    ${CMAKE_CURRENT_LIST_DIR}/link_seeds/${seed}.c)
		target_compile_options(link_seed_${seed} PRIVATE
		    ${SMLM_FREESTANDING})
	endforeach()

	foreach(strategy IN LISTS smlm_dispatch_offered)
		set(archive smlmicro)
		if(NOT strategy STREQUAL SMLM_DISPATCH)
			set(archive smlmicro_${strategy})
			string(TOUPPER "${strategy}" upper)
			smlm_runtime_archive(${archive}
			    SMLM_DISPATCH_IS_${upper})
		endif()
		add_test(NAME link_check_${strategy} COMMAND ${SMLM_RUBY}
		    ${CMAKE_CURRENT_LIST_DIR}/link_check.rb)
		set_tests_properties(link_check_${strategy} PROPERTIES
		    ENVIRONMENT "OBJDUMP=${CMAKE_OBJDUMP};SMLM_RUNTIME=$<TARGET_FILE:${archive}>;SMLM_IMPORTS=$<TARGET_FILE:link_imports>;SMLM_SEED_STATIC_STATE=$<TARGET_FILE:link_seed_static_state>;SMLM_SEED_THREAD_STATE=$<TARGET_FILE:link_seed_thread_state>;SMLM_SEED_UNPREFIXED_GLOBAL=$<TARGET_FILE:link_seed_unprefixed_global>;SMLM_SEED_UNLISTED_IMPORT=$<TARGET_FILE:link_seed_unlisted_import>")
	endforeach()
endif()
