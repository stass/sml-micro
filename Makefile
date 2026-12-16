# SMLMicro top-level build: the entry point for every check.
#
# The targets and when to run them are in docs/implementation-plan.md
# section 2.  Each component adds its own check-<component> target and its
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

# Suites that make gate runs: every suite that exists so far.
GATE = spec check-gen check-compiler check-runtime

# The runtime's host builds, one CMake build directory each.
RUNTIME_BUILDS = plain sanitize
RUNTIME_FLAGS_plain = -DCMAKE_BUILD_TYPE=RelWithDebInfo \
	'-DSMLM_RUBY:STRING=$(RUBY)'
RUNTIME_FLAGS_sanitize = -DCMAKE_BUILD_TYPE=Debug -DSMLM_SANITIZE=ON

.DELETE_ON_ERROR:
.PHONY: help check spec spec-deep gen check-gen gate soak board \
	check-compiler check-runtime $(RUNTIME_BUILDS:%=check-runtime-%)

help:
	@echo 'make check C=<component>  unit tests of one component'
	@echo '                           (runtime: plain and sanitizer builds,'
	@echo '                           spec/<name> for one specification,'
	@echo '                           tla/<filter> for matching models,'
	@echo '                           gen for the table generator)'
	@echo 'make spec                  every specification and model'
	@echo 'make gen                   the C and OCaml tables, in $(GEN)'
	@echo 'make spec-deep             the extended explorations'
	@echo 'make gate                  every suite, once before each commit'
	@echo 'make soak                  long random and fuzz runs'
	@echo 'make board                 the suite on the reference board'
	@echo 'Build output: $(BUILD) (set BUILD= to move it)'

check:
	@test -n '$(C)' || { echo 'make check: name a component with C=' >&2; exit 2; }
	@$(MAKE) --no-print-directory 'check-$(C)'

# Specifications and models.  Each specification is spec/<name>/ with its
# test file test_<name>.rb; the TLA+ runner checks every model in spec/tla/.
SPECS = $(patsubst spec/%/,%,$(sort $(dir $(wildcard spec/*/test_*.rb))))

spec: $(addprefix check-spec/,$(SPECS)) check-tla
	tools/track

# The opt-in cases that are too slow for every change.
spec-deep:
	OWNERSHIP_DEEP=1 $(MAKE) --no-print-directory spec

check-spec/%:
	$(RUBY) -I tools/strata/lib spec/$*/test_$*.rb

check-tla:
	spec/tla/run.sh

check-tla/%:
	spec/tla/run.sh '$*'

# Generated sources.  tools/gen/gen.rb renders the tables of spec/isa and
# spec/image for one language into $(GEN)/<language>, a directory it owns.
# It runs every time (a fraction of a second) and rewrites only files whose
# text changed, so what builds on them rebuilds only on a real change.  The
# tests compile and run what it renders.
GEN = $(BUILD)/gen

gen:
	$(RUBY) tools/gen/gen.rb c '$(GEN)/c'
	$(RUBY) tools/gen/gen.rb ocaml '$(GEN)/ocaml'

check-gen:
	mkdir -p '$(BUILD)/tmp'
	TMPDIR='$(BUILD)/tmp' $(RUBY) -I tools/strata/lib tools/gen/test_gen.rb

# The compiler (compiler/, a dune project): builds everything and runs its
# tests, with the build under $(BUILD)/compiler.
check-compiler:
	mkdir -p '$(abspath $(BUILD))'
	$(DUNE) build --root compiler --build-dir '$(abspath $(BUILD))/compiler' \
	  @default @runtest

gate: $(GATE)

check-runtime: $(RUNTIME_BUILDS:%=check-runtime-%)

$(RUNTIME_BUILDS:%=check-runtime-%): check-runtime-%:
	$(CMAKE) -S runtime -B '$(BUILD)/runtime/$*' -G Ninja \
	    -DSMLM_HOST_TESTS=ON $(RUNTIME_FLAGS_$*)
	$(CMAKE) --build '$(BUILD)/runtime/$*'
	$(CTEST) --test-dir '$(BUILD)/runtime/$*' --output-on-failure \
	    --no-tests=error --timeout 120

soak:
	@echo 'make soak: no soak suite exists yet' >&2; exit 2

board:
	@echo 'make board: no board suite exists yet (plan item B1.2)' >&2; exit 2
