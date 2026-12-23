# SPDX-License-Identifier: BSD-2-Clause
#
# The interpreter's dispatch strategy: switch, goto (computed goto) or tail
# (tail calls marked
# musttail).  It is a build option, never a runtime option, and a build
# compiles the one it names (runtime/src/interp.c); the host test build
# compiles all three.
#
# A platform offers a strategy where its compiler builds it for the target,
# which the probe of each strategy (dispatch_<strategy>_probe.c) settles at
# configure with the runtime's flags; switch is plain C and offered
# everywhere.  A strategy that is not offered is refused, naming the
# strategy and the platform, and never replaced by another: a measurement
# or a trace would then name a strategy that did not run.
#
# Each platform's default is the offered strategy that measures fastest
# with bench/ there: SMLM_DISPATCH_DEFAULT, which its toolchain file sets
# beside the citation of its record.  A platform whose file sets none, as every
# host, gets tail calls where the compiler has the calling convention that keeps
# the whole hot state in registers for them, preserve_none, and switch, which
# needs nothing beyond plain C, elsewhere.
set(SMLM_DISPATCH_STRATEGIES switch goto tail)
list(JOIN SMLM_DISPATCH_STRATEGIES ", " smlm_dispatch_strategies_text)
# The cache keeps a strategy someone chose, never the default, so a build
# directory follows its platform's default when that changes.
set(SMLM_DISPATCH "" CACHE STRING
    "The interpreter's dispatch strategy, the platform's default when empty: ${smlm_dispatch_strategies_text}")
set_property(CACHE SMLM_DISPATCH PROPERTY STRINGS "" ${SMLM_DISPATCH_STRATEGIES})

set(smlm_platform "${CMAKE_SYSTEM_NAME}-${CMAKE_SYSTEM_PROCESSOR}")

# Sets result to whether the compiler builds the probe of strategy for the
# target, with any further definitions given; try_compile sets it, in the
# cache.  It builds the probe as this build builds the runtime, because clang
# makes some musttail calls only when it optimizes.  A function, so that the
# probe's target type does not replace a toolchain file's.
function(smlm_dispatch_probe strategy result)
	set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
	set(CMAKE_TRY_COMPILE_CONFIGURATION ${CMAKE_BUILD_TYPE})
	try_compile(${result}
	    ${CMAKE_CURRENT_BINARY_DIR}/${result}
	    ${CMAKE_CURRENT_SOURCE_DIR}/cmake/dispatch_${strategy}_probe.c
	    COMPILE_DEFINITIONS ${SMLM_C_STANDARD} ${SMLM_FREESTANDING}
	    ${SMLM_WARNINGS} ${ARGN})
endfunction()

set(smlm_dispatch_offered switch)
foreach(strategy goto tail)
	smlm_dispatch_probe(${strategy} smlm_dispatch_${strategy}_builds)
	if(smlm_dispatch_${strategy}_builds)
		list(APPEND smlm_dispatch_offered ${strategy})
	endif()
endforeach()
list(JOIN smlm_dispatch_offered ", " offered_text)

# The step functions of the tail-call strategy use the preserve_none calling
# convention where the compiler has it for the target, the swiftcall
# convention on 32-bit Arm, whose own passes one argument too few in
# registers, and the target's own elsewhere.  Every build of the interpreter
# gets the definition, whichever strategy it compiles.
set(SMLM_TAIL_DEFINITION)
# A function of the interpreter that calls nothing sets up no frame pointer,
# for the step functions' sake: on x86-64 macOS and FreeBSD, where clang
# otherwise keeps one in every function, it is three instructions of every
# step.  On arm64, x86-64 Linux and Cortex-M clang leaves it out of these
# functions unasked.  A debugger's backtrace from the debug information (-g)
# is complete.  Without that information, and in a sampling profiler, a walk
# goes by frame pointers: from inside such a step it misses only tail_call(),
# since the register still holds that function's frame, except in the few steps
# that save the register and compute in it (the float to 64-bit integer
# conversions), where it can end at the step.
set(SMLM_TAIL_OPTIONS)
if("tail" IN_LIST smlm_dispatch_offered)
	set(SMLM_TAIL_OPTIONS -momit-leaf-frame-pointer)
	smlm_dispatch_probe(tail smlm_tail_preserve_none_builds
	    -DSMLM_TAIL_PRESERVE_NONE)
	if(smlm_tail_preserve_none_builds)
		set(SMLM_TAIL_DEFINITION SMLM_TAIL_PRESERVE_NONE)
	else()
		smlm_dispatch_probe(tail smlm_tail_swift_builds
		    -DSMLM_TAIL_SWIFT)
		if(smlm_tail_swift_builds)
			set(SMLM_TAIL_DEFINITION SMLM_TAIL_SWIFT)
		endif()
	endif()
endif()

# Measured on x86-64 hosts: records:measurements/2026-12-23-dispatch.md@9fdcdde.
if(NOT DEFINED SMLM_DISPATCH_DEFAULT)
	set(SMLM_DISPATCH_DEFAULT switch)
	if(SMLM_TAIL_DEFINITION STREQUAL "SMLM_TAIL_PRESERVE_NONE")
		set(SMLM_DISPATCH_DEFAULT tail)
	endif()
endif()
if(SMLM_DISPATCH STREQUAL "")
	set(SMLM_DISPATCH ${SMLM_DISPATCH_DEFAULT})
endif()

# A name that is no strategy is offered nowhere, and is refused the same
# way; the test of the refusal selects one (test/CMakeLists.txt).
if(NOT SMLM_DISPATCH IN_LIST smlm_dispatch_offered)
	message(FATAL_ERROR "The dispatch strategy ${SMLM_DISPATCH} is not "
	    "offered on ${smlm_platform}, which offers ${offered_text}.  The "
	    "strategies are ${smlm_dispatch_strategies_text}, and a platform "
	    "offers those that ${CMAKE_C_COMPILER} builds for it with the "
	    "runtime's flags (runtime/cmake/dispatch_<strategy>_probe.c).")
endif()
# The host tests run every suite under all three, so their build needs all
# three.
if(SMLM_HOST_TESTS AND NOT smlm_dispatch_offered STREQUAL
    "${SMLM_DISPATCH_STRATEGIES}")
	message(FATAL_ERROR "The host tests compile every dispatch strategy, "
	    "and ${CMAKE_C_COMPILER} builds only ${offered_text} for "
	    "${smlm_platform}")
endif()

string(TOUPPER "${SMLM_DISPATCH}" smlm_dispatch_upper)
set(SMLM_DISPATCH_DEFINITION SMLM_DISPATCH_IS_${smlm_dispatch_upper})

# The options of interp.c in an archive that compiles the switch strategy alone.
# clang's load PRE keeps a constant of the call, read by many steps, in a
# register around the whole loop once enough steps read it, and the loop then
# reads the code's address from the stack at every step.  Without it a step
# reads such a constant where it uses it.
set(SMLM_SWITCH_OPTIONS -mllvm -enable-load-pre=false)
