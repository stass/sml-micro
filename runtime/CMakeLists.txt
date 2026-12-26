# SPDX-License-Identifier: BSD-2-Clause
#
# The portable runtime and its host tests.  The top-level Makefile drives two
# builds of this project with SMLM_HOST_TESTS=ON: plain, and SMLM_SANITIZE=ON
# (ASan and UBSan); make soak drives a third, the sanitizer build with
# SMLM_FUZZER=ON.  A firmware build takes the library, smlmicro, alone;
# smlm-verify and the host tests that name no dispatch strategy link the
# same library.

# 3.20: ctest --test-dir, which the Makefile uses.
cmake_minimum_required(VERSION 3.20)
project(smlmicro VERSION 0.1 LANGUAGES C)

set(SMLM_KINDS "" CACHE PATH
    "The directory of the C that smlmc kinds wrote, for a board's table")
option(SMLM_HOST_TESTS "Build the host tests (needs a hosted C library and objdump)" OFF)
option(SMLM_SANITIZE "Build everything with ASan and UBSan" OFF)
option(SMLM_FUZZER "Build the libFuzzer binary and the soak run" OFF)
option(SMLM_TSAN "Build the POSIX port's suite alone, under ThreadSanitizer" OFF)

# The runtime is C23, built with clang 20 or later and with no other compiler:
# the owner chose clang for the code it generates for the interpreter, and clang
# 20 is the first release with every C23 feature the runtime uses (enumerations
# with a fixed underlying type arrived last).  A firmware host with an older or
# other toolchain links the library this project builds.  The standard is a
# flag, not CMAKE_C_STANDARD, which knows C23 only from CMake 3.21.
if(NOT CMAKE_C_COMPILER_ID MATCHES "^(AppleClang|Clang)$")
	message(FATAL_ERROR "The runtime is built with clang 20 or later and "
	    "no other compiler: the project chose clang for the code it "
	    "generates for the interpreter (docs/c-style.md \"Language and "
	    "compiler\").  ${CMAKE_C_COMPILER} is ${CMAKE_C_COMPILER_ID} "
	    "${CMAKE_C_COMPILER_VERSION}; set CC to a clang.")
endif()
if(CMAKE_C_COMPILER_ID STREQUAL "Clang"
    AND CMAKE_C_COMPILER_VERSION VERSION_LESS 20)
	message(FATAL_ERROR "The runtime needs clang 20 or later for C23; "
	    "${CMAKE_C_COMPILER} is clang ${CMAKE_C_COMPILER_VERSION}")
endif()
set(SMLM_C_STANDARD -std=c23)
add_compile_options(${SMLM_C_STANDARD})

include(cmake/warnings.cmake)

# AddressSanitizer checks every access to the stack: the analysis that would
# leave out the provably safe ones takes several gigabytes and most of the
# time of a compile of the interpreter.
if(SMLM_SANITIZE)
	add_compile_options(-fsanitize=address,undefined
	    -fno-sanitize-recover=all -fno-omit-frame-pointer
	    "SHELL:-mllvm -asan-use-stack-safety=0")
	add_link_options(-fsanitize=address,undefined)
endif()

# The suites that run threads, the POSIX port's, also run under
# ThreadSanitizer, which no other sanitizer accompanies.
if(SMLM_TSAN)
	if(SMLM_SANITIZE OR SMLM_FUZZER)
		message(FATAL_ERROR "SMLM_TSAN excludes SMLM_SANITIZE and "
			"SMLM_FUZZER: ThreadSanitizer runs alone")
	endif()
	add_compile_options(-fsanitize=thread -fno-omit-frame-pointer)
	add_link_options(-fsanitize=thread)
endif()

# The environment of every sanitized test.
if(SMLM_SANITIZE)
	# Strict: stack use after return and initialization order are errors,
	# and so are leaks where LeakSanitizer exists (Linux).  A report exits
	# with an error on every host: where it aborts, as macOS does unless
	# told not to, ctest fails a seeded fault whose report is expected.
	set(asan_options "detect_stack_use_after_return=1")
	string(APPEND asan_options ":check_initialization_order=1")
	string(APPEND asan_options ":strict_init_order=1")
	string(APPEND asan_options ":strict_string_checks=1")
	string(APPEND asan_options ":abort_on_error=0")
	if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
		string(APPEND asan_options ":detect_leaks=1")
	endif()
	set(sanitizer_env
	    "ASAN_OPTIONS=${asan_options}"
	    "UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1")
endif()

