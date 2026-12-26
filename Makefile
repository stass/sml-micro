# SMLMicro top-level build: the entry point for every check.
#
# Each component adds its own check-<component> target and its
# suites to GATE below.
#
# Build output goes out of tree, to $(BUILD).  Override it per command,
# for example: make gate BUILD=/fast/disk/smlmicro-build

BUILD ?= $(abspath $(CURDIR)/../microml-build)
RUBY ?= ruby
# dune and the OCaml libraries come from the opam switch: run eval $(opam env)
# first, or pass DUNE='opam exec -- dune'.
DUNE ?= dune
CMAKE ?= cmake
CTEST ?= ctest
CBMC ?= cbmc

# Suites that make gate runs: every suite that exists so far.
GATE = check-comments check-ascii check-region-authority check-jlink-starts spec check-gen check-runner check-bench check-compiler check-runtime check-isa-search check-avoidable-work check-cbmc \
	check-end-to-end check-differential check-bench-programs check-smlnj check-smlnj-status \
	check-qemu check-rp2040 check-nrf54l15 check-cortex-m4f check-alif-hp

# A gate host whose platform has no SML/NJ release at the minimum version sets
# SMLNJ_NOT_RUN to the reason on make's command line: check-smlnj then compares nothing and
# prints "check-smlnj: not run:" and the reason, and make gate's summary
# repeats it.  Unset, empty, blank or only in the environment, where a
# leftover value would go unnoticed, check-smlnj runs, and a missing or
# unqualified SML/NJ fails it.
SMLNJ_DECLARED := $(if $(filter command line,$(origin SMLNJ_NOT_RUN)),$(strip $(SMLNJ_NOT_RUN)))
export SMLNJ_NOT_RUN

# The runtime's host builds, one CMake build directory each.
RUNTIME_BUILDS = plain sanitize tsan
RUNTIME_FLAGS_plain = -DCMAKE_BUILD_TYPE=RelWithDebInfo
RUNTIME_FLAGS_sanitize = -DCMAKE_BUILD_TYPE=Debug -DSMLM_SANITIZE=ON
# The POSIX port's suite alone, under ThreadSanitizer.
RUNTIME_FLAGS_tsan = -DCMAKE_BUILD_TYPE=Debug -DSMLM_TSAN=ON
# The 32-bit host build: size_t, pointers and long as wide as
# on the 32-bit device, and floats computed with SSE2 under the x87 seeded
# faults (runtime/CMakeLists.txt).  On x86-64 Linux and FreeBSD, whose
# toolchains link -m32 programs; macOS runs no 32-bit program.
ifneq ($(filter x86_64 amd64,$(shell uname -m)),)
ifneq ($(shell uname -s),Darwin)
RUNTIME_BUILDS += host32
RUNTIME_FLAGS_host32 = -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_C_FLAGS=-m32
endif
endif

.DELETE_ON_ERROR:
# The cases of the Zephyr port's test firmware.
ZEPHYR_CASES = app fault stack loop_store data_run clock wake post tick float \
	$(ZEPHYR_SCRIPTS:%=script_%) seed_registers seed_helper \
	seed_unprotected_loop_store seed_unprotected_data_run \
	seed_thread seed_priority seed_idle seed_window seed_alarm seed_post \
	$(ZEPHYR_DEVICES)
ZEPHYR_PINS = pins radio_pins pins_change_untold pins_reset_keeps pins_unrung
ZEPHYR_LIGHTS = lights radio_lights lights_exchanged lights_level_short lights_period_at_once
ZEPHYR_ANALOG = analog radio_analog seed_input
ZEPHYR_DEVICES = $(ZEPHYR_LIGHTS) $(ZEPHYR_PINS) $(ZEPHYR_ANALOG)
ZEPHYR_CASES += $(addprefix radio_,app fault clock wake post tick float \
	$(filter-out script_seed_changed,$(ZEPHYR_SCRIPTS:%=script_%)) \
	stop masked seed_lock seed_hold seed_settings)
ZEPHYR_SCRIPTS = $(basename $(notdir $(wildcard runtime/ports/scripted/schedules/*.sched))) seed_changed
empty =
space = $(empty) $(empty)

.PHONY: help check kinds-c spec spec-deep check-gen check-runner check-bench check-isa-search check-avoidable-work avoidable-work avoidable-work-tools check-bench-programs stage-smlmc gate soak board \
	check-compiler check-runtime $(RUNTIME_BUILDS:%=check-runtime-%) \
	check-end-to-end check-differential check-smlnj check-smlnj-status \
	check-cbmc check-qemu check-rp2040 build-rp2040 firmware configure-nrf54l15 check-nrf54l15 configure-cortex-m4f check-cortex-m4f check-alif-hp \
	check-comments \
	check-ascii check-region-authority check-jlink-starts fetch fetch-zephyr zephyr-app zephyr-nrf54l15 board-zephyr-nrf54l15 zephyr-qemu zephyr-dongle zephyr-m4f-archives $(ZEPHYR_QEMU_CASES:%=zephyr-qemu-%) zephyr-nrf54l15-archives $(ZEPHYR_CASES:%=zephyr-nrf54l15-%) zephyr-nrf54l15-refused zephyr-nrf54l15-unnamed zephyr-nrf54l15-programs \
	board-nrf54l15 board-alif-hp board-rp2040 board-host-smlm \
	app-images image-tools runtime-profile alif-hp-programs measure-alif-hp \
	nrf54l15-programs measure-nrf54l15 rp2040-programs measure-rp2040

help:
	@echo 'make check C=<component>  unit tests of one component'
	@echo '                           (runtime: plain and sanitizer builds,'
	@echo '                           and a 32-bit one on x86-64 Linux and'
	@echo '                           FreeBSD),'
	@echo '                           spec/<name> for one specification,'
	@echo '                           tla/<filter> for matching models,'
	@echo '                           gen for the table generator,'
	@echo '                           bench for the benchmark harness readers,'
	@echo '                           isa-search for the pattern search,'
	@echo '                           avoidable-work for the trace of steps that'
	@echo '                           need not run,'
	@echo '                           bench-programs for the result of every'
	@echo '                           benchmark program,'
	@echo '                           end-to-end for smlmc build with smlm-verify,'
	@echo '                           differential for compiled programs against'
	@echo '                           the evaluator, DIFFERENTIAL_WORKERS='
	@echo '                           processes at a time, smlnj for the Basis against'
	@echo '                           SML/NJ, which needs sml in PATH or SML=,'
	@echo '                           cbmc for the bounded checks of the runtime,'
	@echo '                           which need cbmc in PATH or CBMC=,'
	@echo '                           qemu for the AN547 firmware under QEMU,'
	@echo '                           which needs ARM_TOOLCHAIN=, the root of'
	@echo '                           Arm Toolchain for Embedded,'
	@echo '                           rp2040 for the runtime built for the'
	@echo '                           Cortex-M0+ and its link check, and the'
	@echo '                           stage 2, which need ARM_TOOLCHAIN= too'
	@echo '                           and pico-sdk from make fetch,'
	@echo '                           cortex-m4f for the runtime built for a'
	@echo '                           Cortex-M4 with its FPU, as the nRF52840'
	@echo '                           has (needs what check C=qemu does);'
	@echo '                           nrf54l15 for the runtime built for the'
	@echo '                           Cortex-M33 and its link check, and the'
	@echo '                           port firmware built and link-checked,'
	@echo '                           which need ARM_TOOLCHAIN= too and nrfx'
	@echo '                           and CMSIS-Core from make fetch,'
	@echo '                           alif-hp for the runtime built for the'
	@echo '                           Cortex-M55-HP of the Alif DevKit and its'
	@echo '                           link check, the park image and the'
	@echo '                           skeleton firmware built, and the build'
	@echo '                           checks with their seeds, which need'
	@echo '                           ARM_TOOLCHAIN= too and CMSIS-Core from'
	@echo '                           make fetch)'
	@echo 'make firmware              the files to drag onto a KB2040 and a'
	@echo '                           Raspberry Pi Pico, in $$(BUILD)/firmware'
	@echo '                           (needs what check C=rp2040 does, and'
	@echo '                           picotool: PICOTOOL= names it)'
	@echo 'make fetch                 download the pinned external inputs and'
	@echo '                           check their hashes (the one step that'
	@echo '                           uses the network)'
	@echo 'make spec                  every specification and model'
	@echo 'make spec-deep             the extended explorations'
	@echo 'make gate                  every suite, once before each commit'
	@echo '                           (SMLNJ_NOT_RUN= the reason, on a host'
	@echo '                           with no SML/NJ at the floor: smlnj is'
	@echo '                           reported not run)'
	@echo 'make soak                  long random and fuzz runs (CC= a clang'
	@echo '                           with libFuzzer; SOAK_TIME= seconds,'
	@echo '                           SOAK_SEEDS= count, SOAK_SEED= seed)'
	@echo 'make fetch-zephyr          download the pinned inputs of the Zephyr'
	@echo '                           builds (about 2 GB unpacked), which nothing else needs'
	@echo 'make zephyr-app            build one Zephyr application from them'
	@echo '                           (ZEPHYR_APP=, ZEPHYR_BOARD=)'
	@echo 'make zephyr-nrf54l15       the Zephyr port'"'"'s test firmware for the'
	@echo '                           nRF54L15 (ARM_TOOLCHAIN= too)'
	@echo 'make zephyr-qemu           its cases on a Cortex-M4 under QEMU'
	@echo 'make zephyr-dongle         the nRF52840 Dongle'"'"'s firmware, a .hex'
	@echo '                           for each program, to load over its USB'
	@echo 'make board-zephyr-nrf54l15 its cases on the board (NRF54L15_CONFIG=)'
	@echo 'make board                 the board cases on the boards configured'
	@echo '                           (NRF54L15_CONFIG=, ALIF_HP_CONFIG=,'
	@echo '                           RP2040_CONFIG= their files; ARM_TOOLCHAIN= as check-nrf54l15)'
	@echo 'Build output: $(BUILD) (set BUILD= to move it)'

check:
	@test -n '$(C)' || { echo 'make check: name a component with C=' >&2; exit 2; }
	@$(MAKE) --no-print-directory 'check-$(C)'

# Specifications and models.  Each specification is spec/<name>/ with its
# test file test_<name>.rb; the TLA+ runner checks every model in spec/tla/.
SPECS = $(patsubst spec/%/,%,$(sort $(dir $(wildcard spec/*/test_*.rb))))

