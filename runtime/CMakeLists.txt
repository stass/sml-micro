# SPDX-License-Identifier: BSD-2-Clause
#
# The portable runtime and its host tests.  The top-level Makefile drives two
# builds of this project with SMLM_HOST_TESTS=ON: plain, and SMLM_SANITIZE=ON
# (ASan and UBSan).  A firmware build takes the library alone.

# 3.20: ctest --test-dir, which the Makefile uses.
cmake_minimum_required(VERSION 3.20)
project(smlmicro LANGUAGES C)

option(SMLM_HOST_TESTS "Build the host tests (needs a hosted C library and objdump)" OFF)
option(SMLM_SANITIZE "Build everything with ASan and UBSan" OFF)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
set(CMAKE_C_EXTENSIONS OFF)

include(cmake/warnings.cmake)

if(SMLM_SANITIZE)
	add_compile_options(-fsanitize=address,undefined
	    -fno-sanitize-recover=all -fno-omit-frame-pointer)
	add_link_options(-fsanitize=address,undefined)
endif()

# The runtime is freestanding, in host builds too: the compiler's own headers
# are the only ones it can include, so a C library header fails to compile.
if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
	execute_process(COMMAND ${CMAKE_C_COMPILER} -print-file-name=include
	    OUTPUT_VARIABLE gcc_include OUTPUT_STRIP_TRAILING_WHITESPACE
	    COMMAND_ERROR_IS_FATAL ANY)
	if(NOT IS_ABSOLUTE "${gcc_include}")
		message(FATAL_ERROR "${CMAKE_C_COMPILER} names no include "
		    "directory of its own (got '${gcc_include}')")
	endif()
	set(SMLM_FREESTANDING -ffreestanding -nostdinc -isystem ${gcc_include})
else()
	set(SMLM_FREESTANDING -ffreestanding -nostdlibinc)
endif()
# Storage the host lends is untyped bytes to the runtime, which places its
# own structures in it, so the runtime is built without type-based alias
# analysis (design section 14 "Lent storage is untyped bytes").
list(APPEND SMLM_FREESTANDING -fno-strict-aliasing)

# The instruction and image tables (smlm_isa.h, smlm_image.h), generated from
# spec/isa and spec/image by tools/gen/gen.rb into a directory it owns in the
# build tree.  The command reruns when any specification, the generator or the
# Strata library changes; the generator rewrites only headers whose text
# changed, so Ninja (restat) recompiles nothing when none did.  Targets get
# the headers by linking smlm_tables.
find_program(SMLM_RUBY ruby REQUIRED)
execute_process(COMMAND ${SMLM_RUBY} -e
    "exit(Gem::Version.new(RUBY_VERSION) >= Gem::Version.new('3.2'))"
    RESULT_VARIABLE ruby_too_old)
if(ruby_too_old)
	message(FATAL_ERROR "${SMLM_RUBY}: the build needs Ruby 3.2 or later")
endif()

cmake_path(GET CMAKE_CURRENT_SOURCE_DIR PARENT_PATH smlm_root)
set(smlm_tables_dir ${CMAKE_CURRENT_BINARY_DIR}/gen/c)
file(GLOB_RECURSE smlm_tables_inputs CONFIGURE_DEPENDS
    ${smlm_root}/spec/*.dl
    ${smlm_root}/tools/gen/*
    ${smlm_root}/tools/strata/lib/*)
add_custom_command(
    OUTPUT ${smlm_tables_dir}/smlm_isa.h ${smlm_tables_dir}/smlm_image.h
    COMMAND ${SMLM_RUBY} ${smlm_root}/tools/gen/gen.rb c ${smlm_tables_dir}
    DEPENDS ${smlm_tables_inputs}
    COMMENT "Generating the C tables of spec/isa and spec/image"
    VERBATIM)
add_library(smlm_tables INTERFACE
    ${smlm_tables_dir}/smlm_isa.h ${smlm_tables_dir}/smlm_image.h)
target_include_directories(smlm_tables INTERFACE ${smlm_tables_dir})

add_library(smlmicro STATIC
	src/admission.c
	src/engine.c
	src/interp.c
	src/loader.c
	src/verifier.c
)
target_include_directories(smlmicro PUBLIC include)
target_link_libraries(smlmicro PRIVATE smlm_tables)
target_compile_options(smlmicro PRIVATE ${SMLM_FREESTANDING})

if(SMLM_HOST_TESTS)
	enable_testing()
	add_subdirectory(test)
endif()
