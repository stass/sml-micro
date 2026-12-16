# SPDX-License-Identifier: BSD-2-Clause
#
# The project's C warning set, every warning an error, for the runtime, the
# hosted test code and generated C alike.  The set is clang's, the one
# compiler of runtime sources (runtime/CMakeLists.txt checks it).
# docs/c-style.md "Compiler warnings" gives the reasons, and the warnings
# deliberately left out.

# SMLM_WARNINGS is the set itself, as plain flags, for the negative compile
# tests and the configure-time probe, which must see the flags the build
# compiles with.
set(SMLM_WARNINGS
	-Werror
	-Wall
	-Wextra
	-Wpedantic
	-Walloca
	-Wcast-align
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
add_compile_options(${SMLM_WARNINGS})
