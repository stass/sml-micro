# SPDX-License-Identifier: BSD-2-Clause
#
# The portable runtime and its host tests.  The top-level Makefile drives two
# builds of this project with SMLM_HOST_TESTS=ON: plain, and SMLM_SANITIZE=ON
# (ASan and UBSan).  A firmware build takes the library alone.

# 3.20: ctest --test-dir, which the Makefile uses.
cmake_minimum_required(VERSION 3.20)
project(smlmicro LANGUAGES C)

option(SMLM_HOST_TESTS "Build the host tests (needs a hosted C library, Ruby and objdump)" OFF)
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

add_library(smlmicro STATIC
	src/engine.c
	src/loader.c
	src/verifier.c
)
target_include_directories(smlmicro PUBLIC include)
target_compile_options(smlmicro PRIVATE ${SMLM_FREESTANDING})

if(SMLM_HOST_TESTS)
	enable_testing()
	add_subdirectory(test)
endif()
