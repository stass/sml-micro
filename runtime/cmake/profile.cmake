# SPDX-License-Identifier: BSD-2-Clause
#
# The runtime laid out by a profile: how often each block ran when the
# runtime's own source, built for a host with a counter in every block, ran
# the tuning programs of bench/, the apps of test/apps/ and once each step of
# the instruction set (bench/profile.rb).  By it the compiler puts the code that runs often
# together and the rest apart, and the linker puts functions that call each
# other often side by side.  It changes how fast the runtime is and nothing
# else.
#
# A target whose toolchain file names dispatch strategies in SMLM_PROFILED
# builds the archives of those strategies by a profile, each by its
# strategy's own, SMLM_PROFILE/<strategy>.profdata.  SMLM_PROFILE=OFF builds
# the same runtime without a profile, which is slower.  A build never goes
# without one unasked.
#
# A profile fits the source it was made from.  A function whose blocks are
# not the profile's, or that the profile does not name, is an error of the
# compiler, and so is a file that it does not name but for those below.
set(SMLM_PROFILE "" CACHE STRING
    "The directory of the runtime's profiles, runtime/profile when empty, or OFF for a build without")
set(smlm_profile_dir "${SMLM_PROFILE}")
if(smlm_profile_dir STREQUAL "")
	set(smlm_profile_dir ${CMAKE_CURRENT_SOURCE_DIR}/profile)
elseif(NOT smlm_profile_dir STREQUAL "OFF"
    AND NOT IS_ABSOLUTE "${smlm_profile_dir}")
	message(FATAL_ERROR "SMLM_PROFILE is ${SMLM_PROFILE}: give OFF or the "
	    "absolute path of a directory")
endif()
set(smlm_without_profile "-DSMLM_PROFILE=OFF builds the same runtime \
without a profile, which is slower")

if(SMLM_PROFILED AND smlm_profile_dir STREQUAL "OFF")
	message(STATUS "The runtime is built without a profile: slower")
	set(SMLM_PROFILED)
elseif(SMLM_PROFILED AND NOT SMLM_DISPATCH IN_LIST SMLM_PROFILED)
	message(WARNING "The runtime is built without a profile, and slower: "
	    "the dispatch strategy ${SMLM_DISPATCH} was chosen, and this "
	    "target takes a profile for ${SMLM_PROFILED} alone")
endif()

# The compiler reads each profile, or the build is refused here: a clang does
# not read the profile of a later one.
foreach(strategy IN LISTS SMLM_PROFILED)
	set(profile ${smlm_profile_dir}/${strategy}.profdata)
	if(NOT EXISTS "${profile}")
		message(FATAL_ERROR "This target's runtime is laid out by a "
		    "profile, and there is no ${profile}.  In a checkout, make "
		    "runtime-profile makes it: set SMLM_PROFILE to its "
		    "directory.  ${smlm_without_profile}.")
	endif()
	set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
	    ${profile})
	try_compile(smlm_reads_${strategy}_profile
	    ${CMAKE_CURRENT_BINARY_DIR}/profile_probe
	    ${CMAKE_CURRENT_SOURCE_DIR}/cmake/profile_probe.c
	    COMPILE_DEFINITIONS -fprofile-instr-use=${profile}
	    OUTPUT_VARIABLE output)
	if(NOT smlm_reads_${strategy}_profile)
		unset(smlm_reads_${strategy}_profile CACHE)
		message(FATAL_ERROR "clang ${CMAKE_C_COMPILER_VERSION} does not "
		    "read ${profile}, which a later clang may have made.  Use "
		    "that clang or a later one, or make the profile with this "
		    "one.  ${smlm_without_profile}.  The compiler said:\n"
		    "${output}")
	endif()
	message(STATUS "The runtime under ${strategy} is laid out by ${profile}; "
	    "${smlm_without_profile}")
endforeach()

set(smlm_profile_options -Werror=profile-instr-out-of-date
    -Werror=profile-instr-missing -Werror=profile-instr-unprofiled
    -ffunction-sections)
# What no program of the profile reaches: the verifier, which only host tools
# call.  What the profile never saw run the compiler builds small and slow, so
# a file that a program does reach belongs in the profile and not here.
set(smlm_never_profiled verifier.c refusal_text.c)
list(TRANSFORM smlm_never_profiled PREPEND ${CMAKE_CURRENT_SOURCE_DIR}/src/)

# What the sources of the target name need beside the options of
# smlm_use_profile(), in any target that compiles with them: to be compiled
# again when a profile changes, which no dependency file of clang names, and
# that file to be without data.
function(smlm_follow_profiles name)
	list(TRANSFORM SMLM_PROFILED PREPEND ${smlm_profile_dir}/
	    OUTPUT_VARIABLE profiles)
	list(TRANSFORM profiles APPEND .profdata)
	get_target_property(sources ${name} SOURCES)
	set_property(SOURCE ${sources} TARGET_DIRECTORY ${name}
	    PROPERTY OBJECT_DEPENDS ${profiles})
	set_property(SOURCE ${smlm_never_profiled} TARGET_DIRECTORY ${name}
	    APPEND PROPERTY COMPILE_OPTIONS -Wno-profile-instr-unprofiled)
endfunction()

# Builds the archive name by the profile of the strategy its definitions
# select, when this build has one.
function(smlm_use_profile name)
	foreach(strategy IN LISTS SMLM_PROFILED)
		string(TOUPPER "${strategy}" upper)
		if(NOT "SMLM_DISPATCH_IS_${upper}" IN_LIST ARGN)
			continue()
		endif()
		set(profile ${smlm_profile_dir}/${strategy}.profdata)
		target_compile_options(${name} PRIVATE
		    -fprofile-instr-use=${profile} ${smlm_profile_options})
		smlm_follow_profiles(${name})
	endforeach()
endfunction()
