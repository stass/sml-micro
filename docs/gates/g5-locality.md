# G5 · Locality: the fact contract and a soundness argument

This note settles gate G5 of the [implementation plan](../implementation-plan.md) (section 4), which comes before closure conversion (M5.4). It fixes the form of a program that the locality rules of [design](../design.md) section 5 are checked on, the contract on the facts printed from that form, and the points of the rules that the reviews found open, and it gives a written argument that the rules are sound. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, and lists what `spec/locality` and the tests of M5 and M6 take from them.

A hole in these rules is a dangling reference. The note therefore prefers a construction under which a case cannot be forgotten to a list of cases that must each be remembered.

Four points are forks of the language or of its checks. They are put to the owner at the end and are not decided here. The gate stays open until the owner has reviewed the note.

## Questions

Design section 20 and the tracker item `g5_locality` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: round 1 is `records:reviews/2026-12-15-gpt-6.3-astra.md@346fb88`, round 2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and round 3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`.

| Question | Source | Answered in |
|---|---|---|
| Which form of the program do the flow facts come from, and how does the check after lowering relate to it? | F04 and X02 (round 2); the G5 row of round 3 section 3.1 | [The core program](#the-core-program), [After lowering](#after-lowering) |
| How is it known that the emitted facts are complete? | F04 (round 2) | [The fact contract](#the-fact-contract) |
| Which facts accept a value or a block of another function? | The tracker item (left by the refactoring of `spec/locality`) | [The fact contract](#the-fact-contract) |
| Where are marks compared inside a type? | N02 and X20 (round 2) | [Marks at every depth](#marks-at-every-depth) |
| What is checked for each arrow of a curried function, and for the wrappers the compiler generates? | N03 (round 2); C1 (round 3 section 2c) | [Function values](#function-values) |
| How does a summary describe a result with several components? | N01 (round 2); C2 (round 3 section 2c) | [Leaves](#leaves) |
| How is a scoped capability such as a writer confined when its representation is a scalar? | C4 (round 3 section 2c) | [Borrowing types and capabilities](#borrowing-types-and-capabilities) |
| What does `at` mean on a constructor that builds no object? | C3 (round 3 section 2c) | [Question 2](#questions-for-the-owner) |
| Why do the rules exclude a dangling reference? | F04 (round 2); round 3 section 3 ("a written locality soundness argument plus executable checks") | [Soundness](#soundness) |

## What the questions rest on

Design section 5 states the innermost rule, the ban on capturing a region, and eight numbered rules over provenance sets and function summaries. `spec/locality` is their normative form: 15 constraints and 46 cases, each case a hand-written set of facts with its source program in a comment. No compiler code exists; M5.4 writes closure conversion and M6 the checker.

The reviews found the discipline credible and its input unspecified. Round 2 states it: "I did not find a convincing pure source-level dangling-reference program under the strongest consistent reading of all eight rules, assuming complete capture, use-site, type and scope information", and then "the design has not specified how the compiler establishes those assumptions. The current formal model accepts incomplete descriptions for which the conclusion is false." Reading `spec/locality/locality.dl` confirms each point.

- **A missing fact gives a clean verdict.** A value with no fact about it has an empty provenance and is global. With `call_env` (line 139) removed from the case `reject_r1_closure_returns_capture`, no rule derives the borrow from the closure and no constraint fires, and the program returns a pointer into a region that has been left. The same holds for a missing `capture`, `call_region`, `use_at`, or the only `flow` into a value.
- **Operands are not tied to their function.** Only `param` and `return` name a value together with its function. `call_arg` (135), `block_result` (145) and `within` (89), which the tracker item names, accept a value or a block of any function, and so do `call_env`, `call_result`, `capture`, `part`, `store`, the source of `flow`, the target of `indirect`, and the region of `region_alloc`, `call_region` and `capture_region`.
- **Scope is assumed.** Nothing says that a value is used inside the `region` block that defined it. Two guard constraints (lines 415 to 423) catch two of the ways a lowering could break this.
- **A result is one value.** `call_result` and `block_result` hold one value each and a summary has one borrow set, so `swap (outer, tmp)` gives both components the provenance of both arguments.
- **A function is checked against a type only where a `use_at` fact says so** (line 156). Nothing connects a function value to the type it is called at.
- **Scalars are left out by convention** (README, "Fact schema"), so a capability held in a scalar slot would not be tracked at all.
- **The README and the design disagree on the program form.** The README says the facts describe a program "after monomorphization (rule 8) and closure conversion". Design section 8 puts the definitive check on the monomorphic typed program, before closure conversion.

## The construction

**The rules are checked on one form of the program, in which every case the reviews found is an ordinary case.** That form is the *core program*: the program in the core IR as monomorphization leaves it, before any optimization. It has four properties.

1. **Every function value is built by a `fn` expression, at one type.** A function declared with several arguments is known code and is not a value. A use of its name with all its arguments is one call. Every other use is replaced, before the check, by the `fn` expressions that Standard ML defines it to be. So there is no curried arrow and no generated wrapper for the rules to treat specially: each is a `fn`, and the rules for closures apply to it where it stands.
2. **A value is a leaf.** Tuples and records are spread into their components at every depth. Parameters, results, captures, joins and block results are leaves. Provenance by component is then provenance, and a summary by component is the summary of a function with several results.
3. **Every value has exactly one definition, and the definition names everything the value is made from.** No value is global for want of a statement about it. A set of facts with a value that has no definition, or a definition with an operand missing, is not a program and gets no verdict.
4. **Types are explicit, and marks are part of them.** Two function types are equal only when their marks are equal at every depth. A function value is therefore called only at the type it was built at, and the only place where an inferred summary meets a type is the place where the value is built.

One more decision is not a property of the form: **whether a value is tracked is decided by its type**. A capability is tracked whatever slot holds it.

The facts that `spec/locality` reads are a print of the core program, one row for each definition and each operand. The contract on them says what makes a set of rows a program. The soundness argument is an induction over the steps of a program whose every value has one definition, and it needs each of the four properties at a point it names.

## The core program

**Decision.** The locality verdict is taken once, on the core program. The core program is produced from the typed tree by monomorphization and by a fixed set of rewrites that are part of the language definition and not optimizations:

- a use of a known function without all its arguments becomes `fn` expressions ([Function values](#function-values));
- the combinators of `Result` and `Option` that design section 4 promises to inline are expanded where they are called, and a `fn` given to one directly is applied in place, so it builds no closure and captures nothing;
- tuples and records are spread into leaves ([Leaves](#leaves));
- every intermediate result is named, so that each value has one definition.

Nothing else happens before the verdict. Inlining, arity raising, lifting, closure conversion, pattern compilation and every other transformation of design section 8 run after it and cannot change it.

**What the core IR must carry.** M4.3 defines the core IR. For this gate it needs: a type on every binder, with marks on every arrow; leaves as the unit of binding; a source span on every binder, call, allocation and `region` block, so that a diagnostic points at source; and an identity for each of those that the printed facts use as their names.

**Validation.** The compiler validates the core program on every build, before the check reads it. Validation establishes what the rules assume and the type of an OCaml data structure cannot express:

- every use of a value lies in the scope of its one definition: in the same function, and inside the `region` block the definition lies in;
- every operand has the type its position requires, compared by equality with no inference, marks included;
- the captures of a `fn` are exactly the variables its body uses from outside it, and each call passes exactly the leaves its callee takes, a region exactly when the callee takes one, and an environment exactly when the callee has one.

The check and the printer accept only a validated program. In OCaml the validated program is an abstract type that only the validation function returns, so a checker or printer that reads an unvalidated program does not compile. A validation failure is a compiler error with the binder and the rule, never a diagnostic about the user's program.

**Reasons.** The verdict must not depend on what an optimizer removes (round 2, N03: an optimizer can remove the closure of `copy r` when it is called at once). It must be taken per monomorphic instance (rule 8), with representations known. And a diagnostic must still point at source, which design section 8 already requires.

**Rejected.**

- *Facts from the program after closure conversion,* as the README of `spec/locality` describes. The verdict would follow the optimizer, and the partial application that C1 turns on would already be gone or already be an object.
- *Facts chosen for their relevance.* An emitter that decides which facts matter is the list F04 objects to. The print is total instead: one function with an exhaustive match over the constructors of the core IR, printing every field.
- *Two authoritative checks,* one before and one after lowering. Two verdicts can disagree, and the user can act on only one.

## Function values

**Decision.** `fun f p1 … pn = e` defines known code of `n` arguments: `n` is the number of argument patterns the declaration writes. The application `f a1 … an` is one direct call. It builds nothing, and it is checked with the summary of `f`.

Every other use of the name stands for `fn` expressions. With `k` arguments supplied, `k` less than `n`:

```sml
f a1 … ak        (* stands for *)