spec: $(addprefix check-spec/,$(SPECS)) check-tla
	tools/track

# The opt-in cases that are too slow for every change.  Milestone evidence,
# so every model is checked by this run, none carried over from the cache.
spec-deep:
	SPEC_DEEP=1 TLA_NO_CACHE=1 $(MAKE) --no-print-directory spec

check-spec/%:
	$(RUBY) -I tools/strata/lib spec/$*/test_$*.rb

# The scheduler model's exported traces are build outputs, for the engine's
# tests (spec/tla/README.md, "Exported traces").
TLA_TRACES = $(BUILD)/tla-traces
# Its cache of met expectations is a build output too, exported so that the
# runtime builds' trace export (runtime/test/CMakeLists.txt) reads the same
# one: a trace row checked once is not checked again by every build.
export TLA_CACHE_DIR ?= $(abspath $(BUILD))/tla-cache

check-tla:
	TLA_TRACE_DIR='$(TLA_TRACES)' TLA_LOG_DIR='$(BUILD)/tla-logs' \
	    RUBY='$(RUBY)' spec/tla/run.sh

check-tla/%:
	TLA_TRACE_DIR='$(TLA_TRACES)' TLA_LOG_DIR='$(BUILD)/tla-logs' \
	    RUBY='$(RUBY)' spec/tla/run.sh '$*'

# The table generator, tools/gen/gen.rb.  Each build runs it into its own
# build tree (runtime/CMakeLists.txt, compiler/lib/tables/dune); its tests
# compile and run what it renders.
check-gen:
	mkdir -p '$(BUILD)/tmp'
	TMPDIR='$(BUILD)/tmp' $(RUBY) -I tools/strata/lib tools/gen/test_gen.rb

# The board runners' host side: the run reader and writers
# (tools/board/run_format.rb, from spec/run), their funnel for target output,
# each runner's cases with its debugger and the board stood in for, the
# replay of each reader's fuzz findings, and the board suite's own checks.
check-runner:
	$(RUBY) tools/board/test_run_format.rb
	$(RUBY) tools/zephyr/test_build.rb
	$(RUBY) tools/zephyr/test_hex_range.rb
	$(RUBY) tools/board/test_measurements.rb
	$(RUBY) tools/board/test_program_figures.rb
	$(RUBY) tools/board/test_programs.rb
	$(RUBY) tools/board/test_nrf54l15.rb
	$(RUBY) tools/board/test_nrf54l15_suite.rb
	$(RUBY) tools/board/test_rp2040.rb
	$(RUBY) tools/board/test_rp2040_suite.rb
	$(RUBY) tools/board/test_rp2040_ready_suite.rb
	$(RUBY) tools/board/test_firmware_file.rb
	$(RUBY) tools/board/test_alif_hp.rb
	$(RUBY) tools/board/test_alif_hp_setup_check.rb
	$(RUBY) tools/board/test_alif_hp_suite.rb

# The host benchmark harness (bench/run.rb): its readers of counter-tool
# and benchmark output.
check-bench:
	$(RUBY) bench/test_run.rb

# The search for instruction patterns (tools/isa-search): its tests, one of
# them over what the bench counter lists of a program whose starts are known.
check-isa-search: kinds-c
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/plain' -G Ninja \
	    -DSMLM_HOST_TESTS=ON '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)' $(RUNTIME_FLAGS_plain)
	$(CMAKE) --build '$(BUILD)/runtime/plain' \
	    --target bench_counter bench_counter_seed_operand \
	    bench_runner_images
	RUNTIME_TESTS='$(abspath $(BUILD))/runtime/plain/test' $(RUBY) tools/isa-search/test_isa_search.rb

# What tools/avoidable-work runs: the build of a program with the place of each
# instruction, and the bench tracer.
avoidable-work-tools: kinds-c
	mkdir -p '$(abspath $(BUILD))'
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' \
	  compiler/test/avoidable_work/traced_build.exe
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/plain' -G Ninja \
	    -DSMLM_HOST_TESTS=ON '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)' $(RUNTIME_FLAGS_plain)
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target bench_tracer

# The report itself, written to OUT; BEFORE names the directory of an earlier
# one to compare it with.
avoidable-work: avoidable-work-tools
	$(RUBY) tools/avoidable-work/avoidable_work.rb '$(BUILD)' \
	    '$(or $(OUT),$(error name the directory of the report: OUT=DIR))' \
	    $(if $(BEFORE),--before '$(BEFORE)')

# The tests of the tracer and the report: small programs whose steps in each
# class are counted by hand, and one with a pass of the compiler off.
check-avoidable-work: avoidable-work-tools
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target bench_tracer_tests
	BUILD='$(abspath $(BUILD))' $(RUBY) tools/avoidable-work/test_avoidable_work.rb

# The result of every benchmark program, both groups, at its smallest count:
# the evaluator's, the compiled image's and the C version's (bench/check.rb).
# It reports no time.
check-bench-programs: stage-smlmc
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' compiler/test/evaluate.exe
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target bench_runner_goto
	$(RUBY) bench/check.rb '$(abspath $(BUILD))' '$(CC)'

# Comments cite no design document, plan item or docs/ path: the check's
# own seeded-fault test, then the check over the tree.
check-comments:
	$(RUBY) tools/check/test_comment_references.rb
	$(RUBY) tools/check/comment_references.rb .

# Sources we wrote hold no byte above 0x7f: the check's own seeded-fault
# test, then the check over the tree.
check-ascii:
	$(RUBY) tools/check/test_ascii_sources.rb
	$(RUBY) tools/check/ascii_sources.rb .

# SEGGER's J-Link software, which can reset a board by itself, is started
# at one place: the check's own seeded-fault test, then the check over the
# tree.
check-jlink-starts:
	$(RUBY) tools/check/test_jlink_starts.rb
	$(RUBY) tools/check/jlink_starts.rb .

# Only the driver makes the program's supply of names, whose authority makes
# every region operand, and only the copy of a region block makes a region
# without it: the check's own seeded-fault test, then the check over the tree.
check-region-authority:
	$(RUBY) tools/check/test_region_authority.rb
	$(RUBY) tools/check/region_authority.rb .

# The compiler (compiler/, in the dune project at the repository root, which
# also reads spec/ and tools/ to generate its tables): builds everything and
# runs its tests, with the build under $(BUILD)/compiler.
check-compiler:
	mkdir -p '$(abspath $(BUILD))'
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' @default @runtest

# The C of the kinds of device, which smlmc kinds writes and every build of the
# runtime with a board's table compiles.  A file that did not change keeps its
# time, so nothing is compiled again for it.
KINDS_C = $(abspath $(BUILD))/kinds-c

kinds-c:
	mkdir -p '$(KINDS_C)' '$(KINDS_C).new'
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' compiler/bin/smlmc.exe
	'$(abspath $(BUILD))/compiler/default/compiler/bin/smlmc.exe' kinds \
	    '$(KINDS_C).new'
	$(CMAKE) -E copy_if_different '$(KINDS_C).new/smlm_kinds.c' \
	    '$(KINDS_C).new/smlm_kinds.h' '$(KINDS_C).new/'smlm_kind_*.h \
	    '$(KINDS_C).new/smlm_kinds_fake.c' '$(KINDS_C).new/smlm_kinds_fake.h' \
	    '$(KINDS_C)'

