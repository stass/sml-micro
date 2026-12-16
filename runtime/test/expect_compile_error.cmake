# SPDX-License-Identifier: BSD-2-Clause
#
# A negative compile test: COMMAND, a compiler or a checker the build runs at
# compile time, given SOURCE and then ARGS, must fail with a diagnostic
# containing EXPECT.  COMMAND and ARGS separate their arguments by "|", so
# an argument may contain spaces; ARGS may be empty.
#
#   cmake "-DCOMMAND=cc|-std=c11|-fsyntax-only" -DSOURCE=x.c \
#       -DEXPECT=text -P <this file>
#   cmake "-DCOMMAND=clang-tidy|--checks=-*,misc-no-recursion" -DSOURCE=x.c \
#       "-DARGS=--|-std=c11" -DEXPECT=misc-no-recursion -P <this file>

string(REPLACE "|" ";" command "${COMMAND}")
string(REPLACE "|" ";" args "${ARGS}")
execute_process(COMMAND ${command} ${SOURCE} ${args}
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
if(NOT result MATCHES "^[0-9]+$")
	message(FATAL_ERROR "could not run ${command}: ${result}")
endif()
if(result EQUAL 0)
	message(FATAL_ERROR "${SOURCE} compiled; it must not")
endif()
string(FIND "${out}${err}" "${EXPECT}" at)
if(at EQUAL -1)
	message(FATAL_ERROR
	    "${SOURCE} failed without a diagnostic naming '${EXPECT}':\n${out}${err}")
endif()
