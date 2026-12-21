# SMLMicro

SMLMicro is a statically typed language in the Standard ML family for
microcontrollers, with a runtime for the Arm Cortex-M55. Programs are
compiled on a workstation to a compact bytecode image, checked by a
verifier, and run by a C23 interpreter. One runtime runs many applications
side by side. Each application consists of isolated processes in the style
of Erlang: every process has its own heap, and processes exchange copied
messages through typed mailboxes. Regions with locality rules checked at
compile time, a bit syntax for wire formats, scheduling by fuel across
applications, and loaned driver buffers complete the model.

Device targets are Arm Cortex-M boards, each a port of its own: the Cortex-M55
on Alif's boards, the RP2040 and the nRF54L15. Programs also run on
a POSIX simulator and on QEMU's `mps3-an547` machine.

## Status

Under construction: the design and the specifications exist, and the
implementation is starting with the foundations of the plan (milestone M0).
Nothing is usable yet.

## Documents

- [docs/design/](docs/design/README.md): the design, the one normative document, one file per section.
- [docs/implementation-plan.md](docs/implementation-plan.md): milestones,
  work items, design gates and the working method.
- [spec/](spec/README.md): formal specifications in Strata, and TLA+ models
  in `spec/tla/`.
- [docs/track/](docs/track): open work outside the plan; `tools/track`
  prints its summary.
- [CLAUDE.md](CLAUDE.md): the working agreement for every change.

## Building and checking

A build from a checkout needs a C toolchain, CMake, Ninja, OCaml 5 with
dune, and Ruby 3.2 or later. The protocol models also need a JVM and the
TLA+ tools (`TLA_TOOLS_JAR` names the jar). Build output goes outside the
source tree, to `../microml-build` unless `BUILD=` says otherwise. The
runtime and compiler builds each generate their instruction and image
tables from `spec/` with Ruby (`RUBY=` names another interpreter).

The compiler builds with dune and the OCaml packages of an opam switch
(Menhir, Alcotest, QCheck). Load the switch's environment before running
`make` with `eval $(opam env)`, or pass the command:
`make check C=compiler DUNE='opam exec -- dune'`.

```sh
make help                 # the targets
make check C=compiler     # the compiler's build and tests
make check C=runtime      # the C runtime, plain and with sanitizers
make check C=spec/isa     # one component, specification or model
make spec                 # every specification and model
make gate                 # every suite, once before each commit
```

## License

BSD 2-Clause; see [LICENSE](LICENSE).