# smlmc, smlm and the plain build's smlm-verify staged side by side in
# $(BUILD)/bin, as a release lays them out: smlmc build looks for the verifier
# there, and smlm run for smlmc.
stage-smlmc: kinds-c
	mkdir -p '$(abspath $(BUILD))/bin'
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' compiler/bin/smlmc.exe
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/plain' -G Ninja \
	    -DSMLM_HOST_TESTS=ON '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)' $(RUNTIME_FLAGS_plain)
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target smlm-verify smlm
	cp -f '$(abspath $(BUILD))/compiler/default/compiler/bin/smlmc.exe' \
	    '$(abspath $(BUILD))/bin/smlmc'
	cp -f '$(BUILD)/runtime/plain/smlm-verify' '$(abspath $(BUILD))/bin/smlm-verify'
	cp -f '$(BUILD)/runtime/plain/smlm' '$(abspath $(BUILD))/bin/smlm'

# The compiler and the runtime together, staged: each program of
# compiler/test/end_to_end/ built twice to the same bytes, which smlm-verify
# admits, and refuses once root_map_fault.exe has swapped two entries of its
# root-map table; then the image of each program of
# compiler/test/layout_facts/ with its shape section, which smlm-verify
# admits, and with a fault seeded in it, which it refuses
# (compiler/test/layout_facts/admitted.rb).
# Then the C that smlmc kinds writes, compiled and linked with the runtime
# (compiler/test/end_to_end/kinds.rb).
# Then the programs of compiler/test/end_to_end/apps.rb, built with their
# manifests and run through smlm_load, compared with the private runner.
# Then smlm run on projects, and smlm new, whose program is built and run.
check-end-to-end: stage-smlmc
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' \
	  compiler/test/end_to_end/root_map_fault.exe \
	  compiler/test/kind_samples.exe compiler/test/layout_facts/shape_image.exe
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target \
	    smlmicro smlm smlm_no_boards engine_runner engine_runner_collects \
	    app_runner_switch bench_runner_switch
	mkdir -p '$(BUILD)/bin-no-boards'
	cp -f '$(BUILD)/bin/smlmc' '$(BUILD)/bin/smlm-verify' \
	    '$(BUILD)/bin-no-boards'
	cp -f '$(BUILD)/runtime/plain/smlm_no_boards' \
	    '$(BUILD)/bin-no-boards/smlm'
	$(RUBY) compiler/test/end_to_end/run.rb '$(abspath $(BUILD))/bin/smlmc' \
	    '$(abspath $(BUILD))/bin/smlm-verify' \
	    '$(abspath $(BUILD))/compiler/default/compiler/test/end_to_end/root_map_fault.exe' \
	    compiler/test/end_to_end '$(abspath $(BUILD))/end-to-end'
	$(RUBY) compiler/test/end_to_end/board_run.rb '$(abspath $(BUILD))/bin-no-boards' \
	    '$(abspath $(BUILD))/board-run'
	$(RUBY) compiler/test/end_to_end/fault_lines.rb '$(abspath $(BUILD))/bin' \
	    '$(abspath $(BUILD))/fault-lines'
	$(RUBY) compiler/test/end_to_end/new_project.rb '$(abspath $(BUILD))/bin-no-boards' \
	    '$(abspath $(BUILD))/runtime/plain/test/app_runner_switch' \
	    '$(abspath $(BUILD))/new-project'
	$(RUBY) compiler/test/layout_facts/admitted.rb \
	    '$(abspath $(BUILD))/compiler/default/compiler/test/layout_facts/shape_image.exe' \
	    '$(abspath $(BUILD))/bin/smlm-verify' compiler/test/layout_facts \
	    '$(abspath $(BUILD))/shape-images'
	$(RUBY) compiler/test/end_to_end/kinds.rb '$(abspath $(BUILD))/bin/smlmc' \
	    '$(BUILD)/runtime/plain' \
	    '$(abspath $(BUILD))/compiler/default/compiler/test/kind_samples.exe' \
	    '$(abspath $(BUILD))/kinds' 40 1
	$(RUBY) compiler/test/end_to_end/apps.rb '$(abspath $(BUILD))/bin/smlmc' \
	    '$(BUILD)/runtime/plain' bench '$(abspath $(BUILD))/apps'

# The differential test: the generator's programs on the
# evaluator and, compiled, on the differential test runner of the plain
# runtime build (runtime/test/differential_runner.c), which is run where
# the build leaves it and never staged in $(BUILD)/bin; the results
# compared (compiler/test/differential.ml).  The float vectors of spec/isa
# run there as programs too, and on a runner whose float
# steps keep a NaN's pattern, which they must catch; forged views run on a
# runner whose window load tests only where a window starts, which they
# must catch too.  Then the apps of several processes that send each other
# messages (compiler/test/app_differential.ml), compared under the schedule
# that the app runners (runtime/test/app_runner.c) took; the programs of
# docs/language/waiting.md are among them.
# The comparison runs in jobs, one worker process each, as many at a time as
# DIFFERENTIAL_WORKERS says: unset, a quarter of the host's cores and at most
# eight, since a gate runs other checks beside it.
check-differential: kinds-c
	mkdir -p '$(abspath $(BUILD))/differential'
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' compiler/test/differential.exe \
	  compiler/test/app_differential.exe compiler/test/bit_vectors.txt
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/plain' -G Ninja \
	    -DSMLM_HOST_TESTS=ON '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)' $(RUNTIME_FLAGS_plain)
	$(CMAKE) --build '$(BUILD)/runtime/plain' \
	    --target differential_runner differential_runner_seeded \
	    differential_runner_seeded_nan differential_runner_seeded_start_only \
	    app_runners
	'$(abspath $(BUILD))/compiler/default/compiler/test/app_differential.exe' \
	    '$(abspath $(BUILD))/runtime/plain/test' runtime/test/apps runtime/test/device_apps \
	    docs/language/waiting.md \
	    '$(abspath $(BUILD))/differential'
	'$(abspath $(BUILD))/compiler/default/compiler/test/differential.exe' \
	    $(if $(DIFFERENTIAL_WORKERS),--workers '$(DIFFERENTIAL_WORKERS)') \
	    '$(abspath $(BUILD))/runtime/plain/test/differential_runner' \
	    '$(abspath $(BUILD))/runtime/plain/test/differential_runner_seeded' \
	    '$(abspath $(BUILD))/runtime/plain/test/differential_runner_seeded_nan' \
	    '$(abspath $(BUILD))/runtime/plain/test/differential_runner_seeded_start_only' \
	    spec/isa/float_vectors.txt compiler/test/float_reference/math.txt \
	    compiler/test/float_reference/shortest.txt \
	    '$(abspath $(BUILD))/compiler/default/compiler/test/bit_vectors.txt' \
	    spec/bytes/telemetry.txt '$(abspath $(BUILD))/differential'

# The Basis against SML/NJ's, level 1: every
# paired binding on generated inputs, and the seeded faults
# (compiler/test/smlnj_level1.ml).  SML/NJ is sml in PATH or $(SML); a
# missing SML/NJ fails the target, never passes it, unless SMLNJ_NOT_RUN
# declares the host has none.  The executable runs outside dune, so a
# result dune memoized never stands for a run.
check-smlnj:
ifneq ($(SMLNJ_DECLARED),)
	@printf 'check-smlnj: not run: %s\n' "$$SMLNJ_NOT_RUN"
else
	mkdir -p '$(abspath $(BUILD))'
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' compiler/test/smlnj_level1.exe
	'$(abspath $(BUILD))/compiler/default/compiler/test/smlnj_level1.exe' \
	  compiler/test/smlnj
endif

# Both statuses of check-smlnj without a comparison, and the gate's summary
# of each (compiler/test/smlnj_not_run.rb).
check-smlnj-status:
	$(RUBY) compiler/test/smlnj_not_run.rb '$(MAKE)'

# The gate's verdict is make's exit status.  A suite declared not run is
# named last, with its reason, so a passing gate never hides it.
gate: $(GATE)
ifneq ($(SMLNJ_DECLARED),)
	@printf 'make gate: not run: check-smlnj: %s\n' "$$SMLNJ_NOT_RUN"
endif

check-runtime: $(RUNTIME_BUILDS:%=check-runtime-%)

$(RUNTIME_BUILDS:%=check-runtime-%): check-runtime-%: kinds-c
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/$*' -G Ninja \
	    -DSMLM_HOST_TESTS=ON '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)' $(RUNTIME_FLAGS_$*)
	$(CMAKE) --build '$(BUILD)/runtime/$*'
	$(CTEST) --test-dir '$(BUILD)/runtime/$*' --output-on-failure \
	    --no-tests=error --timeout 120

# The bounded checks of the runtime's pure arithmetic with CBMC (plan
# M2.9): each harness of runtime/test/cbmc/ verified, and each seeded fault
# caught (runtime/test/cbmc/run.rb).  CBMC is cbmc in PATH or $(CBMC).
check-cbmc:
	CBMC='$(CBMC)' $(RUBY) runtime/test/cbmc/run.rb '$(BUILD)/cbmc'

# The programs of the ports' shared app test (runtime/ports/arm-m/test_app.c),
# each built from its source and manifest and run on this host; and beside them
# the images of the blink test (test_blink.c), which then runs here with them on
# a pin of the host's.
APP_IMAGES = $(abspath $(BUILD))/app-images/app_images.c
# The programs that the ready-made firmware of a board is tested with; numbers, words,
# nine and event state no size, for the test of the default memory too.
READY_PROGRAMS = lamp spin fault crowd rainbow racing numbers words nine event button
READY_APPS = runtime/test/device_apps/ready

