# OCaml style

Extends [code style](style.md); binds SM OCaml.

Scope: `compiler/` (`lib/{syntax,typing,eval,core,lower,ssa,emit,driver}`, `host/`, `bin/smlmc`,
`test/`) + generated OCaml. Pins: toolchain table of
[plan](implementation-plan.md) section 2 (dev host: OCaml 5.5.2, dune
3.25.0); native (`ocamlopt`) only. Packages: those that table lists
(Menhir, Alcotest, QCheck); another only if good quality (mature,
maintained, fitting license) + recorded there. No C stubs, `Obj`,
`Marshal`, `unsafe_*`, `-unsafe`. No formatter.

## Compiler flags

One flag set, applied by root `env` stanza in every profile w/o
`:standard` (release as strict as dev):

```
-w @a-40-42-58 -strict-sequence -strict-formats -short-paths -g
```

* `@a`: every warning = error, incl. 4 (fragile match), 8 (partial), 9
  (record pattern missing fields), 11, 12 (redundant cases), 26, 27, 32-39,
  69 (unused), 41 (ambiguous name), 70 (missing `.mli`), 74 (match
  compiled as partial).
* Off: 40, 42 (constructors/fields of other module resolve by type w/o
  `open`); 58 (missing cross-module inlining data: build-setup report, not
  code defect).
* `-strict-sequence`: left of `;` must be `unit` -> dropped result fails.
  `-strict-formats`: no legacy format strings.
* Words `warning`/`warnerror` only in that flag set: no file, no other
  stanza silences a warning. One exception: the Menhir-generated parser's
  stanza may switch off warnings its generated code trips, each w/ reason
  beside it.
* Compiler pin bump may add warnings (errors under `@a`): fix, or disable
  one here w/ reason.

## Modules and interfaces

* Every `.ml` has `.mli` (warning 70), executables + tests incl.; `.mli` =
  contract. Omitted = private; module's exception + helpers never there.
* Validated value's type abstract (`type t`), validator = only
  constructor; each such claim has negative compile test. Other types
  abstract unless callers must match on them.
* Transparent type declared once. `.ml` + `.mli` would both spell same
  variant/record -> type-only `foo_types.mli` (no `.ml`; in lib's
  `modules_without_implementation`); both alias it (`type key =
  Foo_types.key`). (Type-only `.ml` trips warning 70; `include` of
  interface-only module fails to link.) Callers still name `Foo.key`,
  write constructors/fields bare where expected type known, else qualify
  `Foo_types.`. Stay in `foo.mli`: abstract + `private` types, types naming
  them, types of a module callers `open` (else open stops bringing
  constructors into scope).
* No `open`, `let open`, `M.( ... )`; qualify (`M.Constructor`) or let
  expected type resolve.