# The fuzzing build, which make soak alone configures: the host tests'
# sanitizer build with every object instrumented for libFuzzer, and the
# libFuzzer binary of the admission fuzz target (test/CMakeLists.txt).  A
# compiler without libFuzzer (Apple's clang has none) is refused here, so
# make soak never runs without its engine.
if(SMLM_FUZZER)
	if(NOT SMLM_HOST_TESTS OR NOT SMLM_SANITIZE)
		message(FATAL_ERROR "SMLM_FUZZER needs SMLM_HOST_TESTS and "
		    "SMLM_SANITIZE: the fuzz target is a host test, run under "
		    "ASan and UBSan")
	endif()
	try_compile(smlm_has_libfuzzer ${CMAKE_CURRENT_BINARY_DIR}/fuzzer_probe
	    ${CMAKE_CURRENT_SOURCE_DIR}/cmake/fuzzer_probe.c
	    COMPILE_DEFINITIONS -fsanitize=fuzzer
	    LINK_OPTIONS -fsanitize=fuzzer
	    OUTPUT_VARIABLE output)
	if(NOT smlm_has_libfuzzer)
		message(FATAL_ERROR "${CMAKE_C_COMPILER} cannot build a libFuzzer "
		    "binary (-fsanitize=fuzzer), which make soak needs.  Set CC "
		    "to a clang that ships libFuzzer, such as LLVM's own clang "
		    "(Apple's has none), and configure a fresh build directory: "
		    "remove this one first.  The compiler said:\n${output}")
	endif()
	add_compile_options(-fsanitize=fuzzer-no-link)
endif()

# The runtime is freestanding, in host builds too: the compiler's own headers
# are the only ones it can include, so a C library header fails to compile.
# Storage the host lends is untyped bytes to the runtime, which places its
# own structures in it, so the runtime is built without type-based alias
# analysis.
set(SMLM_FREESTANDING -ffreestanding -nostdlibinc -fno-strict-aliasing)
# The float steps round each operation once in its declared type: no contraction
# into a fused multiply-add, and no errno, so on a core with the format in
# hardware a square root is the core's instruction, not a call into a math
# library.  A build for a core without that hardware links only the float
# helpers whose results pass the float vectors on its firmware as linked.
# steps.h asserts the evaluation method.
list(APPEND SMLM_FREESTANDING -ffp-contract=off -fno-math-errno)
# A 32-bit x86 host build (the Makefile's host32, -m32 on an x86-64 host)
# computes both formats with SSE2, not with the x87, whose wider format rounds
# a real result twice; steps.h asserts it.  The 32-bit x86 test build adds the
# x87 seeded faults (test/CMakeLists.txt).  The compiler's own macro names the
# target, whatever the flags that chose it.
include(CheckSymbolExists)
check_symbol_exists(__i386__ "" SMLM_X86_32)
if(SMLM_X86_32)
	list(APPEND SMLM_FREESTANDING -msse2 -mfpmath=sse)
endif()

# Facts of a device's core that its toolchain file states.  There is no C
# math library to call, so where the core has no square root instruction
# the runtime computes the root itself (src/soft_sqrt.h): with no FPU
# (SMLM_NO_FPU), the root of an f32 and of a real; with an FPU of single
# precision only (SMLM_NO_FPU_DP), the root of a real alone.  A core
# without exclusive access (SMLM_PORT_SHARED_WORDS)
# has no lock-free 32-bit atomic, so its port supplies the functions the
# compiler calls for the shared words instead (src/defs.h).
option(SMLM_NO_FPU "The core has no FPU: the runtime's own square roots" OFF)
option(SMLM_NO_FPU_DP
    "The core's FPU has no double precision: the runtime's own real square root"
    OFF)
option(SMLM_PORT_SHARED_WORDS
    "The port supplies the shared words' access functions" OFF)
if(SMLM_NO_FPU)
	list(APPEND SMLM_FREESTANDING -DSMLM_NO_FPU)
endif()
if(SMLM_NO_FPU_DP)
	list(APPEND SMLM_FREESTANDING -DSMLM_NO_FPU_DP)
endif()
# clang warns of every such call (-Watomic-alignment); on this build the
# calls are the design, and the link check bounds them to the three.
if(SMLM_PORT_SHARED_WORDS)
	list(APPEND SMLM_FREESTANDING -DSMLM_PORT_SHARED_WORDS
	    -Wno-atomic-alignment)
endif()
# A port whose core fetches its code through a small cache, and RAM without
# one, runs the loop of computed goto from RAM (interp.c): its memory script
# places the sections .smlm_loop and .smlm_loop_table there.
option(SMLM_LOOP_IN_RAM
    "The computed-goto loop and its table lie in sections of their own" OFF)
if(SMLM_LOOP_IN_RAM)
	list(APPEND SMLM_FREESTANDING -DSMLM_LOOP_IN_RAM)
endif()