app-images: image-tools
	$(RUBY) runtime/ports/arm-m/app_images.rb \
	    --smlmc '$(abspath $(BUILD))/bin/smlmc' \
	    --runner '$(abspath $(BUILD))/runtime/plain/test/engine_runner' \
	    --out '$(dir $(APP_IMAGES))'
	$(RUBY) runtime/ports/arm-m/blink_asked.rb \
	    --smlmc '$(abspath $(BUILD))/bin/smlmc' \
	    --writer '$(abspath $(BUILD))/runtime/plain/test/blink_images' \
	    --out '$(dir $(APP_IMAGES))'
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target test_blink_asked
	'$(BUILD)/runtime/plain/test/test_blink_asked'
	set -e; for program in $(READY_PROGRAMS); do \
	    '$(abspath $(BUILD))/bin/smlmc' build "$(READY_APPS)/$$program.toml" \
	    "$(READY_APPS)/$$program.sml" '$(dir $(APP_IMAGES))'"$$program.img"; done
	set -e; for program in tick_every1 tick_every20; do \
	    '$(abspath $(BUILD))/bin/smlmc' build "runtime/test/device_apps/ticks/$$program.toml" \
	    runtime/test/device_apps/ticks/tick.sml '$(dir $(APP_IMAGES))'"$$program.img"; done
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/led1/fade.toml \
	    runtime/test/device_apps/fade.sml '$(dir $(APP_IMAGES))led1_fade.img'
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/led1/blink.toml \
	    runtime/test/device_apps/led1/blink.sml '$(dir $(APP_IMAGES))led1_blink.img'
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/dongle/blink.toml \
	    examples/blink/blink.sml '$(dir $(APP_IMAGES))dongle_blink.img'
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/dongle/nothing.toml \
	    runtime/test/device_apps/dongle/nothing.sml '$(dir $(APP_IMAGES))dongle_nothing.img'
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/dongle/colors.toml \
	    runtime/test/device_apps/dongle/colors.sml '$(dir $(APP_IMAGES))dongle_colors.img'
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target zephyr_dongle
	'$(BUILD)/runtime/plain/zephyr_dongle' '$(dir $(APP_IMAGES))dongle_blink.img' \
	    '$(dir $(APP_IMAGES))dongle_nothing.img' '$(dir $(APP_IMAGES))dongle_colors.img' \
	    '$(DONGLE_ARENA)'
	set -e; for board in alif-hp nrf54l15; do \
	    mkdir -p '$(dir $(APP_IMAGES))'"$$board"; \
	    '$(abspath $(BUILD))/bin/smlmc' build "runtime/test/device_apps/$$board/button.toml" \
	    $(READY_APPS)/button.sml '$(dir $(APP_IMAGES))'"$$board/button.img"; done
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/pdk/button.toml \
	    $(READY_APPS)/button.sml '$(dir $(APP_IMAGES))pdk_button.img'
	'$(abspath $(BUILD))/bin/smlmc' build runtime/test/device_apps/pdk/knob.toml \
	    runtime/test/device_apps/knob.sml '$(dir $(APP_IMAGES))pdk_knob.img'
	set -e; for program in busy_alone busy_turns; do \
	    '$(abspath $(BUILD))/bin/smlmc' build "runtime/test/device_apps/busy/$$program.toml" \
	    runtime/test/device_apps/busy/busy.sml '$(dir $(APP_IMAGES))'"$$program.img"; done

# The AN547 port (runtime/ports/an547): the runtime and the port built for the
# Cortex-M55 by CC, linked by lld with the run-time library of Arm Toolchain
# for Embedded at ARM_TOOLCHAIN, each firmware run
# under QEMU, and the link check on the archive as built for the core.  The
# scripted mode's tests compare each trace with smlm's of the same schedule,
# so smlm is built for this host first, in a build directory of its own.
ARM_TOOLCHAIN ?=
ARM_MULTILIB = lib/clang-runtimes/arm-none-eabi/armv8.1m.main_hard_fpdp_nomve_unaligned

check-qemu: kinds-c app-images
	@test -n '$(ARM_TOOLCHAIN)' || { echo 'make check-qemu: set ARM_TOOLCHAIN to the root of Arm Toolchain for Embedded' >&2; exit 2; }
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/an547-host' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	$(CMAKE) --build '$(BUILD)/runtime/an547-host' --target smlm
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/an547' -G Ninja \
	    '-DSMLM_HOST_SMLM=$(abspath $(BUILD))/runtime/an547-host/smlm' \
	    '-DSMLM_APP_IMAGES=$(APP_IMAGES)' \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_PORT=an547 \
	    '-DCMAKE_TOOLCHAIN_FILE=$(abspath runtime/ports/an547/toolchain.cmake)' \
	    '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB)' \
	    '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	$(CMAKE) --build '$(BUILD)/runtime/an547'
	$(CTEST) --test-dir '$(BUILD)/runtime/an547' --output-on-failure \
	    --no-tests=error --timeout 120

# The RP2040's build (runtime/ports/rp2040): the runtime archive built for
# the Cortex-M0+ by CC with toolchain.cmake, an Armv6-M core with no FPU
# and no exclusive access, and the link check on it, which admits the
# floating-point helpers of the multilib's run-time library that the port's
# list names, and only those the list marks qualified; the firmware that
# qualifies them, which applies each to the float vectors on QEMU's microbit
# machine, an Armv6-M core; and the stage 2, assembled from pico-sdk's source
# and given its checksum by the port's generator, compared with the block
# pico-sdk's own tool made; and the port's test firmware for the board, built
# and link-checked only (firmware_check.rb), never run here.  It takes the
# same ARM_TOOLCHAIN and QEMU as check-qemu, so the gate runs it wherever
# those are present, and pico-sdk and TinyUSB from make fetch.
ARM_MULTILIB_RP2040 = lib/clang-runtimes/arm-none-eabi/armv6m_soft_nofp_size

build-rp2040: kinds-c app-images runtime-profile
	@test -n '$(ARM_TOOLCHAIN)' || { echo 'the RP2040 build: set ARM_TOOLCHAIN to the root of Arm Toolchain for Embedded 23.1.0' >&2; exit 2; }
	@test -f '$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_RP2040)/lib/libclang_rt.builtins.a' || { echo 'the RP2040 build: $(ARM_TOOLCHAIN) has no multilib armv6m_soft_nofp_size' >&2; exit 2; }
	@test -d '$(PICO_SDK)' || { echo 'the RP2040 build: pico-sdk $(PICO_SDK_VERSION) has not been fetched into $(BUILD)/external: run make fetch BUILD=$(BUILD) first, the one step that uses the network' >&2; exit 2; }
	@test -d '$(TINYUSB)' || { echo 'the RP2040 build: TinyUSB $(TINYUSB_COMMIT) has not been fetched into $(BUILD)/external: run make fetch BUILD=$(BUILD) first, the one step that uses the network' >&2; exit 2; }
	$(RUBY) tools/fetch/test_fetch.rb
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/rp2040' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_PORT=rp2040 \
	    '-DCMAKE_TOOLCHAIN_FILE=$(abspath runtime/ports/rp2040/toolchain.cmake)' \
	    '-DSMLM_PICO_SDK=$(PICO_SDK)' '-DSMLM_TINYUSB=$(TINYUSB)' \
	    '-DSMLM_APP_IMAGES=$(APP_IMAGES)' \
	    '-DSMLM_PROFILE=$(PROFILE)' \
	    '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_RP2040)' \
	    '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	$(CMAKE) --build '$(BUILD)/runtime/rp2040'

check-rp2040: build-rp2040
	$(CTEST) --test-dir '$(BUILD)/runtime/rp2040' --output-on-failure \
	    --no-tests=error --timeout 120

# The files that a person drags onto a board in its loader to put SMLMicro on it,
# one for each board of the RP2040, in $(BUILD)/firmware, named by the release and
# the board: the ready-made firmware, which also clears the program that the board
# held.  PICOTOOL converts it, and the maker reads what came out.
PICOTOOL ?= picotool

firmware: build-rp2040
	$(RUBY) tools/board/firmware_file.rb --picotool '$(PICOTOOL)' \
	    --slot '$(BUILD)/runtime/rp2040/gen/c/smlm_slot.h' \
	    --out '$(BUILD)/firmware' \
	    '$(BUILD)/runtime/rp2040/ports/rp2040/rp2040_ready.elf' \
	    '$(BUILD)/runtime/rp2040/ports/rp2040/rp2040_ready_pico.elf'

