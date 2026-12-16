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

# SMLM_WARNINGS is the set itself, as plain flags (the compiler is checked
# above, so no generator expression is needed), for the negative compile
# tests that must see the flags the build compiles with.
set(SMLM_WARNINGS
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
)
if(CMAKE_C_COMPILER_ID STREQUAL "GNU")
	list(APPEND SMLM_WARNINGS
		-Wcast-align=strict
		-Wduplicated-branches
		-Wduplicated-cond
		-Wlogical-op
		-Wshift-overflow=2
	)
else()
	list(APPEND SMLM_WARNINGS -Wcast-align)
endif()
add_compile_options(${SMLM_WARNINGS})
