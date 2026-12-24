# SPDX-License-Identifier: BSD-2-Clause
#
# The check of the fuel payment and the dispatch in the interpreter's code
# (step_code.rb), for a port whose core has Thumb-2, on the archive of each
# strategy that link_check.cmake builds.  Included after that file.  A port
# that wants the dispatch of its switch loop checked sets
# SMLM_STRAIGHT_DISPATCH to 1.  An
# unoptimized build has none of the forms, so it has no such test.
#
# A port states the machine instructions of common steps for a strategy in
# SMLM_STEP_SIZES_<strategy>, a list of OPCODE=COUNT.  Then a second archive of
# the strategy, whose steps read two operand bytes twice, must be refused.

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
	list(JOIN SMLM_STEP_SIZES_${strategy} " " sizes)
	set(step_env "OBJDUMP=${CMAKE_OBJDUMP};SMLM_STRATEGY=${strategy};SMLM_ISA_HEADER=${smlm_tables_dir}/smlm_isa.h;SMLM_STRAIGHT_DISPATCH=${SMLM_STRAIGHT_DISPATCH};SMLM_STEP_SIZES=${sizes}")
	add_test(NAME step_code_${strategy} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_LIST_DIR}/step_code.rb)
	set_tests_properties(step_code_${strategy} PROPERTIES ENVIRONMENT
	    "SMLM_RUNTIME=$<TARGET_FILE:${archive}>;${step_env}")
	if(sizes STREQUAL "")
		continue()
	endif()
	string(TOUPPER ${strategy} upper)
	set(seed smlmicro_seed_operands_twice_${strategy})
	smlm_runtime_archive(${seed} SMLM_DISPATCH_IS_${upper}
	    SMLM_STEPS_SEED_OPERANDS_TWICE)
	add_test(NAME step_size_seed_${strategy} COMMAND ${SMLM_RUBY}
	    ${CMAKE_CURRENT_LIST_DIR}/step_code.rb
	    --name test_a_common_step_has_the_size_that_the_port_states)
	set_tests_properties(step_size_seed_${strategy} PROPERTIES ENVIRONMENT
	    "SMLM_RUNTIME=$<TARGET_FILE:${seed}>;${step_env}"
	    PASS_REGULAR_EXPRESSION "takes [0-9]+, stated")
endforeach()
