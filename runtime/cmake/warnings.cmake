# SPDX-License-Identifier: BSD-2-Clause
#
# The project's C warning set, every warning an error, for the runtime, the
# hosted test code and generated C alike.  docs/c-style.md "Compiler
# warnings" gives the reasons, and the warnings deliberately left out.

if(NOT CMAKE_C_COMPILER_ID MATCHES "^(AppleClang|Clang|GNU)$")
	message(FATAL_ERROR
	    "The C warning set is defined for clang and gcc, not for "
	    "${CMAKE_C_COMPILER_ID}")
endif()

add_compile_options(
	-Werror
	-Wall
	-Wextra
	-Wpedantic
	-Walloca
	-Wcast-qual
	-Wconversion
	-Wdeclaration-after-statement
	-Wformat=2
	-Wmissing-prototypes
	-Wmissing-variable-declarations
	-Wnested-externs
	-Wold-style-definition
	-Wpointer-arith
	-Wredundant-decls
	-Wshadow
	-Wstrict-prototypes
	-Wswitch-enum
	-Wundef
	-Wvla
	-Wwrite-strings
	$<$<C_COMPILER_ID:AppleClang,Clang>:-Wcast-align>
	$<$<C_COMPILER_ID:GNU>:-Wcast-align=strict>
	$<$<C_COMPILER_ID:GNU>:-Wduplicated-branches>
	$<$<C_COMPILER_ID:GNU>:-Wduplicated-cond>
	$<$<C_COMPILER_ID:GNU>:-Wlogical-op>
	$<$<C_COMPILER_ID:GNU>:-Wshift-overflow=2>
)