# The nRF54L15's build (runtime/ports/nrf54l15): the runtime archive built
# for the Cortex-M33 by CC with toolchain.cmake, an Armv8-M Mainline core
# whose FPU computes f32 alone, under each of the three dispatch strategies,
# and the link check on each, which admits the double-precision helpers of
# the multilib's run-time library that the port's list names, and only those
# the list marks qualified; and the firmware that qualifies them, which
# applies each to the float vectors on QEMU's mps2-an505 machine, a
# Cortex-M33 with the same FPU; and the port's firmware for the board,
# compiled with nrfx's device headers and SystemInit and CMSIS-Core's
# headers from make fetch, built and link-checked only, never run here,
# with the link check's seed.  It takes the same ARM_TOOLCHAIN and QEMU as
# check-qemu, so the gate runs it wherever those are present.
ARM_MULTILIB_NRF54L15 = lib/clang-runtimes/arm-none-eabi/armv8m.main_hard_fp_unaligned_size

configure-nrf54l15: kinds-c app-images runtime-profile
	@test -n '$(ARM_TOOLCHAIN)' || { echo 'the nRF54L15 build: set ARM_TOOLCHAIN to the root of Arm Toolchain for Embedded 23.1.0' >&2; exit 2; }
	@test -f '$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_NRF54L15)/lib/libclang_rt.builtins.a' || { echo 'the nRF54L15 build: $(ARM_TOOLCHAIN) has no multilib armv8m.main_hard_fp_unaligned_size' >&2; exit 2; }
	@test -d '$(NRFX)' -a -d '$(CMSIS)' || { echo 'the nRF54L15 build: nrfx $(NRFX_VERSION) and CMSIS-Core $(CMSIS_VERSION) have not been fetched into $(BUILD)/external: run make fetch BUILD=$(BUILD) first, the one step that uses the network' >&2; exit 2; }
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/nrf54l15' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_PORT=nrf54l15 \
	    '-DCMAKE_TOOLCHAIN_FILE=$(abspath runtime/ports/nrf54l15/toolchain.cmake)' \
	    '-DSMLM_APP_IMAGES=$(APP_IMAGES)' \
	    '-DSMLM_PROFILE=$(PROFILE)' \
	    '-DSMLM_NRFX=$(NRFX)' '-DSMLM_CMSIS=$(CMSIS)' \
	    '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_NRF54L15)' \
	    '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'

check-nrf54l15: configure-nrf54l15
	$(CMAKE) --build '$(BUILD)/runtime/nrf54l15'
	$(CTEST) --test-dir '$(BUILD)/runtime/nrf54l15' --output-on-failure \
	    --no-tests=error --timeout 120

# The build for a Cortex-M4 with its FPU (runtime/ports/cortex-m4f): the runtime
# archive under each dispatch strategy with the link check and the steps' code,
# and the floating-point helpers qualified under QEMU. It takes the same
# ARM_TOOLCHAIN and QEMU as check-qemu.
ARM_MULTILIB_CORTEX_M4F = lib/clang-runtimes/arm-none-eabi/armv7m_hard_fpv4_sp_d16_unaligned_size

configure-cortex-m4f: kinds-c app-images runtime-profile
	@test -f '$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_CORTEX_M4F)/lib/libclang_rt.builtins.a' || { echo 'the Cortex-M4 build: set ARM_TOOLCHAIN to the root of Arm Toolchain for Embedded 23.1.0, which has the multilib armv7m_hard_fpv4_sp_d16_unaligned_size' >&2; exit 2; }
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/cortex-m4f' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_PORT=cortex-m4f \
	    '-DCMAKE_TOOLCHAIN_FILE=$(abspath runtime/ports/cortex-m4f/toolchain.cmake)' \
	    '-DSMLM_APP_IMAGES=$(APP_IMAGES)' '-DSMLM_PROFILE=$(PROFILE)' \
	    '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_CORTEX_M4F)' \
	    '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'

check-cortex-m4f: configure-cortex-m4f
	$(CMAKE) --build '$(BUILD)/runtime/cortex-m4f'
	$(CTEST) --test-dir '$(BUILD)/runtime/cortex-m4f' --output-on-failure \
	    --no-tests=error --timeout 120

# The Alif DevKit's HP core build (runtime/ports/alif-hp): the runtime
# archive built for the Cortex-M55-HP by CC with toolchain.cmake, its
# scalar FPU of both precisions and no MVE instruction, under each of the
# three dispatch strategies, and the link check on each; the park image
# and the skeleton firmware, compiled with CMSIS-Core's headers from make
# fetch and linked into ITCM and DTCM, built only, never run here; and the
# check that the build reads no header from outside its named inputs, with
# its seed.  It takes the same ARM_TOOLCHAIN as check-qemu, so the gate
# runs it wherever that is present.
check-alif-hp: kinds-c app-images runtime-profile
	@test -n '$(ARM_TOOLCHAIN)' || { echo 'make check-alif-hp: set ARM_TOOLCHAIN to the root of Arm Toolchain for Embedded 23.1.0' >&2; exit 2; }
	@test -f '$(ARM_TOOLCHAIN)/$(ARM_MULTILIB)/lib/libclang_rt.builtins.a' || { echo 'make check-alif-hp: $(ARM_TOOLCHAIN) has no multilib armv8.1m.main_hard_fpdp_nomve_unaligned' >&2; exit 2; }
	@test -d '$(CMSIS)' || { echo 'make check-alif-hp: CMSIS-Core $(CMSIS_VERSION) has not been fetched into $(BUILD)/external: run make fetch BUILD=$(BUILD) first, the one step that uses the network' >&2; exit 2; }
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/alif-hp' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_PORT=alif-hp \
	    '-DSMLM_APP_IMAGES=$(APP_IMAGES)' \
	    '-DSMLM_PROFILE=$(PROFILE)' \
	    '-DCMAKE_TOOLCHAIN_FILE=$(abspath runtime/ports/alif-hp/toolchain.cmake)' \
	    '-DSMLM_CMSIS=$(CMSIS)' \
	    '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB)' \
	    '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	$(CMAKE) --build '$(BUILD)/runtime/alif-hp'
	$(CTEST) --test-dir '$(BUILD)/runtime/alif-hp' --output-on-failure \
	    --no-tests=error --timeout 120

# The pinned external inputs, each downloaded by make fetch, the one step
# that uses the network, and checked against its SHA-256 before it is
# unpacked into $(BUILD)/external (tools/fetch/fetch.rb).  Each unpacks
# into a directory named after its hash, which the tool insists on, so a
# changed pin is fetched anew.  The tool's own test, with its seeded
# faults, runs before each fetch and in check-rp2040, which the gate runs.
PICO_SDK_VERSION = 2.3.1
PICO_SDK_SHA256 = 38d315b7091985134721cd3bb6a9656f0ef8462ec8dc7b62d5886bc7a9d275a2
PICO_SDK = $(abspath $(BUILD))/external/pico-sdk-$(PICO_SDK_SHA256)
TINYUSB_COMMIT = 86ad6e56c1700e85f1c5678607a762cfe3aa2f47
TINYUSB_SHA256 = 9f43fd2a745e2543a42ac79b99774c24155e6ef1e0d2ae3cb16ed4ffacf5c517
TINYUSB = $(abspath $(BUILD))/external/tinyusb-$(TINYUSB_SHA256)
NRFX_VERSION = 4.7.1
NRFX_SHA256 = 5e86e28e1e24385b2b4d6c87ddaa5a0dc4a9891eef33328386d239beb1628c0e
NRFX = $(abspath $(BUILD))/external/nrfx-$(NRFX_SHA256)
CMSIS_VERSION = 6.4.0
CMSIS_SHA256 = 3f8ccae0c7f8ec2e1db2b671ddd1f5d97f5b42558ca7b15fff337c43d813fa02
CMSIS = $(abspath $(BUILD))/external/cmsis-$(CMSIS_SHA256)

fetch:
	$(RUBY) tools/fetch/test_fetch.rb
	$(RUBY) tools/fetch/fetch.rb \
	    'https://github.com/raspberrypi/pico-sdk/archive/refs/tags/$(PICO_SDK_VERSION).tar.gz' \
	    '$(PICO_SDK_SHA256)' '$(PICO_SDK)'
	$(RUBY) tools/fetch/fetch.rb \
	    'https://codeload.github.com/hathach/tinyusb/tar.gz/$(TINYUSB_COMMIT)' \
	    '$(TINYUSB_SHA256)' '$(TINYUSB)'
	$(RUBY) tools/fetch/fetch.rb \
	    'https://github.com/NordicSemiconductor/nrfx/archive/refs/tags/v$(NRFX_VERSION).tar.gz' \
	    '$(NRFX_SHA256)' '$(NRFX)'
	$(RUBY) tools/fetch/fetch.rb \
	    'https://github.com/ARM-software/CMSIS_6/archive/refs/tags/v$(CMSIS_VERSION).tar.gz' \
	    '$(CMSIS_SHA256)' '$(CMSIS)'

# The pinned inputs of the Zephyr builds (tools/zephyr/inputs.rb), beside
# the others: a step of its own, since no other target needs them.
fetch-zephyr:
	$(RUBY) tools/zephyr/inputs.rb '$(abspath $(BUILD))/external'

