# Code style

Abbrevs: as [CLAUDE.md](../CLAUDE.md).

Scope: SM-owned C, OCaml, Ruby, SM source, shell, make, generated code.
Rewritten borrowed code follows it; imported code under `tools/strata`,
`tools/strata-track` keeps upstream style. Binds how code is written, not
what it computes (design owns behavior). No formatter: guide rules layout;
readability review enforces.

## Readability standard

All code in Scope (CLAUDE.md: human readability is a requirement):

* one job per function; long one -> named steps;
* plain `if`, early returns; no chained ternaries, nested conditionals
  computing a value;
* names say what a value is; constant named for its concept;
* every limit, invariant, non-obvious formula: name or why-comment;
* one type per concept: no parallel models of same data, no copied type,
  record, struct declarations; record under construction = final type,
  frozen when complete;
* one failure path per module: multi-step reader/generator fails at first
  error via one module-private route (C: one error exit; OCaml: exception
  caught once at public entry; Ruby: typed error); no per-step error
  result for callers to re-check;
* sequence: cursor, or destructure after one length check; no scattered
  positional indexing;
* defend once, at trust boundaries CLAUDE.md lists; never re-validate our
  own generated code/outputs, re-check at run time what a type or the
  verifier guarantees, or guard against attackers outside threat model;
* no cleverness where a plain loop does; lines <= 80 columns;
* comments: why not what, one plain sentence per contract; argument for a
  decision -> design or commit msg.

Write for first-time maintainer. Separate logical phases visually; state
non-obvious reasoning/ownership code can't. Several clear steps > one
combination obscuring order or purpose. Main flow reads almost like
English in subsystem's real operations (validate inputs, prepare result,
perform, publish); reader sees what a function does before how its arrays
are laid out.

Before nontrivial code: read analogous tree functions, note what makes
them clear. Aim:

* named stages w/ immediate error checks: order visible; why failed stage
  stops later ones evident;
* validation before reading; state advances only after success; boundary
  case motivating algorithm stated;
* allocation, initialization, publication of new object = distinct steps,
  fallible one first;
* names carry role + saved state; restoration obligations explicit or
  visibly absent.

Cite a tree function next to the quality it exemplifies; better-reading one
replaces it. Tree code departing from guide = no precedent; guide governs.

### Structure around meaningful operations

* One coherent responsibility + one level of detail per function.
  Coordinator: stages as named helpers; traversal helper may show its
  indexing. Don't mix semantic decision, buffer growth, copying, index
  translation in one deeply nested loop.
* Extract helper when its name = meaningful operation or its contract holds
  reasoning caller shouldn't repeat. No helper per assignment; no simple
  operation scattered over tiny functions; caller clear w/o opening every
  callee. Some explicit repetition > generic framework hiding algorithm.
  Length alone doesn't measure readability.
* Normal path visible: reject invalid input early, `continue` past
  irrelevant entries, distinct phases in separate blocks. Nesting from
  several responsibilities -> separate them, don't relocate the tangle.

### Names and representations must explain the data

* Operations: verbs + domain nouns (`verify_<table>`, not
  `process_entry`). Predicates name a question; builder/fallible operation:
  action name + explicit failure contract.
* Name values by role where ambiguous: id vs table index, parameter
  ordinal vs count, byte vs word offset, queue occupied vs unprocessed
  length (`section_byte_offset`, `param_ordinal`, `saved_fuel_limit`, not
  `offset`, `index`, `saved`). Short `i`/`src` OK in small loop w/ one
  reading; don't repeat context scope gives.
* Represent logical objects explicitly: edge w/ `source`/`target` fields,
  not int vector w/ even/odd meanings; enums or designated fields, not
  positional booleans or numeric tags. Compact representation needs
  justification (format, algorithm, measured cost); define meaning once
  beside it, localize encode/decode. No sentinel handling or index
  conversion spread through semantic code.

### Make execution and failure handling explicit

* No several state-changing steps hidden in `&&`, `||`, ternary, nested
  arguments: one statement per meaningful operation, result checked before
  continuing. OK: compound pure predicates; direct check of one fallible
  operation. E.g. not `return copy_header(b) && copy_sections(b);`: one
  `if (!step) return false;` per step. Helper names must also be coherent
  operations; expanding the expression alone isn't enough.
* Restructuring preserves failure contract; distinguish invalid input,
  resource exhaustion, invariant violation where interface does.
* Ownership + publication easy to find: what's borrowed, owned, what
  cleans up after failure. Complete object before making it visible;
  incremental construction -> explicit partial state + cleanup contract.
  Count updates deciding which entries are initialized/visible: apart from
  complex assignments. Resource accounting + bounds checks stay in
  contract; never dropped to shorten flow.

### Explain the model before the mechanics

Non-obvious algorithm (collector, verifier, fuel scheduling, SSA
construction): one self-contained explanation where implemented: what its
graph/work item represents, how info moves, why it ends w/ required
result. Representation conventions stated where defined; small example for
surprising boundary case if clearer. Only comment allowed several
sentences/paragraphs: as long as model needs, no longer. Comments never
compensate for names or helper boundaries that could be clearer.

## Readable tests

Same standard as production. Name scenario; setup, operation, expected
result distinct. Fixture helpers express value/program/img built; no
nested mutations in call arguments; named fields where positional data
obscures case. Independent oracle understandable alone: explain property
checked + how it differs from production (copying impl = no evidence).
Failed assertion identifies case + expectation w/o debugger.

## Comments

All languages.

* **Default to none.** Comment only what code can't say: invariant,
  non-obvious reason/ordering, units, ownership + lifetime, format fact,
  exported contract (preconditions, errors, ownership), algorithm model.
