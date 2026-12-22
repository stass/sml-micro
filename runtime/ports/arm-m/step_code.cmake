# SPDX-License-Identifier: BSD-2-Clause
#
# The check of the fuel payment and the dispatch in the interpreter's code
# (step_code.rb), for a port whose core has Thumb-2, on the archive of each
# strategy that link_check.cmake builds.  Included after that file.  A port
# whose default is the switch strategy sets SMLM_STRAIGHT_DISPATCH to 1.  An
# unoptimized build has none of the forms, so it has no such test.

if(NOT CMAKE_BUILD_TYPE MATCHES "^(Release|RelWithDebInfo|MinSizeRel)$")
	return()
endif()
if(NOT DEFINED SMLM_STRAIGHT_DISPATCH)
	set(SMLM_STRAIGHT_DISPATCH 0)
endif()
foreach(strategy IN LISTS smlm_dispatch_offered)
	set(archive smlmicro)
	if(NOT strategy STREQUAL SMLM_DISPATCH)
		set(archive smlmicro_${strategy})
	endif()
	add_test(NAME step_code_${strategy} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_LIST_DIR}/step_code.rb)
	set_tests_properties(step_code_${strategy} PROPERTIES ENVIRONMENT
	    "OBJDUMP=${CMAKE_OBJDUMP};SMLM_RUNTIME=$<TARGET_FILE:${archive}>;SMLM_STRATEGY=${strategy};SMLM_ISA_HEADER=${smlm_tables_dir}/smlm_isa.h;SMLM_STRAIGHT_DISPATCH=${SMLM_STRAIGHT_DISPATCH}")
endforeach()