* Generated modules: owned by their generator
  ([generated code](style.md#generated-code)); never hand-edited.
* **Pure libs** (`syntax`, `typing`, `eval`, `core`, `lower`, `ssa`, `emit`, `driver`): no
  I/O; read no clock, environment, random source. `unix`, `Sys`, channels,
  file access only in a host lib + `bin/`. Enforcement by curated prelude
  = tracker idea `ocaml_pure_prelude`.
* No `external`; no dir declares `foreign_stubs`.
* One responsibility per module.
* Each `.ml` opens w/ header of a few sentences: what it does, inputs +
  outputs, invariants, what to read next (entry point + callers, by module
  name, never a doc); see [file order](#file-order).
* Recursive group (`let rec ... and ...`) = one concept (expression walk,
  declaration walk). Concept modules calling back into a walk get its
  entry points as a record built once by dispatcher's module, not by
  joining one file-wide group. Record of functions = ordinary code;
  functors/recursive modules need design reason ([types](#types)).

## Types

* Closed set = variant, never string, int code, set of bools.
* Named parts: record, not tuple; tuple only for pair returned and
  destructured at once.
* No polymorphic variants unless design says why nominal can't serve. No
  objects/classes.
* No functors, GADTs, first-class modules of our own w/o design reason;
  applying stdlib functor (`Map.Make (String)`) OK. Compiler-enforced
  distinction = own abstract type, not type parameter. Type parameter of
  our own only for one structure w/ instances a stage converts between
  (`Typed_tree`: undecided -> decided parts); its header states why.
* Values passed between stages immutable. Mutable state (`ref`, `mutable`,
  `Hashtbl`, `Buffer`, `Bytes`) stays in owning function/module. Interface
  collections: `iarray`, `list`, `string`; `array` crosses module boundary
  only behind abstract type.
* No optional arguments (`?name`). Labels (`~name`) where two parameters
  share a type. Shared context: [functions](#functions).

## Matching

* No `_` over a variant of ours: list every constructor (warning 4; `_` OK
  on `bool`, `option`, `list`, `unit`).
* **Classification** stays exhaustive: question every constructor must
  decide, since defaulted new constructor would miscompile, skip a check
  or diverge from eval. One classifier shared by a module's questions,
  not rederived per question.
* **Classify, then act.** Construct w/ several meanings (what a name
  refers to, callee kind, store target) -> one function returns variant
  saying which; caller does one total match. No chains of try-next
  `option` functions (hidden order rule, re-inspected syntax, no compile
  error for new meaning).

  Classifier quiet ([errors](#errors)); its variant = the one model of the
  question: other uses match it, not rederive.
* `when` guard refines one case; never picks the constructor.
* Record pattern names its fields or ends `; _` (warning 9).

## Errors

* Diagnostic = value: collected, sorted, reported.
* **Queries are quiet.** Classifier, resolver, predicate, lookup raise
  nothing; implied rejection = result constructor (`Rejected of
  rejection`), raised by step acting on it -> call order never picks the
  diagnostic. (An answer, not the `None` banned below.)
* Each rejection raised from one place (step or shared funnel); design
  needing several (check before + after evaluation) -> module header lists
  them.
* Failure path ([readability standard](style.md#readability-standard)):
  one exception, declared in `.ml` (not `.mli`), raised at first failure,
  caught once at public entry w/ `match ... with exception`; entry returns
  `result`; no other module raises/catches it. Steps return directly: no
  `result` threading, no binding operators (`let*`). One exception: a
  Menhir grammar's semantic actions cannot raise the driving module's
  exception, so a grammar that refuses a form raises one declared in its
  own module's `.mli` (`Grammar_refusal`), caught only by the module that
  drives the parser, at the step that runs the actions, w/ `match ... with
  exception`.
* `option` = genuinely absent (lookup, optional field) or out of range from
  checked-arithmetic helper; failed step raises, never `None`.
* No catch-all (`with _ ->`, `with exception _ ->`): swallows failed
  invariants + `Stack_overflow`. Named exceptions only.
* No partial stdlib functions (raising `Not_found`, `Failure`,
  `Invalid_argument` on missing value): `List.hd`, `List.nth`,
  `Option.get`, `Hashtbl.find`, `Map.find`, `String.index`. Use `_opt` +
  match.
* Invariant violation: the lib's one internal-error funnel (see
  [compiler code](#compiler-code)); CLI maps to internal-error exit
  status.

## Control flow without early return

No early `return` -> shape functions flat;
[readability standard](style.md#readability-standard) still binds.

* **Guard raises**: returns validated value or raises module's exception;
  caller continues next line. Guard = checking step; query stays quiet
  ([errors](#errors)).
* **One match level per function**: arm needing another match/`if` ->
  named function.
* **Short case first** in match/`if` (failing/trivial before long).
* **`|>` only** for linear chain of named functions over one value; no
  multiline lambda.
* **Plain loops**: bounded `for`/`while` > fold carrying several values.

## Functions

* **Context is a record, not a trail of arguments.** Situational facts
  several functions pass along = one record w/ explicit fields, built
  where situation starts, passed whole. No `option` argument forwarded
  unread through a family (callers must be traced; overlapping ones get
  swapped).
* **Split by case.** Function whose branches re-match on same constructor,
  or handle several cases inline -> one match dispatching to one named
  function per case. Tangled cases = finding, not length
  ([structure](style.md#structure-around-meaningful-operations)).

## File order

Definitions precede use -> file reads bottom-up: header
([modules and interfaces](#modules-and-interfaces)) pointing at entry (last
definition), then exception + types, small helpers, walk. Inside `let rec
... and ...` group, top-down: dispatcher, then one function per case.

## Names

* `snake_case`: values, functions, types, fields, files.
  `Capitalized_snake`: modules, constructors. Abbreviate only as domain
  does (`ir`, `cfg`, `ssa`).
* Clashing constructors of different types in one module: type's short
  name as prefix, not type-directed resolution.
* Keyword collisions renamed by role (`end_offset`), not suffixed `_`.
* Walk's state record = `cx`.
* No version/time names (`_ported`, `_new`, `_old`, `_v2`, `_legacy`);
  coexisting variants named by difference.

## Numbers and binary data

* 64-bit hosts only (`int` 63 bits; `bin/` entry checks `Sys.int_size` at
  start). `int` arithmetic wraps silently.
* Input sizes, offsets, counts range-checked against format where they
  enter. Arithmetic producing one -> checked helpers (`None` past
  destination range; caller fails there).
* SM fixed-width integers (i8..u64): computed only by the one module
  owning their semantics. `Int64` w/ unsigned ops for 64-bit unsigned.
* SM floats (`f32`, `real`): bit patterns (`Int32`, `Int64`), computed
  only by the one module owning their semantics (design 4 "Floating
  point", 8, 9); OCaml `float` nowhere else; evaluator + constant
  folding both call it. Arithmetic steps rounded once into their format,
  NaN results canonical. Bit ops (negation, abs, copy sign) on the
  `Int32`/`Int64` pattern, never via `float` (widening the `f32` pattern
  `7f800001` gives `7fc00001`). 64-bit integer -> `f32` by the module's
  own routine, never through binary64. No `Float.fma`; no `Float.round`
  for SML `round` (ties away from zero; SML's ties to even); literals
  via the compiler's own decimal conversion, never `float_of_string`.
* Binary output: `Buffer.add_int*_le`-style helpers, in the byte order
  `spec/image` states.

## Determinism

* No `Hashtbl` iteration order reaches output; output order from source
  order, a `Map`/`Set`, or list sorted by total comparison.
* Maps/sets use key's own `compare` (`String.compare`, `Int.compare`),
  never polymorphic `compare`.
* No clock, environment, random value reaches output (pure libs read
  none); property tests' random state takes explicit seed.

## Untrusted input

Untrusted: source files, img given to a tool, app + board manifests.
Beyond CLAUDE.md:

* Every loop bounded by a count input was already checked against.
* Nested structures read w/ explicit work list; recursive tree walk only
  once a checked limit bounds depth.
* Sequence read via cursor (abstract type holding position) or
  destructured after one length check; never scattered `List.nth`/`.(i)`.

## Subprocesses, files and untrusted text

* Children only via the host lib's one spawn function: argv, never shell,
  explicit environment, deadline, output caps, child's process group
  killed on every outcome.
* User/manifest paths via the host lib's one path-confinement function;
  files open only via its confined read/write handle types.
* Text from untrusted sources (names + strings from img, source text) =
  abstract type; its `.mli` offers only escaping conversions to `string`.
  Reaches terminal/log only via that sink's one escaping function. Raw
  printing won't compile.

## Tests

* Unit tests: Alcotest.
* Property tests: QCheck, fixed seeds in gate.
* Golden test: dune `diff` rule in `runtest` comparing committed expected
  file w/ tool output; `dune promote` updates; diff reviewed like code.
* CLI test: cram (`.t`), commands + expected output in one file.
* [Negative compile tests](style.md#negative-compile-tests).

## Layout

* Two-space indent, no tabs; <= 80 columns.
* Long application: one argument per line.
* One top-level definition group per blank-line-separated block.
* Match arms start w/ `|`, aligned w/ `match`; nested match parenthesized
  (usually removable, above).

## Compiler code

Typing, eval, BE especially.

* **Semantic entry points read like the rule.** Function implementing a
  typing or evaluation rule names it in its comment (rule of the
  Definition of Standard ML, or design's name for it), reads as short list
  of named steps in rule's order; operand plumbing + IR detail in helpers
  below -> order checkable against the rule.
* **Every stop names its location.** Internal stop goes through the lib's
  one internal-error funnel w/ construct's source location wherever one is
  in reach; unlocated form only for sites a checked program never
  reaches. Unlocated stop = internal error w/ no place to look.
* **A hand dispatch table explains its layers.** Hand-written record of
  closures or dispatch split across layers (spec rows, generated table,
  hand-written record) carries header: what each layer holds, which layer
  a new entry belongs in, the one place to add it.
