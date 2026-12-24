# SPDX-License-Identifier: BSD-2-Clause
#
# The measurement of compiled programs (measure_programs.h), in a build given
# the source that holds them, which bench/images.rb writes:
#   smlm_measure_programs(<port> <heap words> <process words>)
# adds one firmware per dispatch strategy that the platform offers,
# <port>_programs_<strategy>, by the port's own function
# smlm_<port>_figures(<name> <case> <port library> <definition>...), each
# with its stack bound, and the target <port>_programs, which builds them
# all.

set(SMLM_BENCH_PROGRAMS "" CACHE FILEPATH
    "The programs' source, programs.c as bench/images.rb wrote it")

function(smlm_measure_programs port heap process)
	if(NOT SMLM_BENCH_PROGRAMS)
		return()
	endif()
	add_custom_target(${port}_programs)
	foreach(strategy IN LISTS smlm_dispatch_offered)
		set(library ${strategy})
		if(strategy STREQUAL SMLM_DISPATCH)
			set(library plain)
		endif()
		set(name programs_${strategy})
		cmake_language(CALL smlm_${port}_figures ${name} programs ${library}
		    SMLM_MEASURE_HEAP_WORDS=${heap}
		    SMLM_MEASURE_PROCESS_WORDS=${process})
		target_sources(${port}_${name} PRIVATE ${SMLM_BENCH_PROGRAMS}
		    ${PROJECT_SOURCE_DIR}/ports/arm-m/measure_programs.c)
		# The object memory's block, which the host's runners share.
		target_include_directories(${port}_${name} PRIVATE
		    ${PROJECT_SOURCE_DIR}/test)
		add_dependencies(${port}_programs ${port}_${name}_stack)
	endforeach()
endfunction()
