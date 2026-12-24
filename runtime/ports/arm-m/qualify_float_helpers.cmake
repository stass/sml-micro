# SPDX-License-Identifier: BSD-2-Clause
#
# The qualification of the floating-point helpers an M-profile port's
# runtime links (SMLM_FLOAT_HELPERS, its list), one mechanism for every
# such port: a firmware for a QEMU machine whose core executes the port's
# instruction set, compiled with the port's flags and linked with the
# run-time library the port links (SMLM_ARM_RUNTIMES, the multilib's
# directory).  It applies each listed helper to the float vectors of its
# step (smlm_float_helper_vectors.h, generated from them and the list) and
# ends with status 0 when every result matches.  Its seeded build, whose
# results stand for a helper that flushes subnormals, must end with status
# 1, and its build that faults with status 2.  A line of the list marked qualified states the number of vectors the
# generator gives its helper, which the generator checks.
#
#   smlm_qualify_float_helpers(MACHINE name MEMORY script MULTILIB name)
#
# MACHINE is QEMU's machine, MEMORY the port's linker script that names
# that machine's FLASH and RAM, and MULTILIB the multilib's name in Arm
# Toolchain for Embedded, for the diagnostic when SMLM_ARM_RUNTIMES lacks
# it.

function(smlm_qualify_float_helpers)
	cmake_parse_arguments(PARSE_ARGV 0 arg "" "MACHINE;MEMORY;MULTILIB" "")
	set(here ${CMAKE_CURRENT_FUNCTION_LIST_DIR})
	get_filename_component(compiler_dir ${CMAKE_C_COMPILER} DIRECTORY)
	find_program(SMLM_LLD NAMES ld.lld HINTS ${compiler_dir} REQUIRED)
	find_program(SMLM_QEMU NAMES qemu-system-arm REQUIRED)
	set(SMLM_ARM_RUNTIMES "" CACHE PATH
	    "The multilib directory of Arm's toolchain for embedded for this core: \
lib/clang-runtimes/arm-none-eabi/${arg_MULTILIB}")
	foreach(library libclang_rt.builtins.a libc.a)
		if(NOT EXISTS "${SMLM_ARM_RUNTIMES}/lib/${library}")
			message(FATAL_ERROR "The qualification firmware links "
			    "${library} from Arm's toolchain for embedded: set "
			    "SMLM_ARM_RUNTIMES to its multilib directory for this "
			    "core, <toolchain>/lib/clang-runtimes/arm-none-eabi/"
			    "${arg_MULTILIB}; "
			    "\"${SMLM_ARM_RUNTIMES}/lib/${library}\" does not exist")
		endif()
	endforeach()

	set(vectors_dir ${CMAKE_CURRENT_BINARY_DIR}/gen/float_helpers)
	add_custom_command(
	    OUTPUT ${vectors_dir}/smlm_float_helper_vectors.h
	    COMMAND ${SMLM_RUBY} ${smlm_root}/tools/gen/float_helper_vectors.rb
		${SMLM_FLOAT_HELPERS} ${vectors_dir}
	    DEPENDS ${smlm_tables_inputs} ${SMLM_FLOAT_HELPERS}
		${smlm_root}/tools/gen/float_helper_vectors.rb
		${smlm_root}/spec/isa/samples.rb
		${smlm_root}/spec/isa/float_vectors.rb
		${smlm_root}/spec/isa/instruction_layout.rb
		${smlm_root}/spec/isa/float_vectors.txt
	    COMMENT "Generating the float helpers' vectors"
	    VERBATIM)

	# The firmware links nothing implicitly: the machine's memory and the
	# shared sections script place every section and assert the writable
	# ones empty, the builtins give the helpers, and the C library the
	# memory functions alone.
	set(builds qualify_float_helpers qualify_float_helpers_seed_flush
	    qualify_float_helpers_seed_fault)
	foreach(build IN LISTS builds)
		add_executable(${build} ${here}/qualify_float_helpers.c
		    ${vectors_dir}/smlm_float_helper_vectors.h)
		target_compile_options(${build} PRIVATE ${SMLM_FREESTANDING})
		target_include_directories(${build} PRIVATE ${vectors_dir})
		target_link_libraries(${build} PRIVATE
		    ${SMLM_ARM_RUNTIMES}/lib/libc.a
		    ${SMLM_ARM_RUNTIMES}/lib/libclang_rt.builtins.a)
		target_link_options(${build} PRIVATE -nostdlib
		    --ld-path=${SMLM_LLD} -Wl,-T,${arg_MEMORY}
		    -Wl,-T,${here}/qualify_float_helpers.ld -Wl,--gc-sections)
		set_target_properties(${build} PROPERTIES SUFFIX .elf
		    LINK_DEPENDS "${arg_MEMORY};${here}/qualify_float_helpers.ld")
	endforeach()
	target_compile_definitions(qualify_float_helpers_seed_flush PRIVATE
	    SMLM_QUALIFY_SEED_FLUSH)
	target_compile_definitions(qualify_float_helpers_seed_fault PRIVATE
	    SMLM_QUALIFY_SEED_FAULT)

	set(statuses 0 1 2)
	foreach(build status IN ZIP_LISTS builds statuses)
		add_test(NAME qemu_${build} COMMAND ${SMLM_RUBY}
		    ${PROJECT_SOURCE_DIR}/ports/an547/qemu_run.rb
		    --qemu ${SMLM_QEMU} --machine ${arg_MACHINE} --timeout 60
		    --expect-status ${status}
		    --log ${CMAKE_CURRENT_BINARY_DIR}/${build}.log
		    $<TARGET_FILE:${build}>)
	endforeach()
endfunction()
