# SPDX-License-Identifier: BSD-2-Clause
#
# The whole-program stack bound (stack_bound.rb) of an M-profile firmware:
# a build step over the linked ELF that writes <firmware>.stack, the bound
# of each stack, and fails the build on any refusal, a stack configured
# below its bound included.  The report is written only when the check
# passes, so a refused firmware is checked again by the next build.
#
# The evidence of the musttail calls, and of the constant tables whose
# functions a call reaches, is the optimized IR of the sources that make
# them, compiled with their target's own options and definitions
# (smlm_stack_ir): the runtime archive the firmware links, whose definitions
# name its dispatch strategy.  A cycle the IR does not show as musttail calls
# is refused.

get_filename_component(smlm_compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
find_program(SMLM_OBJDUMP NAMES llvm-objdump HINTS ${smlm_compiler_dir}
    REQUIRED)
find_program(SMLM_NM NAMES llvm-nm HINTS ${smlm_compiler_dir} REQUIRED)
set(smlm_stack_bound_dir ${CMAKE_CURRENT_LIST_DIR})

# Defines <target>_stack_ir, the sources of target as text IR, once.
function(smlm_stack_ir target)
	if(TARGET ${target}_stack_ir)
		return()
	endif()
	get_target_property(sources ${target} SOURCES)
	add_library(${target}_stack_ir OBJECT EXCLUDE_FROM_ALL ${sources})
	# -S after the build rule's -c makes the object text IR; the -c it
	# overrides is the one argument left unused.
	target_compile_options(${target}_stack_ir PRIVATE
	    $<TARGET_PROPERTY:${target},COMPILE_OPTIONS>
	    -S -emit-llvm -Wno-unused-command-line-argument)
	target_compile_definitions(${target}_stack_ir PRIVATE
	    $<TARGET_PROPERTY:${target},COMPILE_DEFINITIONS>)
	target_include_directories(${target}_stack_ir PRIVATE
	    $<TARGET_PROPERTY:${target},INCLUDE_DIRECTORIES>)
	target_link_libraries(${target}_stack_ir PRIVATE smlm_tables)
	smlm_follow_profiles(${target}_stack_ir)
endfunction()

# smlm_stack_bound(<firmware> MCPU <cpu> VECTORS <symbol> CODE <section>,...
#     [BOUNDARIES <symbol>,...]
#     STACK <limit>,<top> [SWITCH <handler>,<limit>,<top>]
#     [IR <target>...] [SEED])
# CODE names the sections of the port's memory script that hold code,
# and BOUNDARIES the symbols that lie where code starts and are no code: where
# it is copied to, or the end of what lies below.
# The stacks are named by their limit and top symbols; SWITCH names the
# handler that moves to a stack of its own; IR names the targets whose IR is
# evidence, smlmicro unless given.  A SEED's check is built only
# by its test.
function(smlm_stack_bound firmware)
	cmake_parse_arguments(PARSE_ARGV 1 arg "SEED" "MCPU;VECTORS;CODE;BOUNDARIES;STACK;SWITCH"
	    "IR")
	if(NOT arg_IR)
		set(arg_IR smlmicro)
	endif()
	set(ir)
	foreach(target IN LISTS arg_IR)
		smlm_stack_ir(${target})
		list(APPEND ir $<TARGET_OBJECTS:${target}_stack_ir>)
	endforeach()
	set(report ${CMAKE_CURRENT_BINARY_DIR}/${firmware}.stack)
	# The relocation records the linker resolved are kept in the ELF, in
	# sections that are not loaded: they say which functions' addresses
	# the image holds.
	target_link_options(${firmware} PRIVATE -Wl,--emit-relocs)
	set(switch)
	if(arg_SWITCH)
		set(switch --switch ${arg_SWITCH})
	endif()
	set(boundaries)
	if(arg_BOUNDARIES)
		set(boundaries --boundaries ${arg_BOUNDARIES})
	endif()
	add_custom_command(OUTPUT ${report}
	    COMMAND ${SMLM_RUBY} ${smlm_stack_bound_dir}/stack_bound.rb
	        --objdump ${SMLM_OBJDUMP} --nm ${SMLM_NM} --mcpu ${arg_MCPU}
	        --vectors ${arg_VECTORS} --code ${arg_CODE} ${boundaries}
	        --stack ${arg_STACK} ${switch}
	        --targets ${smlm_stack_bound_dir}/stack_targets.txt
	        --archive ${SMLM_ARM_RUNTIMES}/lib/libc.a
	        --archive ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a
	        --report ${report} $<TARGET_FILE:${firmware}>
	        ${ir}
	    DEPENDS ${firmware} ${smlm_stack_bound_dir}/stack_bound.rb
	        ${smlm_stack_bound_dir}/stack_elf.rb
	        ${smlm_stack_bound_dir}/stack_targets.txt
	        ${ir}
	    COMMAND_EXPAND_LISTS VERBATIM)
	if(arg_SEED)
		add_custom_target(${firmware}_stack DEPENDS ${report})
	else()
		add_custom_target(${firmware}_stack ALL DEPENDS ${report})
	endif()
endfunction()
