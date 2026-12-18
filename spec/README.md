# SMLMicro formal specifications

The specifications in this directory are written in [Strata](https://github.com/stass/ruby-strata), a stratified Datalog with typed relations, recursion, aggregates and `forbid` constraints. Section 18 of the [design](../docs/design/README.md) says what each one is normative for.

Protocol questions about orderings in time are checked with TLA+ and TLC. Those models and their runner are in [`tla/`](tla/README.md); run them with `spec/tla/run.sh`.

## Layout

Each specification has its own directory.

| File | Content |
|---|---|
| `spec/<name>/<name>.dl` | Relation declarations, rules and constraints. This is the specification. |
| `spec/<name>/cases/*.dl` | Facts: one file per example, configuration or scenario. |
| `spec/<name>/test_<name>.rb` | A Minitest file. For every case it asserts the complete list of findings, so an unexpected finding fails the test. |
| `spec/<name>/README.md` | What is modeled, what is abstracted away, how the relations map to design sections, and what the specification found. |

A fact that two specifications both rest on is stated once, in a file of its own that both programs load before their `<name>.dl`, and each README names it: for example [`isa/code_unit.dl`](isa/code_unit.dl), the size of a code unit, which `spec/isa` and `spec/image` load.

[`bytes/`](bytes/README.md) is not a specification: it holds byte-level fixtures for decoders, and its test runs with the specifications.

A specification that explores a state machine also has at least one deliberately broken variant per invariant, as a separate rules file, and a test showing that the invariant's constraint fires on it. A constraint that has never fired proves nothing.

## Running

```sh
ruby -I tools/strata/lib spec/<name>/test_<name>.rb
```

Run it from the repository root. The tree carries Strata at `tools/strata/`, at the revision its `ORIGIN.md` records, so the specifications need Ruby 3.2 or later and nothing else. The build runs the generators that read the instruction and image specifications, so a build from a checkout needs Ruby. Generated files are build outputs and are not committed; a release distribution carries them.

## Rules for a specification

- Source files are ASCII.
- A relation or rule that states a design rule says what the rule is; the spec's README maps each rule to the design section it comes from. Comments in `.dl` files name no design section, document or file.
- A specification states the rule; it does not restate the implementation. Where the design leaves a choice open, the specification makes the choice explicit and its README says so.
- Explorations use small bounds and say what the bounds are. Every bound is a named fact, not a number buried in a rule.
