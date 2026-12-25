# SPDX-License-Identifier: BSD-2-Clause
#
# The float vectors as the processes of float_steps.c, generated from
# spec/isa's run of them: smlm_float_step_pass is what a firmware that passes
# over them is built from, smlm_float_step_sources that and the test of one
# pass, and smlm_float_step_dir the generated header's directory.

set(smlm_float_step_dir ${CMAKE_CURRENT_BINARY_DIR}/gen/float_steps)
add_custom_command(
    OUTPUT ${smlm_float_step_dir}/smlm_float_step_vectors.h
    COMMAND ${SMLM_RUBY} ${smlm_root}/tools/gen/float_step_vectors.rb
	${smlm_float_step_dir}
    DEPENDS ${smlm_tables_inputs}
	${smlm_root}/tools/gen/float_step_vectors.rb
	${smlm_root}/tools/gen/vectors.rb
	${smlm_root}/spec/isa/samples.rb
	${smlm_root}/spec/isa/float_vectors.rb
	${smlm_root}/spec/isa/instruction_layout.rb
	${smlm_root}/spec/isa/float_vectors.txt
    COMMENT "Generating the float steps' vectors"
    VERBATIM)
set(smlm_float_step_pass ${CMAKE_CURRENT_LIST_DIR}/float_steps.c
    ${smlm_float_step_dir}/smlm_float_step_vectors.h)
set(smlm_float_step_sources ${CMAKE_CURRENT_LIST_DIR}/test_float_steps.c
    ${smlm_float_step_pass})
