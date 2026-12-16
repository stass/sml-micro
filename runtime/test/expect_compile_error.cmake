# SPDX-License-Identifier: BSD-2-Clause
#
# A negative compile test: SOURCE, compiled by COMPILER with FLAGS (separated
# by "|", so a flag may contain spaces), must fail with a diagnostic
# containing EXPECT.
#
#   cmake -DCOMPILER=cc "-DFLAGS=-std=c11|-ffreestanding" -DSOURCE=x.c \
#       -DEXPECT=text -P <this file>

string(REPLACE "|" ";" flags "${FLAGS}")
execute_process(COMMAND ${COMPILER} ${flags} -fsyntax-only ${SOURCE}
    RESULT_VARIABLE result OUTPUT_VARIABLE out ERROR_VARIABLE err)
if(result EQUAL 0)
	message(FATAL_ERROR "${SOURCE} compiled; it must not")
endif()
string(FIND "${out}${err}" "${EXPECT}" at)
if(at EQUAL -1)
	message(FATAL_ERROR
	    "${SOURCE} failed without a diagnostic naming '${EXPECT}':\n${err}")
endif()