let val x1 = a1 … val xk = ak
in fn x(k+1) => … => fn xn => f x1 … xn end
```

The arguments are evaluated first, left to right, as the application would evaluate them. The name alone is the case `k = 0`. An application with more than `n` arguments is the call followed by a call through its result.

Each `fn` so written is an ordinary `fn` expression. It takes its marks from the type expected at that use (rule 4). It is a heap closure, as design section 4 says of a partial application, and it captures what its body uses: the arguments already supplied. A `fn` that captures nothing and is not written with `at` is an image constant and allocates nothing, so `List.map f xs` with a function of one argument builds no closure. To place the closure in a region the programmer writes the `fn` with `at r`, as design section 5 says.

A `fn` expression bound to a name is known code of one argument together with a closure: a call of the name is a direct call checked with the summary, as rule 4 says, and the closure is the function value.

**What follows.**

- *Each arrow is checked where it is used one argument at a time.* The summary of `f` describes a call with all `n` arguments and is used for nothing else. The `fn` for arrow `k+1` is checked against arrow `k+1` of the type, and its body builds the closure for the next arrow, which captures the argument just received. If the type marks that argument `local`, rule 2 rejects the capture ([delay and lengthLater](#delay-and-lengthlater)).
- *A region is never captured through a partial application.* For `fun copy r x = …`, the use `copy r` is `fn x => copy r x`, a `fn` that mentions a region name of its context. The existing ban rejects it. The name `copy` used as a value is `fn r => fn x => copy r x`, whose inner `fn` mentions the region parameter of the outer one, and is rejected the same way. A curried function whose region is not in its last argument can only be called with all its arguments.
- *An opaque signature does not change this.* Ascription leaves no runtime trace (design section 4), so a call through a signature with all `n` arguments is still one direct call. Its summary is read from the marks of the `n` arrows the call passes through, and ascription checks the code of `f` against those marks (rule 8). A use with fewer arguments is a `fn` on the client's side, checked there.
- *The marks of a `fn` are those of its one type.* A `use_at` fact per use, which the specification states for a name passed as a value (README finding O3), is the `fn` written at that use.

**Reasons.** The definition is the one Standard ML gives for a curried function, so the verdict of a partial application is the verdict of the `fn` the programmer could have written. No rule mentions arity, arrows or wrappers.

**Rejected.**

- *A rule that checks the summary of `f` against a curried type arrow by arrow.* It needs one case for each pair of arity and arguments supplied, and it must model the intermediate closures anyway.
- *Removing the closure when the partial application is called at once.* That is the optimizer deciding the verdict.
- *Placing the closure of a partial application in the innermost region automatically.* Automatic placement is later work for every allocation (design section 5).

What a nested `fun` that uses variables of its enclosing function builds is [question 1](#questions-for-the-owner).

## Leaves

**Decision.** In the core program a value of tuple or record type does not exist. Its leaves do: the components that are not themselves tuples or records, at any depth. Binding a tuple to a name names its leaves. The leaves of a parameter list or of a result are numbered from 1 in the component order of design section 6 (tuple components by position, record fields by label order), across all `n` arguments of known code. A leaf of a data type keeps its number and takes no part in the facts.

So a function has parameter positions and result positions, both leaves. The summary of rule 3 gives a borrow set for each result position. A call has one argument for each parameter position of its callee and one result value for each result position it uses. A `region` block, a join of control-flow paths and a closure's captures are per leaf in the same way.

A function type carries a mark on each parameter position and on each result position. A mark on a component of a result is written as a mark on a component of a parameter is. Through a type a result position marked `local` borrows from every argument at a parameter position marked `local`, from the closure and from the region argument; an unmarked result position is global. That is rule 4 as it stands, applied per position, and it is deliberately coarser than a summary: an indirect or opaque call loses precision in the safe direction.

A datatype value stays one value, as design section 5 says: it has the union of the provenances of its fields, and a field taken from it has the provenance of the whole. Building a value of a flat datatype is therefore a join of its fields, and building an object is an allocation with parts.

**Reasons.** The layout already spreads tuples and records over slots and never makes them objects (design section 6), so the leaf is the unit the rest of the design uses. With leaves no rule gains a component argument, and "however the argument is written at the call" (design section 5) holds because the form has no other way to write it.

**Rejected.**

- *One borrow set for the whole result.* It rejects `keep` with `swap` (C2).
- *Result position `i` depends on parameter position `i`.* Wrong for `swap`.
- *A map from component paths to provenance sets on every value.* The same precision as leaves, with a path in every rule.
- *Spreading flat datatypes into their slots as well.* A verdict would change when a datatype gains a field and becomes boxed. The design keeps a datatype one value.

## Marks at every depth

**Decision.** A mark is part of a function type. Two types are equal only when their marks are equal at every depth. The comparison of marks is type equality, made by the type checker wherever it compares types and made again by validation on the core program.

The list in rule 4 of where the comparison is made (constructor application, pattern matching, stores and loads, instantiation, ascription) is then a description of where types are compared, not a list of checks that an implementation could leave one out of. A function type inside a datatype field, an `option`, a ref, an array, a tuple or another function type is covered because it is part of a type.

A summary meets a type in two places only: where a `fn` expression builds a function value, and where a structure is ascribed a signature. Everywhere else a function value already has a type and equality decides. The facts carry the type on the row that builds the closure, so a function value with no check against its type cannot be printed.

**How marks are chosen** does not bear on soundness: any choice gives a core program whose types are explicit, and the argument below needs only that. The design's rule stays: a written type has the marks written, and a `fn` takes its marks from the type expected of it. What happens to a mark that nothing determines is [question 3](#questions-for-the-owner).

**Rejected.** *A walk over types by the locality checker at each place a value enters or leaves a type.* That is a second type checker that agrees with the first only as long as both lists are complete (round 2, N02).

## Borrowing types and capabilities

**Decision.** A type is a **data type** or a **borrowing type**, and only a value of a borrowing type has a provenance.

- A data type is one whose representation (design section 6) holds no reference slot and that is not a capability: the integer types, `bool`, `unit`, enumerations, flat datatypes and tuples made of these, and slotted handles (design section 13).
- Every other type is a borrowing type: byte strings and views, arrays, refs, functions, every datatype whose value is or holds a reference or a capability, and capabilities.
- A **capability** is the type of the resource that a scoped operation (design section 13) hands to its callback, when that type is not a reference already. A writer is one. It is a borrowing type whatever its representation.

Which types are capabilities is derived, not declared: they are the resource types of the scoped operations in the Basis and in the signatures generated from the board manifest. An abstract type is classed as its implementation is.

A value of a data type has no provenance whatever it was computed from, so a length read from a loaned frame is free. A `local` mark on a position of data type has no effect, which matters for a polymorphic function instantiated at `int`.

**A capability needs no rule of its own.** A scoped operation hands its resource to the callback at a parameter marked `local`. That parameter is a strict origin of the callback, new for each call of it. Rules 1, 2, 3 and 6 then keep the resource inside the callback: it cannot be placed in a heap object, captured by a heap closure, passed to a parameter that retains it, or stored in a ref or an array. It cannot be returned, because the callback type of every scoped operation has no result position marked `local` (rule 4). It cannot be sent, because a capability is not a sendable type, so rule 7 does not reach it. A function that takes a capability marks that parameter `local`, as `Buffer.buildInto : local writer * <<…>> -> (unit, error) result` does in the G9 note; an unmarked parameter would be taken as retained and no caller could pass a writer to it.

This is the argument design section 5 makes for a loan, with "loaned view" read as "resource". The two properties it uses are checked on the interface itself: the resource parameter of a scoped callback is marked `local`, and no result position of the callback type is marked `local`.

Validating a handle's generation when it is used (design section 13, gate G7b) is a second, dynamic check. It is not what confines a writer.

**Rejected.**

- *Tracking by representation.* A writer held as an index into a host table would pass through a ref, a heap closure or an abstract type (C4).
- *A separate set of rules for capabilities.* Every rule would exist twice.
- *An annotation that declares a type a capability.* It can be forgotten. A scoped operation cannot be declared without its resource parameter.
- *Classing every datatype as borrowing.* It is sound and simple, and it makes a `u32 option` taken from a local value local.

## The fact contract

The facts are the print of a validated core program. The contract says which sets of rows are programs. `spec/locality` states it as declarations and constraints beside the rules, so that a set of facts written by hand, or damaged, gets a finding and no verdict.

### Rows

| Row | Says |
|---|---|
| `fn(id)` | A function: the code of a `fun` or of a `fn` expression, or a function that is only declared. |
| `fntype(id)`, `type_param(type, index, mark)`, `type_result(type, index, mark)`, `type_region(type)` | A function type as the rules see it: a mark for each parameter position and each result position of a borrowing type, and whether a call through it passes a region. |
| `declared(fn, type)` | The function is known only by a signature. |
| `scoped(type, resource)` | `type` is the callback type of a scoped operation, and `resource` is the parameter position that receives the resource. |
| `value(id, fn)` | A leaf of a borrowing type. |
| `region_param(fn, id)`, `block(id, fn)` | The region parameter and the `region` blocks of a function. |
| `within(site, block)` | The nearest block enclosing a site. A site is a value, a call, a store or a block. No row when the site lies in no block. |
| `tail(site)` | As in `locality.dl`. |
| `part(whole, part)` | `part` is stored in an immutable field of the object `whole`. |
| `store(id, fn, target, value)` | `value` is written to a mutable field of `target`, at construction or later. A store is a site. |
| `closure(value, code)`, `capture(closure, index, value)`, `capture_region(closure, region)` | A closure, the value in each environment slot of its code, and a region name its `fn` mentions. |
| `call(id, fn)`, `direct(call, callee)`, `indirect(call, target, type)` | A call and what it calls. |
| `call_arg(call, index, value)`, `call_env(call, value)`, `call_region(call, region)` | The operands of a call. |
| `return(fn, index, value)` | A value of result position `index`. |
| `use_at(code, type)` | The code is the body of a `fn` expression of that type, or is ascribed a signature that gives it that type. |

A value has one **definition**, which is one of eight rows.

| Definition | The value is |
|---|---|
| `param(fn, index, value, mark)` | A parameter position. |
| `env(fn, index, value)` | Environment slot `index` of the code. |
| `heap_alloc(value)` | An object or a closure allocated in the heap. |
| `region_alloc(value, region)` | An object or a closure allocated in the region named. |
| `constant(value)` | In the image: a literal, a nullary constructor, a top-level constant, a `fn` that captures nothing. |
| `flow(from, to)`, one or more rows with the same `to` | A copy, a projection or a pattern binding of `from`, a flat datatype value built from it, or a join that `from` reaches. |
| `call_result(call, index, value)` | Result position `index` of a call. |
| `block_result(block, index, value, out)`, as `out` | Result position `index` of a `region` block, in the code around it. |

Against the schema of `locality.dl` this adds `type_region`, `constant`, `env` with an index (in place of `env_read`), an index on `capture`, `call_result`, `block_result`, `type_result` and `return`, an identity on `store`, and `scoped` in place of `loan`. It removes `send`: sending is a call of a declared function whose message parameter is marked `local` (design section 12 gives `send` that type), and a relation that no rule reads can be neither required nor checked. A read of a mutable field is likewise a call of a declared function with an unmarked result.

Three conventions decide what is printed.

- A leaf of a data type is no `value` and appears in no row. Positions are numbered over all leaves, so the positions of a function may have gaps.
- Every call of a defined function is printed, and every call of a declared function that has a parameter or a result position of a borrowing type.
- Names are the identities of the core program. They are unique in the program.

### What makes a set of rows a program

Each constraint below refuses one way of not being a program, and prevents the clean verdict named beside it. The names are proposals; the alignment of `spec/locality` fixes them.

| Constraint | Refuses | The wrong verdict it prevents |
|---|---|---|
| `value_undefined` | A value with no definition | A value that is global because nothing was said: a missing projection, parameter, capture read or allocation |
| `value_defined_twice` | A value with definitions of two kinds | A heap allocation that is also a copy of a region value |
| One function (schema references) | A row whose values, blocks, regions and calls do not all belong to one function | An argument, a block result or an enclosing block taken from another function, whose origins mean nothing here |
| `operand_outside_its_block` | An operand that lies in a block, used by a site outside that block; a `return` of a value that lies in a block | A use after the block is left that no flow fact shows |
| `borrows_from_block_outside_it` | A value that has a block in its provenance and does not lie in that block | A lost `within`, which would let a value that belongs to a block pass as a value of the function |
| `call_target` | A call with no `direct` or `indirect` row, or with both | A call whose arguments and results are checked against nothing |
| `call_args` | A parameter position of the callee, or of the type, with no `call_arg`; a `call_arg` at a position that is none | A local argument that is never tested for retention and never reaches the result |
| `call_env` | A direct call of code that has an environment slot, with no `call_env`; a `call_env` on a call of code that has none; a `call_env` that names a closure of other code | Finding F04: the result of a closure call that does not borrow from what the closure captured |
| `call_region` | A call of a function with a region parameter, or through a type with `type_region`, with no `call_region`; the reverse | A result allocated in the region passed that does not borrow from it |
| `call_results` | A `call_result` at a position the callee has no `return` for, or the type no `type_result` | A result read from the wrong position, with another position's borrow set |
| `captures` | An environment slot of the code with no `capture` on a closure; a `capture` at an index that is no slot | A closure that holds a local value its provenance does not show |
| `closure_placed` | A `closure` with no `heap_alloc`, `region_alloc` or `constant` | A closure that is neither a heap closure nor a region closure, so that neither capture rule applies |
| `closure_typed` | A `closure` whose code has no `use_at` | A function value never checked against the type it is called at |
| `scoped_resource_not_local` | A scoped callback type whose resource position is not marked `local` | A callback that may retain the resource (`loan_view_not_local` in `locality.dl`) |
| `scoped_result_local` | A scoped callback type with a result position marked `local` | A callback whose result may borrow from the resource |

Three constraints of `locality.dl` go. `block_result_borrows_nested_block` and `result_borrows_block` are the two guards; `borrows_from_block_outside_it` states what both protect, for every value. `loan_result_not_global` goes because, with `scoped_result_local`, a callback that returns something borrowed from its resource fails `fn_use_result_borrows` like any other function used at a type with an unmarked result, and that constraint needs no exception for loan types.

A region named by a site is covered by what exists: a site that names a block it does not lie in, or a region parameter while a block is open, already fails `region_not_innermost`.

### What the completeness check is

**Decision.** Emitted facts are complete when they have no contract finding. Three things establish that and test it.

1. *In every build:* validation of the core program. The checker and the printer read only a validated program, and the printer is total.
2. *In the test suite:* the contract constraints of `spec/locality`, run over the facts the compiler prints for every case of the matrix and for generated programs. A contract finding fails the test before any verdict is compared. Strata is never run when an app is compiled.
3. *Independently:* the reference evaluator runs the typed tree, not the core program, and reports a use of a region or a scoped resource after it has ended (plan M6.3). A program that the checker accepts and the evaluator faults is a hole in the rules, in the rewrites or in the checker.

**What it does not establish.** The contract can show that a set of facts is a program. It cannot show that it is the program the user wrote. A fact set with one branch of a join removed, or one store removed, is another program and is well formed. The first and the third are what stand against that: the printer cannot leave out a field of a node it matches exhaustively, and the evaluator shares only the parser and the type checker with the compiler.

**Rejected.**

- *A list of required facts for each construct.* It is F04's list, and it is complete only until the next construct.
- *A second emitter that derives the facts another way, and a comparison.* Two emitters written from one understanding share its gaps.
- *Carrying full types in the facts so that `spec/locality` rechecks them.* A type checker in Datalog; validation does this in the compiler, where the types are.

## After lowering

Design section 8 keeps a second locality check on the lowered program. This note fixes its relation to the verdict. Whether it stays is [question 4](#questions-for-the-owner).

- The verdict is the core program's. The second check never produces a diagnostic about the user's program: a finding there is a compiler error.
- It runs the same rules over the same rows, printed from SSA, and those rows meet the same contract.
- A program accepted on the core program must be accepted after lowering. Each lowering step either removes rows (a heap closure that is never built) or replaces rows by more precise ones (a datatype value by its slots, a call through a type by a direct call). A step that makes the check stricter is a bug in that step. The suite runs the second check with every optimization off and on.

| Row | In SSA |
|---|---|
| `value` | A value of a borrowing type |
| `param`, `env` | A parameter; a load from the environment |
| `heap_alloc`, `region_alloc`, `part`, `store` | An allocation with its destination; its initializing fields; a write to a mutable field |
| `closure`, `capture`, `use_at` | The instruction that builds a closure, its fields, and the type it carries from the core program |
| `flow` | A copy, a slot of a flat value, a join |
| `call` and its operands | A call instruction; direct when the callee is code, indirect when it is a value |
| `block`, `within`, `block_result` | A region entry with its exit; the instructions between; a value defined between them and used after the exit |

One property needs no check. Scratch is one bump stack (design section 5), so a region allocation takes from the bump offset whatever the program names, and no lowering step can place an object in a region other than the innermost open one. The only destination a step could get wrong is heap against scratch.

## Soundness

This is a written argument, not a mechanized proof. It states what is to be shown, the invariants, the induction, and what each rule contributes, and it ends with the places where it is informal.

### Setting

A program runs as steps of one process. Each execution of a `region` block, and each scoped call, opens a **region instance**; instances are opened and left last in, first out. An object lives in the heap, in the image or in one instance. A capability belongs to the instance its scoped call opened.

- The **reach** of a value is the set of instances that hold an object or a capability reachable from it through fields, itself included. Heap and image objects add nothing themselves.
- An **activation** is one call of a function. It reads each origin of the function as a set of instances: a block as the instance this activation opened for it; the region parameter as the instance passed; a parameter position as the reach of the argument; the environment as the reach of the values the running closure captured.

**To show (safety).** At every step, every instance in the reach of a live value of a running or suspended activation is open. Then no reference that the program can still use points into a region that has been left. With invariant O below the same holds for every field of an object in an open instance, which the collector reads even when the program cannot reach the object.

### Invariants

- **T, top.** Whenever an activation can name a region by the innermost rule, that region is the instance most recently opened and still open.
- **O, older.** An object in an instance refers only to the heap, the image, and instances opened no later than its own. A heap object and every mutable field refer only to the heap and the image.
- **P, provenance.** For every live value of an activation, its reach lies in the union of what the activation reads its provenance's origins as. A value with empty provenance has empty reach.
- **G, grounded.** If a function retains a parameter position or its environment, every activation reads that origin as the empty set.

One fact follows from O and is used throughout: **the reach of a value does not change after the value exists.** The immutable fields of a region object are fixed when it is built, and mutable fields and heap objects reach no instance.

### Induction

The induction is on the number of steps executed. The summaries are those of the least fixpoint, which satisfies every rule as an implication; a step uses a summary only as such an implication, so recursion needs no separate argument. A step is the execution of one definition or one operand row of the core program. Property 3 of the construction is what makes this a complete case analysis: a value comes into being only through its one definition.

*Start.* A process starts in its entry function with arguments copied into its heap (design section 12). No instance is open, every reach is empty, and all four invariants hold.

*A parameter, an environment slot.* P holds by the reading of the origin: the reach of a slot's value is part of the reach of what the closure captured.

*A heap allocation, a heap closure, a constant.* The parts and captures are put where only a global value may be (rules 1 and 2). None has a strict origin in its provenance, or the program is rejected. Each open origin in it is thereby retained by this function, so by G it reads as empty, and by P the part has empty reach. O holds for the new object, and P holds with an empty provenance.

*A region allocation, a region closure.* The region named is the innermost (the innermost rule), which by T is the instance opened last. By safety before this step, the reach of every part lies in open instances, and every open instance was opened no later than that one. O holds. The reach of the new value is that instance and the reaches of its parts, which is what rules 1 and 2 give as its provenance, so P holds.

*A store.* The value is put in a mutable field, where only a global value may be (rule 6). As for a heap allocation its reach is empty. O holds, and no reach changes.

*A copy, a projection, a pattern binding, a join, a flat datatype value.* The reach of the new value lies in the reaches of the values it flows from, whose provenances are united. P holds. For a datatype value this is the reason a field taken from it has the provenance of the whole.

*A direct call.* For G in the new activation: if the callee retains a parameter position, the argument there is put where only a global value may be (rule 3), so its reach is empty, as for a part of a heap object; if the callee's code retains its environment, every capture was such a value where the closure was built (rule 2), so the environment's reach is empty. For T: the region passed is the caller's innermost, so the callee's region parameter is the instance opened last, and a callee with no region parameter can name no region until it opens a block of its own. A `fn` body cannot name a region of its context (the capture ban), so T holds in closures as well.

*A return from it.* The provenance of each result position holds only parameters, the environment and the region parameter (rule 5), which are that position's borrow set. By P in the callee, the reach of the result lies in the reaches of the arguments in the borrow set, of the captured values, and in the instance passed. The caller gives the result the provenances of exactly those arguments, of the captures when the closure was built in this activation and of the closure value otherwise (a closure's reach includes its captures'), and of the region passed (rule 3). P holds in the caller. With leaves this is per result position (property 2).

*An indirect call.* The callee is some `fn` code that was checked against a type when its closure was built (rule 4), and by property 4 that type equals the type of the call. If the code retains a parameter position, the type leaves it unmarked, so the argument is tested as for a direct call. If a result position is unmarked in the type, the code's result there borrows only from unmarked parameter positions, whose arguments have empty reach, or from an environment that holds only global values; its reach is empty, as the caller assumes. If the position is marked, the caller gives it the provenances of every argument at a marked position, of the closure and of the region, which cover every borrow the code can have. G for the environment and T for the region passed are as for a direct call.

*A call of a declared function.* Its marks are its summary (rule 8). For code behind an opaque signature, ascription checked the code against them. For a Basis primitive or an import the marks are an assumption about native code: it keeps no pointer into the caller's memory after it returns (design section 13).

*Leaving a `region` block.* Let the instance be I. The result of the block has no provenance origin for the block (rule 5), and by scope none for a block nested in it. Every other origin of this activation reads as a set fixed before I was opened: an enclosing block's instance, the instance passed, the reach of an argument or of a capture. Reaches do not change, so none of them contains I. By P the result does not reach I. Every other value live after the exit was defined before the block, by scope (the contract's two scope constraints, validation in the compiler), and so does not reach I. Suspended callers hold only values defined before I was opened. By O no object outside I refers into I. Nothing refers into I when it is left, and safety holds after the step.

*A scoped call.* The VM opens an instance, places the resource in it and calls the callback with the resource at a parameter marked `local`. Inside, the resource is a strict origin. When the callback returns, its result does not reach the instance (no result position of the callback type is marked `local`), the heap does not (O), and everything the callback allocated in scratch lies in blocks it has left or in the instance itself. The VM then leaves the instance as a block is left. This holds for a capability exactly as for a loaned view, because a capability has a reach (the decision of [Borrowing types and capabilities](#borrowing-types-and-capabilities)).

*A tail call.* A call inside a `region` block is not a tail call (design section 5), so a frame is replaced only when no block of it is open, and the argument values have reaches fixed before.

*A send.* The message is copied in one step (design section 12). No reference crosses.

*Preemption, collection, a fault, the end of the process.* A pause changes nothing. The collector moves heap objects and updates the references to them; scratch does not move and no reach changes. A fault ends the process with all its instances.

### What each rule contributes

| Rule | Used for |
|---|---|
| The innermost rule | T, and through it O for region objects; it states in the source what the bump stack does physically |
| A region is not a value | T inside closures and partial applications |
| Rule 1, allocation | O for heap objects; P for an allocation |
| Rule 2, closures | O for heap closures; P for a closure; G for the environment |
| Rule 3, direct calls | P across a call; G for parameters |
| Rule 4, indirect calls | The same when the callee is unknown, with type equality |
| Rule 5, leaving a scope | Safety when a block is left; the form of a summary |
| Rule 6, mutation | That reach does not change; O for mutable fields |
| Rule 7, sending | Nothing: a send is a call whose parameter is marked `local` |
| Rule 8, types and signatures | That the check is per instance; declared summaries |
| One definition per value | That the case analysis is complete |
| Leaves | P per component, with no rule for aggregates |
| One function value, one type | That a closure is called only at the type it was checked against |
| Scope | That only the block's result is live when a block is left |
| Borrowing types | That a capability has a reach |

### Where the argument is informal

- The steps are named by the definitions of the core program. No operational semantics of the core program is written down, and nothing here is machine checked.
- Type soundness of the core language, with marks as part of types, invariant mutable containers and the value restriction, is assumed.
- The marks of Basis primitives and of imports are assumptions about native code.
- The rewrites that produce the core program are assumed to preserve the meaning of the typed tree. The evaluator's dynamic check is the test of that.
- Lowering after the verdict is assumed to preserve the destination of every allocation and the extent of every `region` block.
- Environment and datatype values are each one origin. That is a loss of precision, in the safe direction.

## Concurrency and failure

The check is a pure function of the core program, made when the program is compiled. It has no concurrency and no state.

At run time the rules assume nothing about scheduling. Preemption at any step, a collection at any reservation, the expiry of a loan and the end of a process are steps of the induction above and change no reach. A fault ends the process and releases every region with it, so no partly left block is ever observed.

## Costs

| Operation | Cost |
|---|---|
| A call of known code with all its arguments | One direct call. No closure, no allocation. |
| A use of known code of `n` arguments with `k` of them, `k` at least 1 | One heap closure at once, and one more for each further argument but the last: `n - k` in all. |
| A use of the name alone | `n - 1` heap closures as the arguments arrive. None when `n` is 1: the closure captures nothing and is an image constant. |
| A `fn` given directly to a combinator of `Result` or `Option` | No closure. |
| The check | One validation pass over the core program and one fixpoint over its rows. No pass over source or over types beyond that. |

The first four are counted by tests (below). Host compile time is not a target (the working agreement prefers the simplest correct design on the host).

## Refusals

Diagnostics the user sees. Each names the value, the operation that retains it and the origin that makes it local, as design section 5 requires.

| Program | Diagnostic says |
|---|---|
| A known function used one argument at a time where the type marks that argument `local` | The use builds a heap closure that holds the argument; call with all arguments, or write the `fn` with `at r` |
| A partial application that holds a local value | As any heap closure that captures a local value; write the `fn` with `at r` |
| A partial application that holds a region name | As any closure that mentions a region; pass the region at the call that allocates |
| A capability stored, captured by a heap closure, passed to a retaining parameter or returned from its callback | The rule broken, with "the writer of this callback" as the origin |
| A result component that leaves a block and borrows from it | The component and the argument it borrows from |

Failures that are not about the user's program:

| Failure | Result |
|---|---|
| The core program fails validation | Compiler error: the binder and the validation rule |
| The check after lowering finds a violation | Compiler error: the row and the rule |
| A contract finding on printed facts | A failing test in the suite; never seen by a user |

## Review programs

### delay and lengthLater

Round 3, C1. To be rejected.

```sml
fun lengthLater x () = Bytes.length x

