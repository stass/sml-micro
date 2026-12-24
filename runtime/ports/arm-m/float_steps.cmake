# SPDX-License-Identifier: BSD-2-Clause
#
# The float vectors as the processes of test_float_steps.c, generated from
# spec/isa's run of them: smlm_float_step_sources is what a firmware of the
# test is built from, and smlm_float_step_dir its header's directory.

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
set(smlm_float_step_sources ${CMAKE_CURRENT_LIST_DIR}/test_float_steps.c
    ${smlm_float_step_dir}/smlm_float_step_vectors.h)