# The compiler must accept the C23 the runtime uses, with the runtime's own
# flags.  This, not the version number, is the check that holds for every
# clang: Apple's numbers its releases apart from LLVM's, and a broken
# installation can lack the compiler's own headers.  A function, so that the
# probe's target type does not replace a toolchain file's.
function(smlm_check_c23)
	set(CMAKE_TRY_COMPILE_TARGET_TYPE STATIC_LIBRARY)
	try_compile(smlm_has_c23 ${CMAKE_CURRENT_BINARY_DIR}/c23_probe
	    ${CMAKE_CURRENT_SOURCE_DIR}/cmake/c23_probe.c
	    COMPILE_DEFINITIONS ${SMLM_C_STANDARD} ${SMLM_FREESTANDING}
	    ${SMLM_WARNINGS}
	    OUTPUT_VARIABLE output)
	if(NOT smlm_has_c23)
		message(FATAL_ERROR "${CMAKE_C_COMPILER} does not compile the "
		    "C23 the runtime uses (runtime/cmake/c23_probe.c, with the "
		    "runtime's flags and warnings); the runtime needs clang 20 "
		    "or later.  The compiler said:\n${output}")
	endif()
endfunction()
smlm_check_c23()

include(cmake/dispatch.cmake)
include(cmake/profile.cmake)

# The instruction, image, trace, collector, run-format, app-slot and Bluetooth
# tables (smlm_isa.h, smlm_image.h, smlm_trace.h, smlm_codec.h, smlm_sched.h,
# smlm_run.h, smlm_slot.h, smlm_bluetooth.h), the instructions of a program that a test writes by hand
# (smlm_ops.h, for test/assembly.h) and the loop that the Arm ports time
# (smlm_loop.h), generated from spec/isa, spec/image,
# spec/trace, spec/sched, spec/run, spec/slot and spec/bluetooth by tools/gen/gen.rb into a directory it
# owns in the build tree.  The command reruns when any specification, the
# generator or the Strata library changes; the generator rewrites only headers
# whose text changed, so Ninja (restat) recompiles nothing when none did.
# Targets get the headers by linking smlm_tables.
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
        ${smlm_tables_dir}/smlm_trace.h ${smlm_tables_dir}/smlm_sched.h
        ${smlm_tables_dir}/smlm_run.h ${smlm_tables_dir}/smlm_codec.h
        ${smlm_tables_dir}/smlm_ops.h ${smlm_tables_dir}/smlm_loop.h
        ${smlm_tables_dir}/smlm_slot.h ${smlm_tables_dir}/smlm_budget.h
        ${smlm_tables_dir}/smlm_bluetooth.h
    COMMAND ${SMLM_RUBY} ${smlm_root}/tools/gen/gen.rb c ${smlm_tables_dir}
    DEPENDS ${smlm_tables_inputs}
    COMMENT "Generating the C tables of spec/isa, spec/image, spec/trace, spec/budget, spec/bluetooth, spec/sched, spec/run and spec/slot"
    VERBATIM)
add_library(smlm_tables INTERFACE
    ${smlm_tables_dir}/smlm_isa.h ${smlm_tables_dir}/smlm_image.h
    ${smlm_tables_dir}/smlm_trace.h ${smlm_tables_dir}/smlm_sched.h
    ${smlm_tables_dir}/smlm_run.h ${smlm_tables_dir}/smlm_codec.h
    ${smlm_tables_dir}/smlm_ops.h ${smlm_tables_dir}/smlm_loop.h
    ${smlm_tables_dir}/smlm_slot.h ${smlm_tables_dir}/smlm_budget.h
    ${smlm_tables_dir}/smlm_bluetooth.h)
target_include_directories(smlm_tables INTERFACE ${smlm_tables_dir})

# The table of the kinds of device as smlmc kinds wrote it, for what has a
# board's table, which says so by smlm_need_kinds.
if(SMLM_KINDS)
	add_library(smlm_kinds STATIC ${SMLM_KINDS}/smlm_kinds.c)
	target_compile_options(smlm_kinds PRIVATE ${SMLM_FREESTANDING}
	    -ffunction-sections -fdata-sections)
	target_include_directories(smlm_kinds PUBLIC ${SMLM_KINDS}
	    ${CMAKE_CURRENT_SOURCE_DIR}/include)
endif()
function(smlm_need_kinds what)
	if(NOT TARGET smlm_kinds)
		message(FATAL_ERROR "SMLM_KINDS names no directory that smlmc "
		    "kinds wrote, which ${what} need")
	endif()
endfunction()

