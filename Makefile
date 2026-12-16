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

# Suites that make gate runs: every suite that exists so far.
GATE = spec

.PHONY: help check spec spec-deep gate soak board

help:
	@echo 'make check C=<component>  unit tests of one component'
	@echo '                           (spec/<name> for one specification,'
	@echo '                           tla/<filter> for matching models)'
	@echo 'make spec                  every specification and model'
	@echo 'make spec-deep             the extended explorations'
	@echo 'make gate                  every suite, once before each commit'
	@echo 'make soak                  long random and fuzz runs'
	@echo 'make board                 the suite on the reference board'
	@echo 'Build output: $(BUILD) (set BUILD= to move it)'

check:
	@test -n '$(C)' || { echo 'make check: name a component with C=' >&2; exit 2; }
	@$(MAKE) --no-print-directory 'check-$(C)'

spec spec-deep:
	@echo 'make $@: not provided yet (plan item M0.4)' >&2; exit 2

gate: $(GATE)

soak:
	@echo 'make soak: no soak suite exists yet' >&2; exit 2

board:
	@echo 'make board: no board suite exists yet (plan item B1.2)' >&2; exit 2