fun delay (f : local bytes -> (unit -> int), input) =
  region r limit 128 in
    f (Bytes.copyIn (r, input))
  end

fun run input = delay (lengthLater, input)
```

`lengthLater` is known code of two arguments. Its summary retains nothing and its result is data. In `run` the name is used with no argument where `local bytes -> (unit -> int)` is expected, so it stands for

```sml
fn x => (fn () => lengthLater x ())
```

The outer `fn` has the expected type, so `x` is a parameter marked `local`: a strict origin. The inner `fn` is a heap closure and captures `x`. Rule 2 rejects it (`heap_closure_captures_local`). The summary of `lengthLater` is never consulted for this use.

`delay` alone is accepted, and correctly: with an `f` that keeps its promise, `f (Bytes.copyIn (r, input))` returns a global function. `lengthLater tmp ()` with a local `tmp` is accepted: it is one call and builds nothing.

If `delay` declared `f : bytes -> (unit -> int)`, the outer `fn` would retain `x`, which fits an unmarked parameter, and `delay` itself would be rejected: its call of `f` passes a value of `r` to a parameter that retains it (`local_argument_retained`).

### copy and choose

Round 2, N03.

```sml
fun copy r x = Bytes.copyIn (r, x)
fun choose x y = x
```

`copy r` is `fn x => copy r x`, which mentions the region name `r`: rejected (`closure_captures_region`), whether or not the result is called at once. `copy r input` is one call and is accepted.

With `tmp` in region `r`, `choose tmp` is `fn y => choose tmp y`, a heap closure that captures `tmp`: rejected by rule 2. `(fn y => choose tmp y) at r` is a region closure and is accepted; called directly, its result has the provenance of what it captured.

### keep and swap

Round 3, C2. To be accepted.

```sml
fun swap (x, y) = (y, x)