# One archive of the runtime, its sources compiled with the given
# definitions.  smlmicro, below, is the archive that ships: one dispatch
# strategy and no counters.  The host tests add archives of their own
# (test/CMakeLists.txt), built the same way.
function(smlm_runtime_archive name)
	add_library(${name} STATIC
		${PROJECT_SOURCE_DIR}/src/admission.c
		${PROJECT_SOURCE_DIR}/src/bit_write.c
		${PROJECT_SOURCE_DIR}/src/codec.c
		${PROJECT_SOURCE_DIR}/src/container.c
		${PROJECT_SOURCE_DIR}/src/engine.c
		${PROJECT_SOURCE_DIR}/src/interp.c
		${PROJECT_SOURCE_DIR}/src/loader.c
		${PROJECT_SOURCE_DIR}/src/mailbox.c
		${PROJECT_SOURCE_DIR}/src/message_decode.c
		${PROJECT_SOURCE_DIR}/src/object.c
		${PROJECT_SOURCE_DIR}/src/bound.c
		${PROJECT_SOURCE_DIR}/src/devices.c
		${PROJECT_SOURCE_DIR}/src/refusal_text.c
		${PROJECT_SOURCE_DIR}/src/peers.c
		${PROJECT_SOURCE_DIR}/src/restarts.c
		${PROJECT_SOURCE_DIR}/src/process_block.c
		${PROJECT_SOURCE_DIR}/src/registrations.c
		${PROJECT_SOURCE_DIR}/src/ring.c
		${PROJECT_SOURCE_DIR}/src/sched.c
		${PROJECT_SOURCE_DIR}/src/schemas.c
		${PROJECT_SOURCE_DIR}/src/timers.c
		${PROJECT_SOURCE_DIR}/src/trace_writer.c
		${PROJECT_SOURCE_DIR}/src/utf8.c
		${PROJECT_SOURCE_DIR}/src/verifier.c
		${PROJECT_SOURCE_DIR}/src/watches.c
	)
	target_include_directories(${name} PUBLIC ${PROJECT_SOURCE_DIR}/include)
	target_link_libraries(${name} PRIVATE smlm_tables)
	target_compile_options(${name} PRIVATE ${SMLM_FREESTANDING})
	target_compile_definitions(${name} PRIVATE ${ARGN}
	    ${SMLM_TAIL_DEFINITION})
	set_property(SOURCE ${PROJECT_SOURCE_DIR}/src/interp.c
	    TARGET_DIRECTORY ${name} PROPERTY COMPILE_OPTIONS
	    ${SMLM_TAIL_OPTIONS}
	    "$<$<BOOL:$<TARGET_PROPERTY:SMLM_SWITCH_ALONE>>:${SMLM_SWITCH_OPTIONS}>")
	if("SMLM_DISPATCH_IS_SWITCH" IN_LIST ARGN AND
	    NOT "SMLM_EVERY_DISPATCH" IN_LIST ARGN)
		set_property(TARGET ${name} PROPERTY SMLM_SWITCH_ALONE ON)
	endif()
	smlm_use_profile(${name} ${ARGN})
endfunction()
smlm_runtime_archive(smlmicro ${SMLM_DISPATCH_DEFINITION})

# The trace's readers, of its binary form (src/trace_reader.h) and its text
# form (src/trace_text.h, with the printer): a library of their own, since
# only a replay reads a trace (smlm in logical time, and a bare-metal port's
# scripted mode), so the archive a device's
# firmware links keeps only the writer.  Freestanding like the runtime, so
# the fuzz targets and tests reach the code a replay runs.
add_library(smlm_trace_readers STATIC
    ${PROJECT_SOURCE_DIR}/src/trace_reader.c
    ${PROJECT_SOURCE_DIR}/src/trace_text.c)
target_include_directories(smlm_trace_readers PUBLIC
    ${PROJECT_SOURCE_DIR}/include)
target_link_libraries(smlm_trace_readers PRIVATE smlm_tables)
target_compile_options(smlm_trace_readers PRIVATE ${SMLM_FREESTANDING})

# The board firmware's part of the run format shared by every board: the
# format's CRC-32, the reader of the runner's line, which is untrusted
# input, and the writer of the firmware's lines.  Freestanding, for the
# firmware, and built for the host too, for its tests and fuzz target.
add_library(smlm_run_lines STATIC ${PROJECT_SOURCE_DIR}/src/run_line.c
    ${PROJECT_SOURCE_DIR}/src/run_write.c)
target_include_directories(smlm_run_lines INTERFACE
    ${PROJECT_SOURCE_DIR}/src)
target_link_libraries(smlm_run_lines PUBLIC smlm_tables)
target_compile_options(smlm_run_lines PRIVATE ${SMLM_FREESTANDING})

# The readers of the app slot's header and of the ready-made firmware's report,
# the lines of the loader over a serial port, and the digest by which the header
# names the image.
add_library(smlm_slot STATIC ${PROJECT_SOURCE_DIR}/src/slot_header.c
    ${PROJECT_SOURCE_DIR}/src/slot_report.c
    ${PROJECT_SOURCE_DIR}/src/loader_line.c ${PROJECT_SOURCE_DIR}/src/sha256.c)
