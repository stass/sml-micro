# SPDX-License-Identifier: BSD-2-Clause
#
# The checks of a build laid out by a profile (cmake/profile.cmake), on the
# target's own toolchain: that a profile which does not fit is refused.
#
# profile_changed and profile_added build engine.c with a branch, and with a
# function, that the profile's source did not have.  profile_absent and
# profile_unread configure the build with no profile in the directory it
# names, and with a file there that is none.
list(GET SMLM_PROFILED 0 strategy)
file(READ ${PROJECT_SOURCE_DIR}/src/engine.c engine)
set(from "shares_byte(range_t a, range_t b)\n{\n")
string(REPLACE "${from}" "${from}\tif (a.start == 0)\n\t\treturn (false);\n"
    changed "${engine}")
if(changed STREQUAL engine)
	message(FATAL_ERROR "engine.c has no shares_byte() to seed")
endif()
string(CONCAT added "${engine}" "\nint\tsmlm_seed_added(void);\n\nint\n"
    "smlm_seed_added(void)\n{\n\treturn (0);\n}\n")
foreach(seed_message IN ITEMS "changed|has mismatched data"
    "added|has no data")
	string(REPLACE "|" ";" seed_message "${seed_message}")
	list(GET seed_message 0 seed)
	list(GET seed_message 1 text)
	set(source ${CMAKE_CURRENT_BINARY_DIR}/profile_${seed}/engine.c)
	file(CONFIGURE OUTPUT ${source} CONTENT "${${seed}}" @ONLY)
	set(library profile_seed_${seed})
	add_library(${library} STATIC EXCLUDE_FROM_ALL ${source})
	target_include_directories(${library} PRIVATE
	    ${PROJECT_SOURCE_DIR}/src ${PROJECT_SOURCE_DIR}/include)
	target_link_libraries(${library} PRIVATE smlm_tables)
	target_compile_options(${library} PRIVATE ${SMLM_FREESTANDING}
	    -fprofile-instr-use=${smlm_profile_dir}/${strategy}.profdata
	    ${smlm_profile_options})
	add_test(NAME profile_${seed} COMMAND ${CMAKE_COMMAND}
	    --build ${CMAKE_BINARY_DIR} --target ${library})
	set_tests_properties(profile_${seed} PROPERTIES
	    PASS_REGULAR_EXPRESSION "error: profile data may be [^\n]*${text}")
endforeach()

file(REMOVE_RECURSE ${CMAKE_CURRENT_BINARY_DIR}/profile_absent)
file(WRITE ${CMAKE_CURRENT_BINARY_DIR}/profile_unread/${strategy}.profdata
    "no profile\n")
foreach(case_message IN ITEMS "absent|there[ \n]+is[ \n]+no[ \n]"
    "unread|does[ \n]+not[ \n]+read[ \n]")
	string(REPLACE "|" ";" case_message "${case_message}")
	list(GET case_message 0 case)
	list(GET case_message 1 text)
	set(directory ${CMAKE_CURRENT_BINARY_DIR}/profile_${case})
	add_test(NAME profile_${case} COMMAND ${CMAKE_COMMAND}
	    -S ${PROJECT_SOURCE_DIR} -B ${directory}/build -G Ninja
	    -DCMAKE_TOOLCHAIN_FILE=${CMAKE_TOOLCHAIN_FILE}
	    -DCMAKE_BUILD_TYPE=${CMAKE_BUILD_TYPE}
	    -DSMLM_RUBY:STRING=${SMLM_RUBY} -DSMLM_PROFILE=${directory})
	set_tests_properties(profile_${case} PROPERTIES
	    ENVIRONMENT "CC=${CMAKE_C_COMPILER}"
	    PASS_REGULAR_EXPRESSION "${text}")
endforeach()