fun keep outer =
  region r limit 128 in
    let
      val tmp = Bytes.copyIn (r, outer)
      val (_, a) = swap (outer, tmp)
    in
      a
    end
  end
```

`swap` has parameter positions 1 and 2 and result positions 1 and 2. Its summary: result 1 borrows from parameter 2, result 2 from parameter 1. In `keep`, `a` is result 2 of the call and has the provenance of `outer`. The block's result does not borrow from `r`: accepted by rules 3 and 5.

The verdict is the same for `val p = swap (outer, tmp)` followed by `#2 p`, and for `val args = (outer, tmp)` followed by `swap args` (round 2, N01): a tuple bound to a name is its leaves. Through a function type `local bytes * local bytes -> local bytes * local bytes` both results borrow from both arguments and `keep` is rejected, as an indirect call should be. With `datatype pair = P of bytes * bytes` in place of the tuple the value is one value and `keep` is rejected; a datatype is the documented limit.

### Thunk

Round 2, N02. To be rejected.

```sml
datatype thunk = Thunk of (unit -> bytes)
…
  val tmp = Bytes.copyIn (r, input)
  val f = (fn () => tmp) at r
  val packed = Thunk f
```

`Thunk f` requires `f : unit -> bytes`, with an unmarked result. That is then the one type of the `fn`. Its result borrows from an environment that holds a local value, and the type does not mark the result: rejected where the closure is built (`fn_use_result_borrows`). If `f` is annotated `unit -> local bytes`, `Thunk f` is a type error. No check at the constructor is involved.