# One Zephyr application, by default Zephyr's own greeting, built from
# those inputs into $(BUILD)/zephyr, offline (tools/zephyr/build.rb).
ZEPHYR_BOARD ?= nrf54l15dk/nrf54l15/cpuapp
ZEPHYR_APP ?= zephyr:samples/hello_world
ZEPHYR_BUILD = $(RUBY) tools/zephyr/build.rb --external '$(abspath $(BUILD))/external' \
	--board '$(ZEPHYR_BOARD)'

zephyr-app:
	$(ZEPHYR_BUILD) --app '$(ZEPHYR_APP)' \
	    --out '$(abspath $(BUILD))/zephyr/$(notdir $(ZEPHYR_APP))'

# The Zephyr port's test firmware for the nRF54L15 (runtime/ports/zephyr), one
# for each case, as $(BUILD)/zephyr/zephyr_<case>.elf for the board's runner:
# the archives of the bare-metal port's build, linked by Zephyr's.
zephyr-nrf54l15: $(ZEPHYR_CASES:%=zephyr-nrf54l15-%) zephyr-nrf54l15-refused \
    zephyr-nrf54l15-unnamed zephyr-nrf54l15-flash

zephyr-nrf54l15-archives: configure-nrf54l15
	$(CMAKE) --build '$(BUILD)/runtime/nrf54l15' --target smlmicro \
	    smlm_run_lines smlm_trace_readers $(ZEPHYR_CASES:%=smlm_zephyr_%) \
	    smlmicro_stack_ir

# The firmware of case $(1), named zephyr_$(2).
zephyr_firmware = $(ZEPHYR_BUILD) --app runtime/ports/zephyr/firmware \
	--module runtime/ports/zephyr --out '$(abspath $(BUILD))/zephyr/zephyr_$(2)' \
	-- '-DSMLMICRO_ARCHIVES=$(subst $(space),;,$(foreach archive,ports/nrf54l15/libsmlm_zephyr_$(1) libsmlm_run_lines libsmlm_trace_readers $(if $(filter $(ZEPHYR_DEVICES),$(1)),libsmlm_kinds) libsmlmicro,$(abspath $(BUILD))/runtime/nrf54l15/$(archive).a))'

$(ZEPHYR_CASES:%=zephyr-nrf54l15-%): zephyr-nrf54l15-%: zephyr-nrf54l15-archives
	$(call zephyr_firmware,$*,$*) $(ZEPHYR_SEED) $(ZEPHYR_ARENA) $(ZEPHYR_CONF)
	$(if $(filter app float lights pins analog radio_app radio_float radio_lights radio_pins radio_analog,$*),$(call zephyr_stack,$*))

# The firmware of the lights, of the pins and of the analog input has the drivers of the board's table
# beside the rest, and the radio's has Zephyr's Bluetooth.
ZEPHYR_CONFS = $(strip $(if $(filter $(ZEPHYR_DEVICES),$*),table.conf) \
    $(if $(filter radio_%,$*),radio.conf))
ZEPHYR_CONF = $(if $(ZEPHYR_CONFS),'-DEXTRA_CONF_FILE=$(subst $(space),;,$(ZEPHYR_CONFS))')

# What a case's firmware has in place of the port's.
ZEPHYR_SEED = $(patsubst seed_%,-DSMLM_SEED=%,$(filter seed_%,$*))
zephyr-nrf54l15-seed_unprotected_loop_store zephyr-nrf54l15-seed_unprotected_data_run: \
    ZEPHYR_SEED = -DSMLM_SEED=unprotected
zephyr-nrf54l15-radio_seed_lock: ZEPHYR_SEED = -DSMLM_SEED=lock
zephyr-nrf54l15-radio_seed_hold: ZEPHYR_SEED = -DSMLM_SEED=hold

zephyr-nrf54l15-radio_seed_settings: \
    ZEPHYR_CONF += -DEXTRA_DTC_OVERLAY_FILE=seed_settings.overlay

# The bound of the engine thread's stack in the firmware zephyr_$(1), beside
# it as zephyr_$(1).elf.stack; one above the stack's size fails.  The archive
# named is the library whose routines share code.
ZEPHYR_GCC = $(wildcard $(abspath $(BUILD))/external/arm-gnu-toolchain-*)
zephyr_stack = $(call thread_stack,$(BUILD)/zephyr/zephyr_$(1),cortex-m33,v8-m.main+fp/hard,nrf54l15,--targets runtime/ports/zephyr/stack_targets_uarte.txt)
# The same of the firmware $(1) for the core $(2), whose libgcc.a is in $(3),
# with the runtime of the build $(4), and what else the check is given.
thread_stack = $(RUBY) runtime/ports/zephyr/thread_stack.rb \
	--objdump '$(dir $(CC))llvm-objdump' --nm '$(dir $(CC))llvm-nm' \
	--mcpu $(2) --code text,.ramfunc \
	--archive '$(wildcard $(ZEPHYR_GCC)/lib/gcc/arm-none-eabi/*/thumb/$(3)/libgcc.a)' \
	--targets runtime/ports/arm-m/stack_targets.txt \
	--targets runtime/ports/zephyr/stack_targets.txt $(5) \
	--report '$(1).elf.stack' '$(1).elf' \
	$$(find '$(BUILD)/runtime/$(4)' -path '*/smlmicro_stack_ir.dir/*' -name '*.o*')

# The cycles of the tuning programs under Zephyr, without the radio and beside
# it, from the build of nrf54l15-programs: a firmware for the board's runner alone (tools/board/
# nrf54l15.rb), to hold beside nrf54l15_programs_goto of the same build.
zephyr-nrf54l15-programs: nrf54l15-programs
	$(CMAKE) --build '$(BUILD)/runtime/nrf54l15-programs' --target smlmicro \
	    smlm_run_lines smlm_trace_readers smlm_zephyr_programs \
	    smlm_zephyr_radio_programs
	$(subst /runtime/nrf54l15/,/runtime/nrf54l15-programs/,$(call zephyr_firmware,programs,programs)) \
	    -DCONFIG_SMLMICRO_ARENA_BYTES=4096
	$(subst /runtime/nrf54l15/,/runtime/nrf54l15-programs/,$(call zephyr_firmware,radio_programs,radio_programs)) \
	    -DCONFIG_SMLMICRO_ARENA_BYTES=4096 -DEXTRA_CONF_FILE=radio.conf \
	    -DEXTRA_DTC_OVERLAY_FILE=programs.overlay

# Most of an hour of sleeps beside the radio, with the board's workaround and
# without: firmwares for the board's runner alone, with its longest deadline.
zephyr-nrf54l15-hours: zephyr-nrf54l15-archives
	$(CMAKE) --build '$(BUILD)/runtime/nrf54l15' --target \
	    smlm_zephyr_radio_sleep smlm_zephyr_radio_seed_domain
	$(call zephyr_firmware,radio_sleep,radio_sleep) -DEXTRA_CONF_FILE=radio.conf
	$(call zephyr_firmware,radio_seed_domain,radio_seed_domain) \
	    -DEXTRA_CONF_FILE=radio.conf -DSMLM_SEED=domain

# Room for the largest of the shared test's compiled programs.
zephyr-nrf54l15-app zephyr-nrf54l15-radio_app: ZEPHYR_ARENA = -DCONFIG_SMLMICRO_ARENA_BYTES=131072

# The seed of the port's check of its options: with the stack's limit turned
# off the build fails and names the option.
zephyr-nrf54l15-refused: zephyr-nrf54l15-archives
	$(call zephyr_firmware,fault,refused) -DCONFIG_HW_STACK_PROTECTION=n 2>&1 | \
	    grep 'SMLMicro needs CONFIG_HW_STACK_PROTECTION,'

# The seeds of the three ranges of flash, none of which links: a firmware that
# goes on into the range of a loaded program, an image placed in the storage, and
# a loaded program's range declared over the storage.  The last is refused as one
# of many files compiled at once, so its line is looked for in the whole log.
zephyr-nrf54l15-flash: zephyr-nrf54l15-archives
	$(call zephyr_firmware,fault,reach) -DSMLM_SEED=reach 2>&1 | \
	    grep 'region .FLASH. overflowed'
	$(call zephyr_firmware,fault,storage) -DSMLM_SEED=storage 2>&1 | \
	    grep 'smlm_seed_storage. .*not within region .FLASH.'
	if $(call zephyr_firmware,fault,overlap) \
	    -DEXTRA_DTC_OVERLAY_FILE=seed_overlap.overlay > /dev/null 2>&1; then exit 1; fi; \
	    grep 'SMLMicro: a loaded program.*range shares flash with the storage' '$(BUILD)/zephyr/zephyr_overlap.log'

# The seed of the stack's bound: without the line that names a function of the
# port among its caller's targets, no bound is given.
zephyr-nrf54l15-unnamed: zephyr-nrf54l15-app
	sed 's/ port_now / gone /' runtime/ports/arm-m/stack_targets.txt \
	    > '$(BUILD)/zephyr/unnamed_targets.txt'
	$(subst zephyr_app.elf.stack,unnamed.stack,$(subst runtime/ports/arm-m/stack_targets.txt,'$(BUILD)/zephyr/unnamed_targets.txt',$(call zephyr_stack,app))) 2>&1 | \
	    grep 'undeclared_target: the address of port_now '