* Never narrate statements or restate names/types.
* Never defend a decision or argue against alternatives (belongs in CR,
  ends w/ the round).
* Comment asking code to stay in step w/ other code = single-source
  violation: generate/derive second copy.
* Self-contained: state invariant/contract; no pointers to design doc,
  section number, link. Two exceptions:
  * function implementing a named rule/algorithm names it (rule of the
    Definition of Standard ML, or design's name for it); that rule = its
    contract;
  * specs: [spec/README.md](../spec/README.md) requires each rule to name
    the design section it states.
* One sentence per contract; module header or algorithm model as long as
  needed.
* Temporal marks: CLAUDE.md. Keep required copyright + license notices.
* C `/* ... */`, multiline w/ aligned leading `*`; OCaml `(* ... *)`,
  `(** ... *)` only in `.mli`; Ruby + shell `#`. No decorative banners or
  section-number hierarchies.

## Types and representations

All languages. **Fixed width for anything crossing a format or making a
decision.** `size_t`, `int`, `long`, `unsigned`, `ptrdiff_t` follow target
-> values differ between 64-bit sim/test host and 32-bit Cortex-M55. RT +
port code, formats, generated output, tool semantic state: `<stdint.h>`
types; assert range before narrowing. Hosted-only code may use `size_t`
for in-memory mechanics (libc sizes, `sizeof`) when value can't change a
decision or artifact. OCaml:
[numbers](ocaml-style.md#numbers-and-binary-data).

## Language guides

Each extends this one: [C](c-style.md), [OCaml](ocaml-style.md),
[Ruby](ruby-style.md). Shell + make: below.

## Shell and make

* Shell: POSIX `sh`, `#!/bin/sh`, `set -eu`, every expansion quoted, no
  bashisms, ShellCheck-clean. Outgrows glue -> Ruby.
* Makefiles: GNU make, `.DELETE_ON_ERROR:`, every tool's arguments
  explicit. Each target needs only tools its build is allowed (firmware
  build: C toolchain + released `smlmc`; no OCaml, Ruby, Java;
  [plan](implementation-plan.md) section 2).

## Generated code

Beyond CLAUDE.md (generated files = build outputs; generated code is code):

* Table C + OCaml share (`spec/isa`, `spec/image`): one spec; Ruby
  generator renders both definitions.
* Generator owns each generated dir: writes every changed file, deletes
  every other (no stale file), writes `.gitignore` = a line naming the
  generator (its ownership mark; refuses a non-empty dir w/o it), then
  `*`. Each file starts w/ comment naming generator + spec, saying it's
  generated. Test data bearing spec hash or generated layout:
  generated too.
* Never committed, never hand-edited; build regenerates on spec/
  generator change. Release distribution carries them.
* Generated C warning-free; generated OCaml passes same flags as
  hand-written.
* Derived constants (hashes, counts, ranges) emitted into both languages;
  neither recomputes.
* Enumeration -> C enum starting at 1 + OCaml variant; both matched
  exhaustively. Keyed enumeration (opcode, section kind) takes its spec
  key: the value is the encoding.
* Deterministic: spec order or sorted; no timestamps, host paths. Reads as
  hand-written: spec names, one entry per line.

## Negative compile tests

Claim "misuse doesn't compile" -> kept as test; change making it compile
fails suite.

* **C**: forbidden sample compiled w/ project flags; must fail w/ expected
  diagnostic substring.
* **OCaml**: sample `.ml`, first line `(* expect-error: <message
  substring> *)`; compiler test suite compiles it against interfaces of
  every compiler lib, requires failure w/ that msg.

## Checks

No formatter, no style linter. Bug-finding checks, all run in `make gate`:

* [C compiler warnings](c-style.md#compiler-warnings), as errors;
* RT static stack check (whole-program call graph + per-function stack
  use; rejects non-`musttail` cycles; joins the gate w/ the first port's
  build, code review before:
  [C guide](c-style.md#runtime-and-other-freestanding-code));
* [OCaml compiler flags](ocaml-style.md#compiler-flags), every warning an
  error;
* ShellCheck over shell scripts;
* ASCII-only source check;
* each spec's broken cases + variants (`make spec`).

## Applying the guide

Focused, consistent changes; broad style sweeps = deliberate, reviewable
work. Build w/ project warnings on; run required reviews, tests,
sanitizers for affected behavior.

### Readability review

* Read main path as if not yours; explain it in plain language w/ its own
  names. Needing to translate vague names, trace positional arrays or
  consult conversation -> revise code. Comprehension check, not demand for
  a comment per step.
* Assesses structure + explanation, not just formatting: compare against
  qualities above, cite concrete functions/passages, say where flow is
  clear, where reader must reconstruct meaning. Check reader can follow
  algorithm, tell values apart, find state changes, failure handling,
  ownership from code + local contracts.
* OCaml: also check changed/new code against [OCaml](ocaml-style.md)
  shaping rules: classify then act, quiet queries, one context record
  instead of threaded options, one concept per recursive group, module
  headers, names that say what; in compiler: rule-step entry points,
  located stops, documented dispatch tables. Bind code a commit writes or
  substantially rewrites + modules/groups it creates; small edit inside
  older function/group/file doesn't oblige refactoring it; older shape =
  no precedent. New query quiet; new case -> a classification, not a
  chain.
* Hard-to-follow code = finding even if correct, formatted, commented. Fix
  cause (unclear responsibility, unsuitable representation, hidden
  sequencing, vague naming, missing reasoning), not w/ whitespace/comments
  when structure must change. Fix before committing; passing tests don't
  resolve them.