target_include_directories(smlm_slot INTERFACE
    ${PROJECT_SOURCE_DIR}/src)
target_link_libraries(smlm_slot PUBLIC smlm_run_lines smlm_tables)
target_compile_options(smlm_slot PRIVATE ${SMLM_FREESTANDING})

# The host tools over the runtime, hosted C built for the machine the build
# runs on, so a build for a device has none: smlm-verify judges an image file
# by the runtime's container reader and admission
# (tools/smlm-verify/smlm-verify.c), and reaches them through their
# interfaces in src/ as the tests do.
# The tools' one reader of files (section_file.h: images, and the section
# files of the differential test runner, test/differential_runner.c) is a
# library of its own.
if(NOT CMAKE_CROSSCOMPILING)
	add_library(smlm_section_file STATIC
	    ${smlm_root}/tools/smlm-verify/section_file.c)
	target_include_directories(smlm_section_file PUBLIC
	    ${smlm_root}/tools/smlm-verify)
	target_link_libraries(smlm_section_file PRIVATE smlm_tables)
	# A file past 2 GiB is read on a 32-bit host as on a 64-bit one.
	target_compile_definitions(smlm_section_file PRIVATE
	    _FILE_OFFSET_BITS=64)

	# The verdict on an image and its words (verdict.h), which smlm-verify
	# prints and smlm refuses by.
	add_library(smlm_verdict STATIC ${smlm_root}/tools/smlm-verify/verdict.c
	    ${smlm_root}/tools/smlm-verify/kinds_file.c)
	target_include_directories(smlm_verdict PUBLIC
	    ${smlm_root}/tools/smlm-verify src)
	target_link_libraries(smlm_verdict PUBLIC smlmicro smlm_tables)

	add_executable(smlm-verify ${smlm_root}/tools/smlm-verify/smlm-verify.c)
	target_include_directories(smlm-verify PRIVATE src)
	target_link_libraries(smlm-verify PRIVATE smlm_section_file
	    smlm_verdict smlmicro smlm_tables)

	# smlm-inspect, which shows what an image holds.  Its reader of the
	# schema section is a library of its own, which the reader's tests link.
	add_library(smlm_schema_text STATIC
	    ${smlm_root}/tools/smlm-inspect/schema_text.c)
	target_include_directories(smlm_schema_text
	    PUBLIC ${smlm_root}/tools/smlm-inspect PRIVATE src)
	target_link_libraries(smlm_schema_text PRIVATE smlm_tables)

	add_executable(smlm-inspect ${smlm_root}/tools/smlm-inspect/smlm-inspect.c)
	target_include_directories(smlm-inspect PRIVATE src)
	target_link_libraries(smlm-inspect PRIVATE smlm_schema_text
	    smlm_section_file smlmicro smlm_tables)

	# smlm, which runs images on this host over the runtime and the POSIX
	# port (tools/smlm/smlm.c).  Its host loop is a library of its own, which
	# the loop's tests link.
	add_library(smlm_host_loop STATIC ${smlm_root}/tools/smlm/host_loop.c)
	target_include_directories(smlm_host_loop PUBLIC ${smlm_root}/tools/smlm)
	target_link_libraries(smlm_host_loop PUBLIC smlm_posix smlmicro)

	# smlm's work on a board (tools/smlm/board.h), and under it the
	# computer: the list of USB devices, which each system gives its own way,
	# a board's console and the runs of picotool; and the project that a
	# person starts from.
	if(APPLE)
		set(smlm_usb_devices usb_devices_macos.c)
	elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
		set(smlm_usb_devices usb_devices_linux.c)
	elseif(CMAKE_SYSTEM_NAME STREQUAL "FreeBSD")
		set(smlm_usb_devices usb_devices_freebsd.c)
	else()
		message(FATAL_ERROR "smlm cannot list the USB devices of "
		    "${CMAKE_SYSTEM_NAME}: tools/smlm/usb_devices.h needs a "
		    "source for it")
	endif()
	add_library(smlm_board STATIC)
	foreach(source IN ITEMS board.c board_lines.c board_words.c console.c
	    fault_words.c new_project.c own_path.c picotool.c program_words.c
	    project.c serial_board.c serial_ports.c source_map.c tool_run.c usb_text.c ${smlm_usb_devices})
		target_sources(smlm_board PRIVATE
		    ${smlm_root}/tools/smlm/${source})
	endforeach()
	target_include_directories(smlm_board PUBLIC ${smlm_root}/tools/smlm)
	target_link_libraries(smlm_board PUBLIC smlm_slot smlm_section_file smlmicro)
	if(APPLE)
		target_link_libraries(smlm_board PUBLIC "-framework IOKit"
		    "-framework CoreFoundation")
	endif()
	add_library(smlm_board_command STATIC
	    ${smlm_root}/tools/smlm/board_command.c)
	target_compile_definitions(smlm_board_command PRIVATE
	    SMLM_RELEASE="${PROJECT_VERSION}")
	target_link_libraries(smlm_board_command PUBLIC smlm_board)
	target_link_libraries(smlm_board_command PRIVATE smlm_posix smlmicro)

	# An image for a board is judged by the kinds that its firmware has.
	smlm_need_kinds("smlm run")
	# smlm, and the same on a computer that has no board, for the tests that
	# start its commands for one.
	add_executable(smlm)
	add_executable(smlm_no_boards EXCLUDE_FROM_ALL
	    ${smlm_root}/tools/smlm/test/no_usb_devices.c)
	foreach(program IN ITEMS smlm smlm_no_boards)
		target_sources(${program} PRIVATE
		    ${smlm_root}/tools/smlm/smlm.c
		    ${smlm_root}/tools/smlm/schedule.c)
		target_include_directories(${program} PRIVATE src)
		target_link_libraries(${program} PRIVATE smlm_board_command
		    smlm_host_loop smlm_section_file smlm_kinds
		    smlm_verdict smlm_trace_readers smlm_posix smlmicro
		    smlm_tables)
	endforeach()