# The long runs, in the runtime's fuzzing build (SMLM_FUZZER, which needs CC
# set to a clang with libFuzzer): each fuzz target under libFuzzer
# for SOAK_TIME seconds, then test_schedules over SOAK_SEEDS seeds, both from
# SOAK_SEED, or a random seed when it is empty (runtime/test/soak.rb).  First
# the C of SOAK_KINDS random declarations of kinds, from SOAK_SEED or from 1,
# written and compiled.
SOAK_TIME ?= 600
SOAK_SEEDS ?= 100000
SOAK_SEED ?=
SOAK_KINDS ?= 5000

soak: kinds-c stage-smlmc
	RUBY='$(RUBY)' $(DUNE) build --root . \
	  --build-dir '$(abspath $(BUILD))/compiler' compiler/test/kind_samples.exe
	$(CMAKE) --build '$(BUILD)/runtime/plain' --target smlmicro
	$(RUBY) compiler/test/end_to_end/kinds.rb '$(abspath $(BUILD))/bin/smlmc' \
	    '$(BUILD)/runtime/plain' \
	    '$(abspath $(BUILD))/compiler/default/compiler/test/kind_samples.exe' \
	    '$(abspath $(BUILD))/soak/kinds' '$(SOAK_KINDS)' '$(or $(SOAK_SEED),1)'
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/soak' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_HOST_TESTS=ON \
	    -DSMLM_SANITIZE=ON -DSMLM_FUZZER=ON '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	SOAK_TIME='$(SOAK_TIME)' SOAK_SEEDS='$(SOAK_SEEDS)' \
	    SOAK_SEED='$(SOAK_SEED)' \
	    $(CMAKE) --build '$(BUILD)/runtime/soak' --target soak
	$(RUBY) tools/board/fuzz_run_format.rb --time '$(SOAK_TIME)' \
	    --seed '$(SOAK_SEED)' --dir '$(BUILD)/soak/run_format'
	$(RUBY) tools/board/fuzz_nrf54l15.rb --time '$(SOAK_TIME)' \
	    --seed '$(SOAK_SEED)' --dir '$(BUILD)/soak/nrf54l15'
	$(RUBY) tools/board/fuzz_rp2040.rb --time '$(SOAK_TIME)' \
	    --seed '$(SOAK_SEED)' --dir '$(BUILD)/soak/rp2040'
	$(RUBY) tools/board/fuzz_alif_hp.rb --time '$(SOAK_TIME)' \
	    --seed '$(SOAK_SEED)' --dir '$(BUILD)/soak/alif_hp'

# The board cases on each board whose configuration is given:
# NRF54L15_CONFIG, the nRF54L15-PDK's, and ALIF_HP_CONFIG, the Alif
# DevKit's.
board: $(if $(NRF54L15_CONFIG),board-nrf54l15) $(if $(ALIF_HP_CONFIG),board-alif-hp) $(if $(RP2040_CONFIG),board-rp2040)
	@test -n '$(NRF54L15_CONFIG)$(ALIF_HP_CONFIG)$(RP2040_CONFIG)' || { echo 'make board: set NRF54L15_CONFIG, ALIF_HP_CONFIG or RP2040_CONFIG to a board configuration' >&2; exit 2; }

# The board cases on the nRF54L15-PDK that NRF54L15_CONFIG names (probe,
# device identifier, console), over the port's firmware that
# check-nrf54l15 builds, with the runner's transcripts in BOARD_LOGS.  The
# scripted cases compare each trace with smlm's of the same schedule, so
# smlm is built for this host first, in a build directory of its own.
BOARD_LOGS ?= $(BUILD)/board

# smlm for this host, whose traces the boards' scripted cases compare with.
board-host-smlm: kinds-c
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/board-host' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	$(CMAKE) --build '$(BUILD)/runtime/board-host' --target smlm

board-nrf54l15: check-nrf54l15 board-host-smlm
	mkdir -p '$(BOARD_LOGS)'
	$(RUBY) tools/board/nrf54l15_suite.rb --config '$(NRF54L15_CONFIG)' \
	    --firmware '$(BUILD)/runtime/nrf54l15/ports/nrf54l15' \
	    --logs '$(BOARD_LOGS)' \
	    --smlm '$(abspath $(BUILD))/runtime/board-host/smlm'

# The Zephyr port on a Cortex-M4 with its FPU: the port's cases in firmware for
# QEMU's mps2-an386, run there, functional results alone; and the firmware of the
# nRF52840 Dongle with each of its programs, as $(BUILD)/zephyr/dongle_PROGRAM.hex, whose
# every byte is checked to lie in the firmware's range of flash before the file is
# put there.  The check states the range itself, so a devicetree that moved it is
# refused.
ZEPHYR_QEMU_CASES = app on_dongle_blink on_dongle_colors fault stack loop_store data_run clock wake post float \
	$(ZEPHYR_SCRIPTS:%=script_%) seed_registers seed_helper seed_thread \
	seed_priority seed_idle seed_window seed_alarm seed_post \
	seed_unprotected_loop_store seed_unprotected_data_run
DONGLE_PROGRAMS = blink colors
# The arena that the Dongle's configuration states, for the tests of its code.
DONGLE_ARENA = $(shell sed -n 's/^CONFIG_SMLMICRO_ARENA_BYTES=//p' runtime/ports/zephyr/firmware/app/boards/nrf52840dongle_nrf52840.conf)
CORTEX_M4F = $(abspath $(BUILD))/runtime/cortex-m4f
zephyr_m4f = $(RUBY) tools/zephyr/build.rb --external '$(abspath $(BUILD))/external' \
	--board '$(1)' --app '$(2)' --module runtime/ports/zephyr --out '$(3)' \
	-- '-DSMLMICRO_ARCHIVES=$(subst $(space),;,$(4:%=$(CORTEX_M4F)/%.a))'
zephyr_m4f_stack = $(call thread_stack,$(1),cortex-m4,v7e-m+fp/hard,cortex-m4f,$(2))

zephyr-m4f-archives: configure-cortex-m4f
	$(CMAKE) --build '$(BUILD)/runtime/cortex-m4f' --target smlmicro smlm_run_lines \
	    smlm_trace_readers smlm_kinds smlm_slot smlmicro_stack_ir \
	    $(ZEPHYR_QEMU_CASES:%=smlm_zephyr_%)

$(ZEPHYR_QEMU_CASES:%=zephyr-qemu-%): zephyr-qemu-%: zephyr-m4f-archives
	$(call zephyr_m4f,mps2/an386,runtime/ports/zephyr/firmware,$(abspath $(BUILD))/zephyr-qemu/zephyr_$*,ports/cortex-m4f/libsmlm_zephyr_$* libsmlm_run_lines libsmlm_trace_readers $(if $(filter on_dongle_%,$*),libsmlm_kinds libsmlm_slot) libsmlmicro) \
	    $(ZEPHYR_SEED) $(ZEPHYR_ARENA)
	$(if $(filter app float,$*),$(call zephyr_m4f_stack,$(BUILD)/zephyr-qemu/zephyr_$*,--targets runtime/ports/zephyr/stack_targets_an386.txt))
zephyr-qemu-seed_unprotected_loop_store zephyr-qemu-seed_unprotected_data_run: \
    ZEPHYR_SEED = -DSMLM_SEED=unprotected
zephyr-qemu-app: ZEPHYR_ARENA = -DCONFIG_SMLMICRO_ARENA_BYTES=131072
zephyr-qemu-on_dongle_blink zephyr-qemu-on_dongle_colors: ZEPHYR_ARENA = -DCONFIG_SMLMICRO_ARENA_BYTES=$(DONGLE_ARENA)

zephyr-qemu: $(ZEPHYR_QEMU_CASES:%=zephyr-qemu-%) board-host-smlm
	$(RUBY) tools/board/zephyr_qemu_suite.rb --firmware '$(BUILD)/zephyr-qemu' \
	    --logs '$(BUILD)/zephyr-qemu/logs' --smlm '$(abspath $(BUILD))/runtime/board-host/smlm' \
	    --cases '$(ZEPHYR_QEMU_CASES)'

.PHONY: zephyr-dongle-archives $(DONGLE_PROGRAMS:%=zephyr-dongle-%)
zephyr-dongle: $(DONGLE_PROGRAMS:%=zephyr-dongle-%)

$(DONGLE_PROGRAMS:%=zephyr-dongle-%): zephyr-dongle-%: zephyr-dongle-archives
	rm -f '$(BUILD)/zephyr/dongle_$*.hex'
	$(call zephyr_m4f,nrf52840dongle/nrf52840,runtime/ports/zephyr/firmware/app,$(abspath $(BUILD))/zephyr/dongle_$*,ports/cortex-m4f/libsmlm_zephyr_dongle_$* libsmlm_kinds libsmlm_slot libsmlmicro)
	$(call zephyr_m4f_stack,$(BUILD)/zephyr/dongle_$*,--targets runtime/ports/zephyr/stack_targets_app.txt)
	$(RUBY) tools/zephyr/hex_range.rb 0x1000 0x76000 '$(BUILD)/zephyr/dongle_$*/zephyr/zephyr.hex'
	cp -f '$(BUILD)/zephyr/dongle_$*/zephyr/zephyr.hex' '$(BUILD)/zephyr/dongle_$*.hex'

