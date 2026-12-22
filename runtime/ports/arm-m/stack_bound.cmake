# SPDX-License-Identifier: BSD-2-Clause
#
# The whole-program stack bound (stack_bound.rb) of an M-profile firmware:
# a build step over the linked ELF that writes <firmware>.stack, the bound
# of each stack, and fails the build on any refusal, a stack configured
# below its bound included.  The report is written only when the check
# passes, so a refused firmware is checked again by the next build.
#
# The evidence of the musttail calls is the optimized IR of the runtime's
# sources, compiled with the runtime archive's own options and definitions
# (smlm_stack_ir); a cycle the IR does not show as musttail calls is
# refused.

get_filename_component(smlm_compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(SMLM_OBJDUMP NAMES llvm-objdump HINTS ${smlm_compiler_dir}
    REQUIRED)
find_program(SMLM_NM NAMES llvm-nm HINTS ${smlm_compiler_dir} REQUIRED)
set(smlm_stack_bound_dir ${CMAKE_CURRENT_LIST_DIR})

if(NOT TARGET smlm_stack_ir)
	get_target_property(smlm_runtime_sources smlmicro SOURCES)
	add_library(smlm_stack_ir OBJECT ${smlm_runtime_sources})
	# -S after the build rule's -c makes the object text IR; the -c it
	# overrides is the one argument left unused.
	target_compile_options(smlm_stack_ir PRIVATE ${SMLM_FREESTANDING}
	    -S -emit-llvm -Wno-unused-command-line-argument)
	target_compile_definitions(smlm_stack_ir PRIVATE
	    $<TARGET_PROPERTY:smlmicro,COMPILE_DEFINITIONS>)
	target_include_directories(smlm_stack_ir PRIVATE
	    $<TARGET_PROPERTY:smlmicro,INCLUDE_DIRECTORIES>)
	target_link_libraries(smlm_stack_ir PRIVATE smlm_tables)
endif()

# smlm_stack_bound(<firmware> MCPU <cpu> VECTORS <symbol>
#     STACK <limit>,<top> [SWITCH <handler>,<limit>,<top>] [SEED])
# The stacks are named by their limit and top symbols; SWITCH names the
# handler that moves to a stack of its own.  A SEED's check is built only
# by its test.
function(smlm_stack_bound firmware)
	cmake_parse_arguments(PARSE_ARGV 1 arg "SEED" "MCPU;VECTORS;STACK;SWITCH"
	    "")
	set(report ${CMAKE_CURRENT_BINARY_DIR}/${firmware}.stack)
	# The relocation records the linker resolved are kept in the ELF, in
	# sections that are not loaded: they say which functions' addresses
	# the image holds.
	target_link_options(${firmware} PRIVATE -Wl,--emit-relocs)
	set(switch)
	if(arg_SWITCH)
		set(switch --switch ${arg_SWITCH})
	endif()
	add_custom_command(OUTPUT ${report}
	    COMMAND ${SMLM_RUBY} ${smlm_stack_bound_dir}/stack_bound.rb
	        --objdump ${SMLM_OBJDUMP} --nm ${SMLM_NM} --mcpu ${arg_MCPU}
	        --vectors ${arg_VECTORS} --stack ${arg_STACK} ${switch}
	        --targets ${smlm_stack_bound_dir}/stack_targets.txt
	        --archive ${SMLM_ARM_RUNTIMES}/lib/libc.a
	        --archive ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a
	        --report ${report} $<TARGET_FILE:${firmware}>
	        $<TARGET_OBJECTS:smlm_stack_ir>
	    DEPENDS ${firmware} ${smlm_stack_bound_dir}/stack_bound.rb
	        ${smlm_stack_bound_dir}/stack_targets.txt
	        $<TARGET_OBJECTS:smlm_stack_ir>
	    COMMAND_EXPAND_LISTS VERBATIM)
	if(arg_SEED)
		add_custom_target(${firmware}_stack DEPENDS ${report})
	else()
		add_custom_target(${firmware}_stack ALL DEPENDS ${report})
	endif()
endfunction()
