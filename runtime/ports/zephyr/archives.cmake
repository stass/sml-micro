# SPDX-License-Identifier: BSD-2-Clause
#
# What a Zephyr firmware of this core links of ours, compiled with the
# runtime by the runtime's compiler: one archive for each case of the port's
# test firmware, beside the runtime's own.  The build identifier is the board
# runner's rule, the first word of the SHA-256 of the firmware's name.  An
# archive needs nothing of Zephyr, and none is built unless a Zephyr target
# asks for it.
set(smlm_zephyr ${CMAKE_CURRENT_LIST_DIR})

function(smlm_zephyr_archive name case)
	string(SHA256 build zephyr_${name})
	string(SUBSTRING ${build} 0 8 build)
	add_library(smlm_zephyr_${name} STATIC EXCLUDE_FROM_ALL
	    ${smlm_zephyr}/test_zephyr.c ${smlm_zephyr}/run.c ${ARGN})
	target_compile_options(smlm_zephyr_${name} PRIVATE ${SMLM_FREESTANDING}
	    -ffunction-sections -fdata-sections)
	target_compile_definitions(smlm_zephyr_${name} PRIVATE
	    SMLM_ZEPHYR_CASE_${case} SMLM_ZEPHYR_BUILD=0x${build}u)
	target_include_directories(smlm_zephyr_${name} PRIVATE ${smlm_zephyr}
	    ${PROJECT_SOURCE_DIR}/ports/arm-m ${PROJECT_SOURCE_DIR}/src)
	target_link_libraries(smlm_zephyr_${name} PRIVATE smlmicro
	    smlm_run_lines smlm_tables)
endfunction()

smlm_zephyr_archive(fault FAULT)
smlm_zephyr_archive(stack STACK)
if(SMLM_APP_IMAGES)
	foreach(name IN ITEMS app seed_thread seed_priority)
		smlm_zephyr_archive(${name} APP ${SMLM_APP_IMAGES}
		    ${PROJECT_SOURCE_DIR}/ports/arm-m/port_test.c
		    ${PROJECT_SOURCE_DIR}/ports/arm-m/test_app.c)
		target_compile_definitions(smlm_zephyr_${name} PRIVATE
		    SMLM_APP_FIRST_ALONE)
	endforeach()
endif()