### The closure call without its environment

Round 2, F04. The facts of `reject_r1_closure_returns_capture` with `call_env` removed: the callee's code has an environment slot, so the call fails `call_env`, and no verdict is read.

### A writer

Round 3, C4. Inside `Tx.send (tx, done, fn w => …)`, `w` is a parameter marked `local`. `cell := w` is rejected by rule 6, `fn () => Buffer.written w` by rule 2, `fn w => w` does not fit the callback type. `Buffer.buildInto (w, <<…>>)` is accepted: its parameter is marked `local`. None of this depends on how a writer is represented.

### A closure that stores one capture and reads another

Round 2, N04: `(fn () => (saved := globalBanner; inspect tmp)) at r`. Rejected: the environment is one origin, the body retains it, so every capture must be global and `tmp` is not. The rejection is sound and conservative, and it is the limit design section 5 accepts for 0.1. An environment slot per capture would accept it; that is recorded as an idea in the tracker items.

## Changes to spec/locality

A separate item aligns the specification once, after the owner's review. It makes these changes.

**Schema.** As in [Rows](#rows): results, block results, returns and type results by position; `env` and `capture` by slot; `constant`; `type_region`; `store` as a site; `scoped` for `loan`; `send` and `env_read` removed. Every row that names a value, a block, a region or a call names it together with its function, as `param` and `return` do, so that one of another function is a `Dangling` finding. That covers the three relations the tracker names and the ten others listed above.

**Rules.**

- Summaries by result position: `borrows(fn, result, index)`, `borrows_env(fn, result)`, `borrows_region(fn, result)`, and the provenance of each `call_result` from the borrow set of its position.
- An indirect result by position: a `type_result` marked `local` borrows from every argument at a marked position, from the target and from the region.
- `local_borrow` and `fn_use_result_borrows` by result position, without the exception for loan types.
- The contract constraints of [What makes a set of rows a program](#what-makes-a-set-of-rows-a-program).
- Removed: `block_result_borrows_nested_block`, `result_borrows_block`, `loan_result_not_global`. Renamed: `loan_view_not_local` to `scoped_resource_not_local`.

**Cases that accept.**

- `keep` with `swap`; the same with the pair bound to a name; a join of two pairs by component.
- `lengthLater tmp ()` with a local `tmp`.
- `lengthLater` as a value at `bytes -> (unit -> int)`.
- `(fn y => choose tmp y) at r`.
- A writer used inside its callback.
- `send` of a local value as a call of a declared function (replaces the `send` row of `accept_send_local`).

**Cases that reject.**

- `lengthLater` as a value at `local bytes -> (unit -> int)`: `heap_closure_captures_local`.
- `choose tmp`: `heap_closure_captures_local`. `copy r`, and `copy` as a value: `closure_captures_region`.
- `swap` called through a function type whose positions are all marked: `block_result_borrows_block`.
- The pair as a datatype: `block_result_borrows_block`.
- A writer stored in a ref, captured by a heap closure, and returned by its callback.
- A scoped callback type with a result position marked `local`: `scoped_result_local`.

**Cases that remove or damage a fact.** Each is an accepted or rejected base case with one edit, written in the test as the existing `db.with` test writes its edit, and each asserts the complete list of findings.

| Edit | Finding |
|---|---|
| `call_env` removed from `reject_r1_closure_returns_capture` | `call_env` |
| One `capture` removed from a closure | `captures` |
| `call_region` removed from a call of a function that allocates in its region parameter | `call_region` |
| One `call_arg` removed | `call_args` |
| `direct` removed from a call | `call_target` |
| The only `flow` into a value removed | `value_undefined` |
| `use_at` removed from the code of a closure | `closure_typed` |
| The allocation row removed from a closure | `closure_placed` |
| A `call_result` moved to a position the callee does not return | `call_results` |
| A value given a second definition | `value_defined_twice` |
| A value of another function as a `call_arg`, as the `value` of a `block_result`, as its `out`; a block of another function in a `within` | `Dangling`, one test each (the refactoring leftovers) |
| A `within` removed from a value that borrows from its block | `borrows_from_block_outside_it` (replaces the two `reject_guard_*` cases) |
| A call that lies outside a block given an argument that lies inside it | `operand_outside_its_block` |
| One branch of a join removed; one store removed | No finding: the result is another program. The test states this, so that the limit of the contract is on record. |

**README.** The schema and the rules table follow the above. "No scoping" leaves the list of abstractions; "No types" narrows to "type agreement is validated in the compiler". The findings N1, N2 and N3 close: design section 5 says which environments rule 4 counts, that a closure's captures include itself, and that an escape is reported once for each block. The findings of this gate are added: absence meant global; operands were not tied to a function; scope was assumed; a result was one value; the facts were described as coming after closure conversion.

## Tests M5 and M6 derive

Each test is paired with a seeded fault that it must catch. The seed is planted in the code under test, the test is seen to fail, and the seed is removed.

| Test | Passing case | Seeded fault it catches |
|---|---|---|
| Closure counts (M5.4) | The rows of [Costs](#costs): a call with all arguments allocates nothing; `choose a` allocates one heap closure; `List.map f xs` with `f` of one argument allocates none; `Option.map (fn x => …) v` allocates none | The intermediate closure built on a call with all arguments: one allocation where none is allowed |
| Rewrites agree with the evaluator (M5.4) | Programs with partial applications and with names used as values give the evaluator's results, with arguments evaluated left to right and once | Arguments of a partial application evaluated when the closure is called: an effect is seen twice or late |
| Validation (M5.4, extended in M6) | The core program of every test program validates | One ill-formed core program for each rule, built through the unvalidated constructor: a use outside its block; an operand of another type; a `fn` with a capture left out; a call with a leaf left out |
| The checker cannot read an unvalidated program (M5.4) | The compiler builds | A negative compile test: a call of the checker on the unvalidated type does not compile |
| Matrix (M6.5) | The compiler's findings on every case source equal the findings of `spec/locality` on the facts the compiler prints for it, and both equal the findings the case expects | Each rule disabled in the compiler's checker in turn: a named reject case is accepted |
| Contract on printed facts (M6.6) | No contract finding on the facts printed for the matrix and for generated programs | The printer made to skip `call_env`, then `capture`, then `call_region`: the contract constraint of that name fires |
| Curried use (M6.5) | `lengthLater tmp ()` and `delay` alone are accepted | `run` checked with the summary of `lengthLater` in place of the rewrite: `run` is accepted |
| Components (M6.5) | `keep` with `swap`, in its three spellings | One borrow set for the whole result: `keep` is rejected. Position matched to position: with `fun pick (x, y) = (x, x)`, the `a` of `val (_, a) = pick (tmp, outer)` leaves the region of `tmp` |
| Marks at depth (M6.2, M6.4) | Through each of a datatype field, an `option`, a ref, an array, a returned closure, a polymorphic identity, an abstract type and a signature, a function value with equal marks passes and one with other marks is a type error | Mark comparison skipped under one type constructor: `Thunk f` with `f : unit -> local bytes` type checks |
| Capabilities (M6.5, with the test scoped call of M6.10 and the test writer of M7) | A writer used in its callback; the same cases with the test writer represented as a scalar and as a reference | Classing by slot kind: with the scalar writer, `cell := w` is accepted |
| Dynamic lifetime check (M6.3) | No generated program that the checker accepts faults in the evaluator | The checker run with rule 5 disabled accepts `reject_block_returns_own_slice`, and the evaluator reports the use after the block. The same for one executable reject case of each rule, so that the dynamic check is seen to fire. |
| `at` with no object | Decided by question 2 | |

The matrix test needs the source of each case as a file the compiler reads; in `spec/locality` it is a comment in the case file.

## Where the design records this

| Place | Content |
|---|---|
| Section 5, opening | The rules are checked on the core program; pointer to this note. |
| Section 5, Placing an allocation | `at` applies to a constructor of a boxed datatype, `ref` and `fn`. A bit builder reaches a region through a build function (owner's decision at gate G9). |
| Section 5, What a value may borrow from | Data types and borrowing types; capabilities. Result positions. The environment as one origin, a closure among its own captures, recursive groups. Borrow sets by result position. Marks as part of types, and the two places a summary meets a type. `send` as a marked parameter. Ascription of a function of several arguments. Three rows of the verdict table. |
| Section 5, What the rules are checked on | The four properties, validation, the contract and what it cannot see. |
| Section 5, A loan is a region | Every scoped operation; a writer; the two properties checked on the interface. |
| Section 6, Slots; References and views | The component order numbers positions. A slot's kind says nothing about lifetime. |
| Section 8, Pipeline | The core program, validation and the verdict in step 3; the status of the check after lowering in step 4. |
| Section 18 | What `spec/locality` is normative for and what it lacks until aligned; what the contract establishes and what it cannot; the soundness argument; two adversarial cases. |
| Section 20, G5 row | The scope of values, region-bearing arrows and the relation of the check after lowering, with a pointer to this note. |

Not edited with this note: section 4, whose sentence on partial application stands and whose treatment of a nested `fun` waits for question 1; the clause of section 5 on `at` and constructors, which waits for question 2; section 12, which should say that a capability is not a sendable type; Appendix A.

## What other gates own

- **G4.** The layout of a closure and the representation of a recursive group. Locality needs two things of it: the fields of a closure are the environment slots of its code, and the members of a group are placed together. Whatever the representation, the facts give each member a capture for each member it mentions.
- **G3 and G4.** The frame record of a scoped call and its cleanup record.
- **G9.** The writer interface. Its note relies on this one for "no stale alias can write later", and its signatures mark the writer parameter `local`, which is what the argument here needs.
- **G7b.** Generation checks on handles, as the dynamic line behind a capability.
- **G6.** The definition of a sendable type.

## Questions for the owner

These are forks of the language or of its checks. Each has options and a recommendation. Each parks only the slice named.

1. **Does a `fun` that uses variables of an enclosing function build a closure?** Design section 8 says "lift closed functions and closure-convert the rest", so a nested `fun` that mentions a local variable is a heap closure built at its declaration. Rule 2 then rejects the common helper

   ```sml
   fun checksum (frame : local bytes) =
     let fun loop (i, acc) = if i = Bytes.length frame then acc
                             else loop (i + 1, acc + Bytes.sub (frame, i))
     in loop (0, 0) end
   ```

   because `loop` captures `frame`, and `@noheap` reports the closure. Options: (a) as the text stands: the closure is built, and the programmer passes `frame` as a parameter; (b) a `fun` never builds a closure: the variables it uses become parameters, added to the declaration and to every call before the check, and a use of its name as a value is a `fn` like any other, which captures them. Recommendation: (b). The rule is one sentence: a closure is built only by a `fn` expression and by a use of a function without all its arguments. The helper above is accepted and stays `@noheap`. A rejection is reported at the use that builds the closure and not at a declaration far from it. The core program has one kind of closure, a function value with a type, and the contract needs no row for an environment that is not a function value. The costs: lifting becomes part of the language definition, and a nested function used as a value inside a loop builds its closure at each use, which the placement report shows. A region name stays invisible to a nested function under either option. Option (b) accepts every program option (a) accepts. *Parks:* the treatment of nested functions in M5.4. Under (a) the contract gains one distinction, between the code of a `fn`, which needs a type, and the code of a `fun`, which does not.

2. **What is `C e at r` when `C` builds no object?** Round 3, C3: `Sentinel () at r` for `datatype t = Sentinel of unit | More of t` names an image singleton, and a constructor of a flat datatype builds no object either. Design section 5 says `at` allocates and that an explicit allocation is never removed. Options: (a) an error, decided on each monomorphic instance, that says the value has no storage of its own and needs no placement; (b) accepted, allocates nothing, and the value still has the origin of `r`; (c) accepted, allocates nothing, and adds no origin. Recommendation: (a). It is the rule section 5 already has for a tuple, it keeps "the bytes a region uses are exactly the documented sizes of its explicit allocations" true, and under (b) or (c) a written `at` silently does nothing. Its cost is that a polymorphic function with `at` on a constructor can be valid at one instance and an error at another, reported with the instance. Under any option, the advice in section 5, "To place a group of values, declare a datatype for it", is wrong for a small group: `datatype pair = Pair of u32 * u32` is flat (design section 6) and builds no object. The sentence should say that a value that fits in slots needs no placement. *Parks:* that clause of section 5 and its negative test.

3. **What mark has an arrow that nothing determines?** In `fun apply (f, x) = f x` no written type fixes the marks of `f`. Options: (a) such marks are generalized with the type variables of the declaration, each use chooses its own, and each instance is checked separately as rule 8 says of polymorphic functions; (b) they are unmarked. Recommendation: (a). Under (b) `apply` accepts only callbacks at an unmarked type, so a caller cannot pass it a local value, and a version annotated `local` rejects every callback that keeps its argument: a higher-order function would be written twice. Under (a) it is written once, and the instances share code because marks do not change code or layout (design section 6). Soundness does not depend on the answer. *Parks:* mark inference in M6.2.

4. **Is the locality check after lowering kept?** Design section 8 rechecks locality on SSA, and plan M6.6 builds it. Options: (a) keep it, as [After lowering](#after-lowering) specifies: a second printer from SSA, and the obligation that no lowering step makes an accepted program fail; (b) take the verdict once, and cover lowering with the differential suite run against a VM that poisons scratch on region exit (plan M6.8), plus the fact that scratch is one bump stack, so only the choice of heap against scratch can go wrong. Recommendation: (b), settled by a measurement before M6.6 is built: seed three lowering faults (an allocation's destination changed from scratch to heap and back, a region exit moved above a use, a tail call selected inside a block) and keep the recheck only if the differential suite misses one. The recheck is a check of the compiler's own output by the same compiler under the same rules, which the working agreement admits only for properties no single input determines; it is not independent in the way the evaluator and the verifier are. Against (b): the recheck covers every path of every program at build time, and the suite covers executed paths of test programs. Dropping it removes a check the design promises, so the decision is the owner's. *Parks:* the second half of M6.6.

## Tracker items

For the coordinator to file; tracker files are outside this note's change.

1. `g5_locality`: add the four questions above as `asks`. The gate stays open until the owner has reviewed this note.
2. New, area `spec`, high: `spec/locality` lags design section 5. The work is the list of [Changes to spec/locality](#changes-to-speclocality), done once after the review. Closes README findings N1, N2 and N3.
3. New, area `spec`, medium: the source of each locality case is a comment in its case file; the matrix test of M6.5 needs it as a file the compiler reads.
4. New, area `project`, medium: plan items read differently after this gate. M4.3 defines a core IR that carries what [The core program](#the-core-program) lists. M5.4 includes the rewrites and validation, and its "lambda lifting" depends on question 1. M6.2 depends on question 3. M6.6 is the contract on printed facts, and its second half depends on question 4.
5. New, area `project`, low: design section 12 does not say that a capability is not a sendable type. Section 5 states it; the definition of sendable types belongs to gate G6.
6. New, area `spec`, low, idea (untested): an origin for each environment slot, in place of one for the environment, would accept the two-capture closure of N04 and the recursive region closure of README finding N2 with no new rule, because a capture is a parameter supplied when the closure is built. The claim is settled by counting the programs of the example corpus that the single origin rejects.
7. New, area `project`, medium, idea (untested): the locality check after lowering finds nothing that the differential suite with scratch poisoning does not. Settled by the three seeded lowering faults of question 4.
8. New, area `project`, low: design section 5 advises declaring a datatype to place a group of values, which is wrong for a datatype that section 6 represents flat. The fix follows the answer to question 2.