zephyr-dongle-archives: configure-cortex-m4f
	$(CMAKE) --build '$(BUILD)/runtime/cortex-m4f' --target smlmicro smlm_kinds smlm_slot \
	    $(DONGLE_PROGRAMS:%=smlm_zephyr_dongle_%) smlmicro_stack_ir

# The Zephyr port's cases on the same board, from the firmware that
# zephyr-nrf54l15 builds.
board-zephyr-nrf54l15: zephyr-nrf54l15 board-host-smlm
	mkdir -p '$(BOARD_LOGS)'
	$(RUBY) tools/board/zephyr_nrf54l15_suite.rb --config '$(NRF54L15_CONFIG)' \
	    --firmware '$(BUILD)/zephyr' \
	    --logs '$(BOARD_LOGS)' \
	    --smlm '$(abspath $(BUILD))/runtime/board-host/smlm'

# The board cases on the Alif DevKit that ALIF_HP_CONFIG names (probe,
# bridge, J-Link program, qualification record), over the port's firmware
# that check-alif-hp builds, with the runner's logs in BOARD_LOGS.  It
# starts no run on a board that needs a hand.
board-alif-hp: check-alif-hp board-host-smlm
	mkdir -p '$(BOARD_LOGS)'
	$(RUBY) tools/board/alif_hp_suite.rb --config '$(ALIF_HP_CONFIG)' \
	    --firmware '$(BUILD)/runtime/alif-hp/ports/alif-hp' \
	    --logs '$(BOARD_LOGS)' \
	    --smlm '$(abspath $(BUILD))/runtime/board-host/smlm'

# The board cases on the one RP2040 board attached to this host (a Mac), over
# the port's firmware that check-rp2040 builds, with the runner's transcripts
# in BOARD_LOGS.  RP2040_CONFIG names picotool for the runner, PICOTOOL for the
# firmware's files; no other RP2040 or RP2350 may
# be attached.  It starts no run on a board that needs a hand.  The cases of the
# ready-made firmware come last, and leave it on the board with no program.
board-rp2040: check-rp2040 firmware board-host-smlm
	mkdir -p '$(BOARD_LOGS)'
	$(RUBY) tools/board/rp2040_suite.rb --config '$(RP2040_CONFIG)' \
	    --firmware '$(BUILD)/runtime/rp2040/ports/rp2040' \
	    --logs '$(BOARD_LOGS)' \
	    --smlm '$(abspath $(BUILD))/runtime/board-host/smlm'
	$(RUBY) tools/board/rp2040_ready_suite.rb --config '$(RP2040_CONFIG)' \
	    --firmware '$(BUILD)/runtime/rp2040/ports/rp2040' \
	    --logs '$(BOARD_LOGS)' \
	    --smlm '$(abspath $(BUILD))/runtime/board-host/smlm' \
	    --images '$(dir $(APP_IMAGES))' \
	    --files '$(BUILD)/firmware' \
	    --slot '$(BUILD)/runtime/rp2040/gen/c/smlm_slot.h'

# Cycles of compiled benchmark programs on a board, under each dispatch
# strategy: ROUNDS runs of each strategy's firmware, the strategies
# alternated, then a table (tools/board/programs.rb).  The strategies that the
# board's runtime takes a profile for run laid out by it and the others
# without one, so compare strategies with PROFILE=OFF.  measure-alif-hp runs
# on the Alif DevKit that ALIF_HP_CONFIG names, measure-nrf54l15 on the
# nRF54L15-PDK that NRF54L15_CONFIG names, and measure-rp2040 on the KB2040
# that RP2040_CONFIG names.  Each board's
# programs and their counts are its _PROGRAMS, each a directory of bench/; the
# nRF54L15's RAM holds a heap of 128 KiB and the RP2040's, which holds the
# runtime's code too, one of 96 KiB, both too small for what storage keeps
# alive.  In build directories of their own, so that no check builds any of
# it.
ALIF_HP_PROGRAMS ?= richards=1 bounce=1 list=1 permute=1 queens=1 towers=1 storage=1 binary-trees=10
NRF54L15_PROGRAMS ?= richards=1 bounce=1 list=1 permute=1 queens=1 towers=1 binary-trees=10
RP2040_PROGRAMS ?= $(NRF54L15_PROGRAMS)
ROUNDS ?= 5

# This host's runners of smlmc's images, beside smlmc itself: the bench
# counter, which gives a program's result and steps, and the engine runner,
# which loads an image as firmware does; and the writer of the blink test's
# images.
image-tools: stage-smlmc
	$(CMAKE) --build '$(BUILD)/runtime/plain' \
	    --target bench_counter engine_runner blink_images

# The profiles that a target's build lays the runtime out by
# (runtime/cmake/profile.cmake), one for each strategy that a target takes:
# the instrumented runners built for this host, and their runs over the tuning
# programs and the instruction set's own processes.  PROFILE=OFF builds the
# targets without one.
PROFILE ?= $(abspath $(BUILD))/profile
PROFILED = goto tail

runtime-profile: kinds-c image-tools
ifneq ($(PROFILE),OFF)
	$(CMAKE) --build '$(BUILD)/runtime/plain' \
	    --target $(PROFILED:%=profile_images_%) $(PROFILED:%=profile_steps_%)
	@mkdir -p '$(PROFILE)'
	$(RUBY) bench/profile.rb --smlmc '$(BUILD)/bin/smlmc' \
	    --build '$(BUILD)/runtime/plain' --out '$(PROFILE)' $(PROFILED)
endif

# The firmwares of the port $(1), whose targets are named $(2), over the
# programs $(3), configured with the flags $(4).
define build_programs
	$(RUBY) bench/images.rb --smlmc '$(abspath $(BUILD))/bin/smlmc' \
	    --counter '$(BUILD)/runtime/plain/test/bench_counter' \
	    --out '$(BUILD)/programs/$(1)' $(3)
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/$(1)-programs' -G Ninja \
	    -DCMAKE_BUILD_TYPE=RelWithDebInfo -DSMLM_PORT=$(1) \
	    '-DCMAKE_TOOLCHAIN_FILE=$(abspath runtime/ports/$(1)/toolchain.cmake)' \
	    '-DSMLM_CMSIS=$(CMSIS)' $(4) \
	    '-DSMLM_BENCH_PROGRAMS=$(abspath $(BUILD))/programs/$(1)/programs.c' \
	    '-DSMLM_PROFILE=$(PROFILE)' \
	    '-DSMLM_RUBY:STRING=$(RUBY)' '-DSMLM_KINDS=$(KINDS_C)'
	$(CMAKE) --build '$(BUILD)/runtime/$(1)-programs' --target $(2)_programs
endef

# Their runs on the board configured by $(4).
define run_programs
	@test -n '$(4)' || { echo 'make $@: set ALIF_HP_CONFIG, NRF54L15_CONFIG or RP2040_CONFIG to the configuration of the board' >&2; exit 2; }
	mkdir -p '$(BOARD_LOGS)'
	$(RUBY) tools/board/programs.rb --board $(2) --config '$(4)' \
	    --firmware '$(BUILD)/runtime/$(1)-programs/ports/$(1)' \
	    --logs '$(BOARD_LOGS)' --rounds '$(ROUNDS)' \
	    $(foreach program,$(3),$(firstword $(subst =, ,$(program))))
endef

alif-hp-programs: image-tools runtime-profile
	$(call build_programs,alif-hp,alif_hp,$(ALIF_HP_PROGRAMS),'-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB)')

measure-alif-hp: alif-hp-programs
	$(call run_programs,alif-hp,alif_hp,$(ALIF_HP_PROGRAMS),$(ALIF_HP_CONFIG))

nrf54l15-programs: image-tools runtime-profile
	$(call build_programs,nrf54l15,nrf54l15,$(NRF54L15_PROGRAMS),'-DSMLM_NRFX=$(NRFX)' '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_NRF54L15)')

measure-nrf54l15: nrf54l15-programs
	$(call run_programs,nrf54l15,nrf54l15,$(NRF54L15_PROGRAMS),$(NRF54L15_CONFIG))

rp2040-programs: image-tools runtime-profile
	$(call build_programs,rp2040,rp2040,$(RP2040_PROGRAMS),'-DSMLM_PICO_SDK=$(PICO_SDK)' '-DSMLM_TINYUSB=$(TINYUSB)' '-DSMLM_ARM_RUNTIMES=$(ARM_TOOLCHAIN)/$(ARM_MULTILIB_RP2040)')

measure-rp2040: rp2040-programs
	$(call run_programs,rp2040,rp2040,$(RP2040_PROGRAMS),$(RP2040_CONFIG))