endif()

if(SMLM_HOST_TESTS)
	enable_testing()
endif()
# The POSIX port, for the machine the build runs on.
if(NOT CMAKE_CROSSCOMPILING)
	add_subdirectory(ports/posix)
endif()
if(SMLM_HOST_TESTS AND NOT SMLM_TSAN)
	add_subdirectory(test)

	# The device ports' pure decisions, which each port's host_tests.cmake
	# builds for this machine.
	file(GLOB smlm_port_host_tests CONFIGURE_DEPENDS
	    ${CMAKE_CURRENT_SOURCE_DIR}/ports/*/host_tests.cmake)
	foreach(tests IN LISTS smlm_port_host_tests)
		include(${tests})
	endforeach()

	# smlm's tests, which spawn the smlm of this build for a computer without
	# boards.
	add_executable(test_smlm ${smlm_root}/tools/smlm/test/test_smlm.c)
	target_include_directories(test_smlm PRIVATE src test)
	target_compile_definitions(test_smlm PRIVATE
	    SMLM_BINARY="$<TARGET_FILE:smlm_no_boards>")
	target_link_libraries(test_smlm PRIVATE smlm_host_loop smlm_trace_readers
	    smlm_section_file smlm_container_samples smlm_unit smlm_tables
	    smlm_vectors smlm_blink_images smlm_posix smlmicro)
	add_dependencies(test_smlm smlm_no_boards)
	add_test(NAME test_smlm COMMAND test_smlm)
	if(SMLM_SANITIZE)
		set_tests_properties(test_smlm PROPERTIES
		    ENVIRONMENT "${sanitizer_env}")
	endif()

	# smlm's work on a board, over a modeled computer and board, and what it
	# stands on.
	add_executable(test_board ${smlm_root}/tools/smlm/test/test_board.c)
	target_include_directories(test_board PRIVATE test)
	target_link_libraries(test_board PRIVATE smlm_board smlm_unit)
	add_test(NAME test_board COMMAND test_board)
	# The same over a serial port: a desk whose board is the ready-made
	# firmware's load mode, behind two wires.
	set(smlm_desk ${smlm_root}/tools/smlm/test/serial_desk.c
	    ${CMAKE_CURRENT_SOURCE_DIR}/test/loader_board.c)
	add_executable(test_serial_board
	    ${smlm_root}/tools/smlm/test/test_serial_board.c ${smlm_desk})
	target_include_directories(test_serial_board PRIVATE test)
	target_link_libraries(test_serial_board PRIVATE smlm_fuzz_serial_board
	    smlm_board smlm_loader smlm_unit)
	target_compile_definitions(test_serial_board PRIVATE
	    "SMLM_FUZZ_SERIAL_BOARD_FINDINGS=\"${PROJECT_SOURCE_DIR}/test/fuzz/serial_board\"")
	add_test(NAME test_serial_board COMMAND test_serial_board)
	add_executable(test_project ${smlm_root}/tools/smlm/test/test_project.c)
	target_include_directories(test_project PRIVATE test)
	target_link_libraries(test_project PRIVATE smlm_board smlm_unit)
	add_test(NAME test_project COMMAND test_project)
	add_executable(test_source_map
	    ${smlm_root}/tools/smlm/test/test_source_map.c)
	target_include_directories(test_source_map PRIVATE test)
	target_link_libraries(test_source_map PRIVATE smlm_board smlm_unit)
	add_test(NAME test_source_map COMMAND test_source_map)
	add_executable(test_board_tools
	    ${smlm_root}/tools/smlm/test/test_board_tools.c)
	target_include_directories(test_board_tools PRIVATE test)
	target_link_libraries(test_board_tools PRIVATE smlm_fuzz_board_text
	    smlm_board smlm_unit)
	target_compile_definitions(test_board_tools PRIVATE
	    "SMLM_FUZZ_BOARD_TEXT_FINDINGS=\"${PROJECT_SOURCE_DIR}/test/fuzz/board_text\"")
	add_test(NAME test_board_tools COMMAND test_board_tools)
	if(SMLM_SANITIZE)
		set_tests_properties(test_board test_board_tools test_project
		    test_serial_board PROPERTIES
		    ENVIRONMENT "${sanitizer_env}")
	endif()

	# The seeded faults of that work (SMLM_BOARD_SEED_*): each test is built
	# with one, compiled in ahead of the library's, and passes only if the
	# named case fails on the named check: the image written before the
	# header's erase, any firmware taken for SMLMicro, a range outside the
	# slot, a board's text printed as it came, the need after the refused one
	# taken for its line, a name of a project printed as it came, a program
	# that an interrupt removes from the board, another image's lines shown,
	# the line of the code after a fault, a line of the library's shown as the
	# program's, a chain of calls without an end, a name of the source printed
	# as it came, and a process that a run started left behind.
	foreach(seed_case IN ITEMS
	    "image_first|board.c|test_board|test_cut_writes|starts != STARTS_DAMAGED"
	    "any_firmware|board.c|test_board|test_foreign_board|load_image.. is"
	    "any_range|picotool.c|test_board|test_command_ranges|!picotool_command"
	    "raw_text|board_words.c|test_board|test_found_words|says"
	    "raw_name|program_words.c|test_project|test_refused_device|says"
	    "next_need|program_words.c|test_project|test_refused_device|says"
	    "leaves_stopped|board.c|test_board|test_left_running|model.changes is"
	    "another_image|board.c|test_board|test_reports|load_image.. is"
	    "next_run|source_map.c|test_source_map|test_places|source_map_at"
	    "library_line|source_map.c|test_source_map|test_places|source_map_stop"
	    "call_after|source_map.c|test_source_map|test_refused|!source_map_read"
	    "raw_source_name|fault_words.c|test_source_map|test_words|says"
	    "group_left|tool_run.c|test_board_tools|test_run_ends_all|!left")
		string(REPLACE "|" ";" seed_case "${seed_case}")
		list(GET seed_case 0 seed)
		list(GET seed_case 1 source)
		list(GET seed_case 2 test)
		list(GET seed_case 3 case)
		list(GET seed_case 4 check)
		string(TOUPPER "${seed}" seed_macro)
		set(name ${test}_seed_${seed})
		add_executable(${name} ${smlm_root}/tools/smlm/test/${test}.c
		    ${smlm_root}/tools/smlm/${source})
		target_include_directories(${name} PRIVATE test)
		target_link_libraries(${name} PRIVATE smlm_fuzz_board_text
		    smlm_board smlm_unit)
		target_compile_definitions(${name} PRIVATE
		    SMLM_BOARD_SEED_${seed_macro}
		    "SMLM_FUZZ_BOARD_TEXT_FINDINGS=\"${PROJECT_SOURCE_DIR}/test/fuzz/board_text\"")
		add_test(NAME ${name} COMMAND ${name} ${case})
		set_tests_properties(${name} PROPERTIES PASS_REGULAR_EXPRESSION
		    "FAIL ${case}: .*${test}\\.c:[0-9]+: ${check}")
		if(SMLM_SANITIZE)
			set_tests_properties(${name} PROPERTIES
			    ENVIRONMENT "${sanitizer_env}")
		endif()
	endforeach()

	# The seeded faults of a load over a serial port (SMLM_SERIAL_SEED_*),
	# built and judged alike: a port taken for a board that said nothing, a
	# loader's line and a report taken without the command's number, a request
	# without the newline before it, and a failure of the firmware after the
	# program's start passed over.
	foreach(seed_case IN ITEMS
	    "unheard|test_silent_ports|desk.wrote.0. is [0-9]+, expected 0"
	    "any_number|test_forged_lines|desk.astray is [0-9]+, expected 0"
	    "any_report|test_forged_report|desk_holds.NULL, 0."
	    "no_newline|test_half_a_line|desk.now < "
	    "failure_unheard|test_failing_program|run.SMALL. is [0-9]+, expected [0-9]+")
		string(REPLACE "|" ";" seed_case "${seed_case}")
		list(GET seed_case 0 seed)
		list(GET seed_case 1 case)
		list(GET seed_case 2 check)
		string(TOUPPER "${seed}" seed_macro)
		set(name test_serial_board_seed_${seed})
		add_executable(${name} ${smlm_desk}
		    ${smlm_root}/tools/smlm/test/test_serial_board.c
		    ${smlm_root}/tools/smlm/serial_board.c)
		target_include_directories(${name} PRIVATE test)
		target_link_libraries(${name} PRIVATE smlm_fuzz_serial_board
		    smlm_board smlm_loader smlm_unit)
		target_compile_definitions(${name} PRIVATE
		    SMLM_SERIAL_SEED_${seed_macro}
		    "SMLM_FUZZ_SERIAL_BOARD_FINDINGS=\"${PROJECT_SOURCE_DIR}/test/fuzz/serial_board\"")
		add_test(NAME ${name} COMMAND ${name} ${case})
		set_tests_properties(${name} PROPERTIES PASS_REGULAR_EXPRESSION
		    "FAIL ${case}: .*test_serial_board\\.c:[0-9]+: ${check}")
		if(SMLM_SANITIZE)
			set_tests_properties(${name} PROPERTIES
			    ENVIRONMENT "${sanitizer_env}")
		endif()
	endforeach()

	# smlm's seeded faults: an smlm and its tests built with one fault
	# (SMLM_SMLM_SEED_*), the tests spawning that smlm, which pass only if
	# the named case fails on the named check of test_smlm.c: no bound on an
	# image file, a path printed past the escaping funnel, an idle run with
	# a wake time taken for the end, a run that leaves intakes of its
	# schedule untaken passed as followed, a partial trace passed as
	# complete, a build that failed followed by its board.
	foreach(seed_case IN ITEMS
	    "no_image_bound|smlm_refuses_large|strcmp.o.err, want."
	    "raw_path|smlm_usage|strncmp.o.err, .smlm: -x"
	    "idle_wake_ends|loop_decides|host_loop_next.timer, false. is 2"
	    "build_ignored|smlm_run_ends_with_the_build|exited.&o, 3."
	    "status_only|smlm_refuses_schedule|exited.&o, HOST_EXIT_DIVERGED."
	    "partial_unreported|smlm_reports_partial_trace|exited.&o, HOST_EXIT_PARTIAL.")
		string(REPLACE "|" ";" seed_case "${seed_case}")
		list(GET seed_case 0 seed)
		list(GET seed_case 1 case)
		list(GET seed_case 2 check)
		string(TOUPPER "${seed}" seed_macro)
		set(seeded smlm_seed_${seed})
		set(name test_smlm_seed_${seed})
		add_executable(${seeded} ${smlm_root}/tools/smlm/smlm.c
		    ${smlm_root}/tools/smlm/test/no_usb_devices.c
		    ${smlm_root}/tools/smlm/schedule.c
		    ${smlm_root}/tools/smlm/host_loop.c)
		add_executable(${name} ${smlm_root}/tools/smlm/test/test_smlm.c
		    ${smlm_root}/tools/smlm/host_loop.c)
		target_include_directories(${seeded} PRIVATE src
		    ${smlm_root}/tools/smlm)
		target_include_directories(${name} PRIVATE src test
		    ${smlm_root}/tools/smlm)
		target_link_libraries(${seeded} PRIVATE smlm_board_command
		    smlm_section_file smlm_kinds
		    smlm_verdict smlm_trace_readers smlm_posix smlmicro smlm_tables)
		target_link_libraries(${name} PRIVATE smlm_section_file
		    smlm_trace_readers smlm_container_samples smlm_unit smlm_tables smlm_vectors
		    smlm_blink_images smlm_posix smlmicro)
		target_compile_definitions(${seeded} PRIVATE
		    SMLM_SMLM_SEED_${seed_macro})
		target_compile_definitions(${name} PRIVATE
		    SMLM_SMLM_SEED_${seed_macro}
		    SMLM_BINARY="$<TARGET_FILE:${seeded}>")
		add_dependencies(${name} ${seeded})
		add_test(NAME ${name} COMMAND ${name} ${case})
		set_tests_properties(${name} PROPERTIES PASS_REGULAR_EXPRESSION
		    "FAIL ${case}: .*test_smlm\\.c:[0-9]+: ${check}")
		if(SMLM_SANITIZE)
			set_tests_properties(${name} PROPERTIES
			    ENVIRONMENT "${sanitizer_env}")
		endif()
	endforeach()
endif()

# A device build: the port SMLM_PORT names (ports/<port>/), configured with
# that port's toolchain file, adds its firmware and their tests.
set(SMLM_PORT "" CACHE STRING "The port whose firmware to build, or none")
if(SMLM_PORT)
	if(SMLM_HOST_TESTS)
		message(FATAL_ERROR "SMLM_PORT builds firmware for a device; the "
		    "host tests (SMLM_HOST_TESTS) are a separate build")
	endif()
	enable_testing()
	add_subdirectory(ports/${SMLM_PORT})
	if(SMLM_PROFILED)
		include(test/profile_check.cmake)
	endif()
endif()
