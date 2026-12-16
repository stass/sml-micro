# G5 · Locality: the fact contract and a soundness argument

This note settles gate G5 of the [implementation plan](../implementation-plan.md) (section 4), which comes before closure conversion (M5.4). It fixes the form of a program that the locality rules of [design](../design.md) section 5 are checked on, which values the rules track, how positions are numbered, the integrity check on the facts printed from that form, and what lowering must keep after the verdict, and it gives a written argument that the rules are sound. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, and lists what `spec/locality` and the tests of M5 and M6 take from them.

A hole in these rules is a dangling reference, or a capability used after its resource has been released. The note therefore prefers a construction under which a case cannot be forgotten to a list of cases that must each be remembered.

The note has an external review, `records:reviews/2026-12-16-gpt-6.3-astra-g5.md@5f69b1d`, called "the review" below. [Answers to the external review](#answers-to-the-external-review) maps each of its findings to the section that answers it.

Four points are forks of the language or of its checks. They are put to the owner at the end and are not decided here. The gate stays open until the owner has answered them and `spec/locality` is aligned.

## Questions

Design section 20 and the tracker item `g5_locality` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: round 1 is `records:reviews/2026-12-15-gpt-6.3-astra.md@346fb88`, round 2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and round 3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`.

| Question | Source | Answered in |
|---|---|---|
| Which form of the program do the flow facts come from? | F04 and X02 (round 2); the G5 row of round 3 section 3.1 | [The core program](#the-core-program) |
| What does a check of the emitted facts establish, and what establishes the rest? | F04 (round 2); H2 and M2 of the review | [The fact contract](#the-fact-contract) |
| Which facts accept a value or a block of another function? | The tracker item (left by the refactoring of `spec/locality`) | [The fact contract](#the-fact-contract) |
| Which values do the rules track? | C4 (round 3 section 2c); C1 of the review | [Borrowing types and capabilities](#borrowing-types-and-capabilities) |
| How does a summary describe a result with several components, and how are the components numbered through an abstract type or a type parameter? | N01 (round 2); C2 (round 3 section 2c); H1 and M5 of the review | [Leaves](#leaves) |
| Where are marks compared inside a type, and which calls do not go through a type at all? | N02 and X20 (round 2); H7 of the review | [Marks at every depth](#marks-at-every-depth), [Function values](#function-values) |
| What is checked for each arrow of a curried function, and for the wrappers the compiler generates? | N03 (round 2); C1 (round 3 section 2c); L2 of the review | [Function values](#function-values) |
| How is a closure kept from holding a region? | N03 (round 2); H4 of the review | [Region names](#region-names) |
| What must lowering keep, once the verdict is taken? | X02 (round 2); H5 and H6 of the review | [After the verdict](#after-the-verdict) |
| What does `at` mean on a constructor that builds no object? | C3 (round 3 section 2c) | [Question 2](#questions-for-the-owner) |
| Why do the rules exclude a dangling reference? | F04 (round 2); round 3 section 3 ("a written locality soundness argument plus executable checks"); M1 and M3 of the review | [Soundness](#soundness) |

## What the questions rest on

Design section 5 states the innermost rule, the ban on capturing a region, and eight numbered rules over provenance sets and function summaries. `spec/locality` is their normative form: 15 constraints and 46 cases, each case a hand-written set of facts with its source program in a comment. No compiler code exists; M5.4 writes closure conversion and M6 the checker.

The reviews found the discipline credible and its input unspecified. Round 2 states it: "I did not find a convincing pure source-level dangling-reference program under the strongest consistent reading of all eight rules, assuming complete capture, use-site, type and scope information", and then "the design has not specified how the compiler establishes those assumptions. The current formal model accepts incomplete descriptions for which the conclusion is false." Reading `spec/locality/locality.dl` confirms each point.

- **A missing fact gives a clean verdict.** A value with no fact about it has an empty provenance and is global. With `call_env` (line 139) removed from the case `reject_r1_closure_returns_capture`, no rule derives the borrow from the closure and no constraint fires, and the program returns a pointer into a region that has been left. The same holds for a missing `capture`, `call_region`, `use_at`, or the only `flow` into a value.
- **Operands are not tied to their function.** Only `param` and `return` name a value together with its function. `call_arg` (135), `block_result` (145) and `within` (89), which the tracker item names, accept a value or a block of any function, and so do `call_env`, `call_result`, `capture`, `part`, `store`, the source of `flow`, the target of `indirect`, and the region of `region_alloc`, `call_region` and `capture_region`.
- **Scope is assumed.** Nothing says that a value is used inside the `region` block that defined it. Two guard constraints (lines 415 to 423) catch two of the ways a lowering could break this.
- **A result is one value.** `call_result` and `block_result` hold one value each and a summary has one borrow set, so `swap (outer, tmp)` gives both components the provenance of both arguments.
- **Nothing ties a function value to the type it is called at.** A function is checked against a type only where a `use_at` fact says so (line 156), and an `indirect` row (134) states its type again. The case `reject_r1_higher_order`, with the type on its `indirect` row replaced by one whose result is unmarked, has no finding, and the borrowed result has an empty provenance.
- **A more exact summary can turn an accepted program into a rejected one.** A call through an unmarked type makes its caller retain the argument, which makes the argument global. The same call made direct to an identity function retains nothing, the argument keeps an open origin, and a region closure that returns it no longer fits an unmarked result (`fn_use_result_borrows`). The program is [use and demo](#use-and-demo).
- **Scalars are left out by convention** (README, "Fact schema"), so a capability held in a scalar slot would not be tracked at all.
- **The specification states an illegal program in order to reject it.** `capture_region` (119) lets the code of a closure allocate in a region of another function, so that `closure_captures_region` can report it. That is the kind of row a contract on the facts must refuse.
- **The README and the design disagree on the program form.** The README says the facts describe a program "after monomorphization (rule 8) and closure conversion". Design section 8 puts the definitive check on the monomorphic typed program, before closure conversion.

## The construction

**The rules are checked on one form of the program, in which every case the reviews found is an ordinary case.** That form is the *core program*: the program in the core IR as monomorphization leaves it, before any optimization. It has four properties.

1. **Every function value is built by a `fn` expression, at one type.** A function declared with several arguments is known code and is not a value. A use of its name with all its arguments is one call. Every other use is replaced, before the check, by the `fn` expressions that Standard ML defines it to be. So there is no curried arrow and no generated wrapper for the rules to treat specially: each is a `fn`, and the rules for closures apply to it where it stands.
2. **A value is a leaf.** Tuples and records are spread into their components at every depth. Parameters, results, captures, joins and block results are leaves. Provenance by component is then provenance, and a summary by component is the summary of a function with several results.
3. **Every value has exactly one definition, and the definition names everything the value is made from.** No value is global for want of a statement about it.
4. **Types are explicit, and marks are part of them.** Two function types are equal only when their marks are equal at every depth. A function value is therefore called only at the type it was built at, and the only place where an inferred summary meets a type is the place where the value is built.

Three definitions that the form depends on have one source each, and every consumer reads that source.

- **One predicate says which types are tracked.** A type *borrows* when a value of it can hold a managed reference or a capability, at any depth. Data is its complement. Whether a value is tracked is decided by its type and never by the slots that hold it.
- **One expansion numbers positions.** It takes a monomorphic type with its written marks to its leaves with their marks, through abstract types, abbreviations and instantiated type parameters. A definition, a call, a function type and an ascription all number positions with it.
- **One enumeration lists what a program contains.** The core IR gives, for each definition, its kind and its operands. Validation, the checker and the printer of facts read a program only through it.

Two things are not rules of the locality check. **A region name is a matter of scope**: it is in scope only in the function body that binds it, the type checker reports a use anywhere else, and the core program cannot name a region of another function. **The verdict is taken once**: lowering is not checked by running the rules again, but by three structural properties it must keep.

The facts that `spec/locality` reads are a print of the core program, one row for each definition and each operand. The contract on them says which sets of rows have their integrity and get a verdict. The soundness argument is an induction over the steps of a program whose every value has one definition, and it needs each of the four properties at a point it names.

## The core program

**Decision.** The locality verdict is taken once, on the core program. The core program is produced from the typed tree by monomorphization and by a fixed set of rewrites that are part of the language definition and not optimizations:

- a use of a known function without all its arguments becomes `fn` expressions ([Function values](#function-values));
- the combinators of `Result` and `Option` that design section 4 promises to inline are expanded where they are called, and a `fn` given to one directly is applied in place, so it builds no closure and captures nothing;
- tuples and records are spread into leaves ([Leaves](#leaves));
- every intermediate result is named, so that each value has one definition;
- a Basis function that allocates its result is an allocation, with its operands, and not a call ([Rows](#rows)).

Nothing else happens before the verdict. Inlining, arity raising, lifting, closure conversion, pattern compilation and every other transformation of design section 8 run after it and cannot change it.

**What the core IR must carry.** M4.3 defines the core IR. For this gate it needs: a type on every binder, with marks on every arrow; leaves as the unit of binding; a source span on every binder, call, allocation and `region` block, so that a diagnostic points at source; an identity for each of those that the printed facts use as their names, and that an allocation keeps through lowering ([After the verdict](#after-the-verdict)); and the one enumeration of definitions and operands.

**Validation.** The compiler validates the core program on every build, before the check reads it. Validation establishes what the rules assume and the type of an OCaml data structure cannot express:

- every use of a value lies in the scope of its one definition: in the same function, and inside the `region` block the definition lies in;
- a region named by an allocation or passed in a call is a block or the region parameter of the same function;
- every operand has the type its position requires, compared by equality with no inference, marks included;
- the captures of a `fn` are exactly the variables its body uses from outside it, and each call passes exactly the leaves its callee takes, a region exactly when the callee takes one, and an environment exactly when the callee is the code of a `fn`.

The check and the printer accept only a validated program. In OCaml the validated program is an abstract type that only the validation function returns, so a checker or printer that reads an unvalidated program does not compile. A validation failure is a compiler error with the binder and the rule, never a diagnostic about the user's program.

**Reasons.** The verdict must not depend on what an optimizer removes (round 2, N03: an optimizer can remove the closure of `copy r` when it is called at once). It must be taken per monomorphic instance (rule 8), with representations known. And a diagnostic must still point at source, which design section 8 already requires.

**Rejected.**

- *Facts from the program after closure conversion,* as the README of `spec/locality` describes. The verdict would follow the optimizer, and the partial application that C1 of round 3 turns on would already be gone or already be an object.
- *Facts chosen for their relevance.* An emitter that decides which facts matter is the list F04 objects to. The printer prints every definition and every operand that the enumeration gives it.
- *Two authoritative checks,* one before and one after lowering. Two verdicts can disagree, and [use and demo](#use-and-demo) shows that they do.

## Function values

**Decision.** A **known function** is a name bound in one of two ways.

- `fun f p1 … pn = e` binds known code of `n` arguments: `n` is the number of argument patterns the declaration writes.
- `val f = fn p => e`, with or without `rec`, binds known code of one argument and builds the closure of the `fn` where the binding stands. The right side may be in parentheses, carry a type constraint, or be placed with `at r`.

Any other binding of a function binds a function value and nothing more, `val g = f` included. A name reached through a structure is the same known function; through an opaque signature it is what the signature declares (below).

**A call** of a known function is an application whose head is the name and which supplies all `n` arguments: `f a1 … an`. Parentheses do not end an application, so `(f a1) a2` is the call `f a1 a2`. A type constraint, a `let`, a `case` or any other expression between the name and an argument does end it: `(f a1 : t) a2` and `let val k = f a1 in k a2 end` each supply one argument to `f`. A call is one direct call. It builds nothing, and it is checked with the summary of `f`, whatever type is written for `f`. A call of a `val`-bound `fn` passes the closure as its environment.

Every other use of a `fun`-bound name stands for `fn` expressions. With `k` arguments supplied, `k` less than `n`:

```sml
f a1 … ak        (* stands for *)

let val x1 = a1 … val xk = ak
in fn x(k+1) => … => fn xn => f x1 … xn end
```

The arguments are evaluated first, left to right, as the application would evaluate them. The name alone is the case `k = 0`. An application with more than `n` arguments is the call followed by a call through its result.

Each `fn` so written is an ordinary `fn` expression. It takes its marks from the type expected at that use (rule 4). It is a heap closure, as design section 4 says of a partial application, and it captures what its body uses: the arguments already supplied. A `fn` that captures nothing and is not written with `at` is an image constant and allocates nothing, so `List.map f xs` with a closed function of one argument builds no closure. To place the closure in a region the programmer writes the `fn` with `at r`, as design section 5 says.

A use of a `val`-bound name that is not the head of a call is a use of its closure, which is a function value of the one type the `fn` was built at.

**What follows.**

- *Each arrow is checked where it is used one argument at a time.* The summary of `f` describes a call with all `n` arguments and is used for nothing else. The `fn` for arrow `k+1` is checked against arrow `k+1` of the type, and its body builds the closure for the next arrow, which captures the argument just received. If the type marks that argument `local`, rule 2 rejects the capture ([delay and lengthLater](#delay-and-lengthlater)).
- *A written type does not restrict a direct call.* `fun f (x : bytes) = x` may be called with a local argument, because its summary retains nothing. `val id : bytes -> bytes = fn x => x` is the same function and is called the same way. The type governs the closure of `id` where it is used as a value ([id](#id)).
- *An opaque signature does not change this.* Ascription leaves no runtime trace (design section 4), so a call through a signature with all `n` arguments is still one direct call. Its summary is read from the marks of the `n` arrows the call passes through, and ascription checks the code of `f` against those marks (rule 8). A use with fewer arguments is a `fn` on the client's side, checked there.
- *A `fun` may be used as a value at several types.* It has no type as a value until it is used as one, and each such use is its own `fn` with its own marks. A `val` binds one value, which has one type.

**Reasons.** The definition is the one Standard ML gives for a curried function, so the verdict of a partial application is the verdict of the `fn` the programmer could have written. No rule mentions arity, arrows or wrappers. A direct call is checked against what its callee does because the callee is known, which holds for a `val`-bound `fn` exactly as for a `fun`; making the written type decide would give `fun id (x : bytes) : bytes = x` and `val id : bytes -> bytes = fn x => x` different verdicts.

**Rejected.**

- *A rule that checks the summary of `f` against a curried type arrow by arrow.* It needs one case for each pair of arity and arguments supplied, and it must model the intermediate closures anyway.
- *Removing the closure when the partial application is called at once.* That is the optimizer deciding the verdict. The syntactic rule above is narrower: only parentheses are looked through.
- *Placing the closure of a partial application in the innermost region automatically.* Automatic placement is later work for every allocation (design section 5).
- *A direct call only when the binding has no written type.* The verdict of a call would change when an annotation that agrees with the inferred type is added.

What a nested `fun` that uses variables of its enclosing function builds is [question 1](#questions-for-the-owner).

## Region names

**Decision.** A region name is in scope in the function body that binds it, by a `region` block or as the region parameter, and nowhere else: not in a `fn` written in that body and not in a `fun` declared in it. It may be used in two places, after `at` and as an argument of a call. Both are rules of the type checker, and a violation is its diagnostic, made before a core program exists.

The rule reaches a partial application through the definition of the last section. For `fun copy r x = …`, the use `copy r` stands for `fn x => copy r x`, which names `r` inside a `fn`, and is rejected. The name `copy` used as a value stands for `fn r => fn x => copy r x`, whose inner `fn` names the region parameter of the outer one, and is rejected the same way. `copy r input` and `(copy r) input` are calls with all their arguments and are accepted. A function whose region is not in its last argument can only be called with all its arguments.

So the core program cannot name a region of another function. Validation checks that, as it checks the scope of values, and a failure there is a compiler error. The facts have no row for a captured region.

**Reasons.** "A closure captures no region" and "every row names values and regions of one function" are one statement. As a rule of the locality check it needs facts that say what the contract forbids: `capture_region`, and the code of a closure that allocates in another function's region. As a rule of scope it needs none, and `spec/locality` loses `capture_region`, `captured_region`, the second rule of `region_origin`, the exception in `region_not_innermost` and the constraint `closure_captures_region`. The programs rejected are the same. Plan item M6.2 already places the ban with typing.

**Rejected.** *An illegal capture printed as an invalid region binding of the closure's own code,* so that the checker can report it. It is a row whose only purpose is to carry a rejected program through the checker.

## Leaves

**Decision.** In the core program a value of tuple or record type does not exist. Its leaves do. The leaves of a type are given by one **expansion**, applied to a monomorphic type with the marks written in it:

1. an abstract type or a type abbreviation is replaced by its definition, and a type parameter by what it is instantiated with;
2. a tuple or a record is replaced by the expansions of its components, in the component order of design section 6 (tuple components by position, record fields by label order), and `unit` is the empty tuple, which has no leaf;
3. anything else is one leaf: an integer, a datatype, a byte string, an array, a ref, a function, a capability, a handle;
4. a leaf is marked `local` when the mark is written on it or on anything it was expanded from: a tuple, a record, a type parameter, an abbreviation or an abstract type.

Binding a tuple to a name names its leaves. The parameter positions of known code are the leaves of its `n` argument types, numbered from 1 across all of them, and its result positions are the leaves of its result type. The positions of a function type are the leaves of its one argument type and of its result type. A `region` among the components of an argument is no leaf: it is the region parameter of the function, or the region a call through the type passes. A leaf of a data type keeps its number and takes no part in the facts.

The expansion is the only thing that numbers positions. Validation, the printer, the check of a call and the check of an ascription all use it, so a position cannot mean one leaf on one side of a signature and another on the other. An abstract type is transparent to it: the type checker has already enforced the abstraction, and the core program has none (design section 6 represents an abstract type as its implementation). At an ascription the two sides have the same leaves, because the signature's types match the implementation's once the abstract types stand for their definitions, and what is compared is the mark of each leaf against the summary of the code ([pack](#pack)).

**A type has at most 256 leaves**, the number of slots in a frame (design section 9), counting a leaf that occupies no slot as one. The count of a type is computed from the counts of its components with checked arithmetic, before anything is expanded, and a type over the bound is rejected with a diagnostic that names the type, the binding and the count. A value with more slots than a frame could never be compiled; the bound is checked first so that the check never builds what the compiler would refuse ([A pair of pairs](#a-pair-of-pairs)).

So a function has parameter positions and result positions, both leaves. The summary of rule 3 gives a borrow set for each result position. A call has one argument for each parameter position of its callee and one result value for each result position it uses. A `region` block, a join of control-flow paths and a closure's captures are per leaf in the same way.

A function type carries a mark on each parameter position and on each result position. A mark on a component of a result is written as a mark on a component of a parameter is. Through a type a result position marked `local` borrows from every argument at a parameter position marked `local`, from the closure and from the region argument; an unmarked result position is global. That is rule 4 as it stands, applied per position, and it is deliberately coarser than a summary: an indirect or opaque call loses precision in the safe direction.

A datatype value stays one value, as design section 5 says: it has the union of the provenances of its fields, and a field taken from it has the provenance of the whole. Building a value of a flat datatype is therefore a join of its fields, and building an object is an allocation with parts.

**Reasons.** The layout already spreads tuples and records over slots and never makes them objects (design section 6), so the leaf is the unit the rest of the design uses. With leaves no rule gains a component argument, and "however the argument is written at the call" (design section 5) holds because the form has no other way to write it.

**Rejected.**

- *One borrow set for the whole result.* It rejects `keep` with `swap` (C2 of round 3).
- *Result position `i` depends on parameter position `i`.* Wrong for `swap`.
- *A map from component paths to provenance sets on every value.* The same precision as leaves, with a path in every rule.
- *Spreading flat datatypes into their slots as well.* A verdict would change when a datatype gains a field and becomes boxed. The design keeps a datatype one value.
- *Numbering the positions of a signature from its written types.* An abstract result is then one position, and a borrow at the second leaf of its implementation is compared with nothing (H1 of the review).
- *Bounding the expansion by the caps on specialization and inlining.* Those bound instances and code. A chain of thirty bindings `val b = (a, a)` needs neither and has a billion leaves.

## Marks at every depth

**Decision.** A mark is part of a function type. Two types are equal only when their marks are equal at every position of a borrowing type, at every depth. A mark on a position of a data type has no effect and is not compared. The comparison of marks is type equality, made by the type checker wherever it compares types and made again by validation on the core program.

The list in rule 4 of where the comparison is made (constructor application, pattern matching, stores and loads, instantiation, ascription) is then a description of where types are compared, not a list of checks that an implementation could leave one out of. A function type inside a datatype field, an `option`, a ref, an array, a tuple or another function type is covered because it is part of a type.

A summary meets a type in two places only: where a `fn` expression builds a function value, and where a structure is ascribed a signature. Everywhere else a function value already has a type and equality decides. The facts carry the type as a column of the row that builds the closure, and one row declares what a client of a signature calls and names the code checked against it ([Rows](#rows)), so neither check can be left unstated.

**How marks are chosen** does not bear on soundness: any choice gives a core program whose types are explicit, and the argument below needs only that. It does decide verdicts, so it is deterministic. Three parts are settled here.

- Marks are inferred as types are, by unification, over one top-level declaration. A written type has the marks written in it and no others. Two types that unification brings together with different marks at a borrowing position are a type error that shows both.
- A `fn` takes its marks from the type its context gives it and from marks written on its own parameter patterns.
- A `val` binds one value with one type: its marks are not generalized. A `fun` used as a value is a new `fn` at each use ([Function values](#function-values)).

What remains is the mark of a position that nothing written determines when the declaration has been checked. That is [question 3](#questions-for-the-owner).

**Rejected.** *A walk over types by the locality checker at each place a value enters or leaves a type.* That is a second type checker that agrees with the first only as long as both lists are complete (round 2, N02).

## Borrowing types and capabilities

**Decision.** One predicate decides which values have a provenance. A type **borrows** when one of these holds:

- its values are managed references: byte strings and views, arrays, refs, functions, boxed datatypes;
- it is a capability;
- it is a tuple, a record or a flat datatype, and a component or a constructor argument borrows;
- it is an abstract type or a type abbreviation, and its definition borrows.

Every other type is a **data type**: the integer types, `bool`, `unit`, enumerations, slotted handles (design section 13), and tuples, records and flat datatypes made only of these. A **borrowing type** is one that borrows. The predicate is applied to monomorphic types, so a type parameter counts as what it is instantiated with. It is well founded: a datatype in a recursive cycle is boxed (design section 6), and a boxed datatype borrows whatever its fields are.

A **capability** is the type of the resource that a scoped operation (design section 13) hands to its callback, when that type is not a reference already. A writer is one. Which types are capabilities is derived, not declared: they are the resource types of the scoped operations in the Basis and in the signatures generated from the board manifest.

A value of a data type has no provenance whatever it was computed from, so a length read from a loaned frame is free. A `local` mark on a position of data type has no effect, which matters for a polymorphic function instantiated at `int`.

The predicate looks through every type that can hold a value without being an object. `writer option` borrows, although design section 6 represents it as a tag and a scalar, and so do `(unit, writer) result` and an abstract type implemented as either. A type that holds a capability is not sendable.

**A capability needs no rule of its own.** A scoped operation hands its resource to the callback at a parameter marked `local`. That parameter is a strict origin of the callback, new for each call of it. Rules 1, 2, 3 and 6 then keep the resource inside the callback: it cannot be placed in a heap object, captured by a heap closure, passed to a parameter that retains it, or stored in a ref or an array, alone or inside a flat datatype. It cannot be returned, because the callback type of every scoped operation has no result position marked `local` (rule 4), and a result that holds the resource, such as `Err w`, is a value of a borrowing type that borrows from it. It cannot be sent, because its type is not sendable, so rule 7 does not reach it. A function that takes a capability marks that parameter `local`, as `Buffer.buildInto : local writer * <<…>> -> (unit, error) result` does in the G9 note; an unmarked parameter would be taken as retained and no caller could pass a writer to it.

This is the argument design section 5 makes for a loan, with "loaned view" read as "resource". The two properties it uses are checked on the interface itself: the resource parameter of a scoped callback is marked `local`, and no result position of the callback type is marked `local`.

Validating a handle's generation when it is used (design section 13, gate G7b) is a second, dynamic check. It is not what confines a writer.

**Rejected.**

- *Two definitions, one of data and one of borrowing types.* Data as "no reference slot and not itself a capability" and borrowing as "holds a reference or a capability" overlap on `writer option`, and under the first a writer stored as `SOME w` leaves its callback (C1 of the review).
- *Tracking by representation.* A writer held as an index into a host table would pass through a ref, a heap closure or an abstract type (C4 of round 3).
- *A separate set of rules for capabilities.* Every rule would exist twice.
- *An annotation that declares a type a capability.* It can be forgotten. A scoped operation cannot be declared without its resource parameter.
- *Classing every datatype as borrowing.* It is sound and simple, and it makes a `u32 option` taken from a local value local.

## The fact contract

The facts are the print of a validated core program. The contract says which sets of rows have their integrity. `spec/locality` states it as declarations and constraints beside the rules, so that a set of facts written by hand, or damaged, gets a finding and no verdict.

### Rows

| Row | Says |
|---|---|
| `fn(id)` | A function: the code of a `fun` or of a `fn` expression, a native function, or what a client of an opaque signature calls. |
| `native(fn, type)` | The function is a Basis primitive or an import. Its summary is read from the marks of `type`. |
| `ascribed(fn, code, type)` | `fn` is what a client of an opaque signature calls. Its summary is read from the marks of `type`, and `code` is the implementation, which is checked against `type`. |
| `fntype(id)`, `type_param(type, index, mark)`, `type_result(type, index, mark)`, `type_region(type)` | A function type as the rules see it, one `fntype` for each distinct type of the program: a mark for each parameter position and each result position of a borrowing type, and whether a call through it passes a region. |
| `scoped(type, resource)` | `type` is the callback type of a scoped operation, and `resource` is the parameter position that receives the resource. |
| `value(id, fn)` | A leaf of a borrowing type. |
| `function(value, type)` | The value is a leaf of the function type `type`. A closure has its type on its `closure` row and no `function` row. |
| `region_param(fn, id)`, `block(id, fn)` | The region parameter and the `region` blocks of a function. |
| `within(site, block)` | The nearest block enclosing a site. A site is the definition of a value, a call, a store or a block. No row when the site lies in no block. |
| `tail(site)` | As in `locality.dl`. |
| `part(whole, part)` | `part` is stored in an immutable field of the object `whole`. |
| `store(id, fn, target, value)` | `value` is written to a mutable field of `target`, at construction or later. A store is a site. |
| `closure(value, code, type)`, `capture(closure, index, value)` | A closure built from the `fn` whose body is `code`, at the type `type`, and the value in each environment slot of its code. The code is checked against the type. |
| `call(id, fn)`, `direct(call, callee)`, `indirect(call, target)` | A call and what it calls. A call through a value is made at the function type of that value. |
| `call_arg(call, index, value)`, `call_env(call, value)`, `call_region(call, region)` | The operands of a call. `call_env` names the closure whose code a direct call runs. |
| `return(fn, index, value)` | A value of result position `index`. |

A value has one **definition**, which is one of eight rows.

| Definition | The value is |
|---|---|
| `param(fn, index, value, mark)` | A parameter position. |
| `env(fn, index, value)` | Environment slot `index` of the code. |
| `heap_alloc(value)` | An object or a closure allocated in the heap: by a constructor of a boxed datatype, by `ref`, by a `fn`, or by a Basis function that allocates its result in the heap. |
| `region_alloc(value, region)` | The same, allocated in the region named: by `at r` or by an `…In (r, …)` function of the Basis. |
| `standalone(value)` | Made from no value of a borrowing type: a literal, a nullary constructor, a top-level constant, a `fn` that captures nothing, or a value of a flat datatype whose fields are all data, such as `Count n` of [Count](#count). |
| `flow(from, to)`, one or more rows with the same `to` | A copy, a projection or a pattern binding of `from`, a flat datatype value with `from` in a field, or a join that `from` reaches. |
| `call_result(call, index, value)` | Result position `index` of a call. |
| `block_result(block, index, value, out)`, as `out` | Result position `index` of a `region` block, in the code around it. |

Every definition relation but `flow` is keyed by its value, so two definitions of one kind are a `Duplicate` finding of the schema.

**An allocation is one definition, whatever builds the object.** `Bytes.copyIn (r, view)` and `Array.newIn (r, n, init)` are allocations in the core program and are printed as `region_alloc`, never as a call with a result. The Basis declares, for each of its functions that allocate their result, the destination and the role of each operand, and the role decides the row: an operand kept in an immutable field is a `part`, an operand written to a mutable field is a `store`, and an operand that is only read, or whose bytes are copied, has no row. `copyIn` reads its view, and `newIn` stores its initial element.

Against the schema of `locality.dl` this adds `native` and `ascribed` (for `declared` and for the `use_at` of an ascription), a type on `closure` (for the `use_at` of a `fn`), `function`, `type_region`, `standalone`, `env` with an index (in place of `env_read`), an index on `capture`, `call_result`, `block_result`, `type_result` and `return`, an identity on `store`, and `scoped` in place of `loan`. It removes the type from `indirect`, `capture_region`, and `send`: sending is a call of a native function whose message parameter is marked `local` (design section 12 gives `send` that type), and a relation that no rule reads can be neither required nor checked. A read of a mutable field is likewise a call of a native function with an unmarked result.

Three conventions decide what is printed.

- A leaf of a data type is no `value` and appears in no row. Positions are numbered over all leaves, so the positions of a function may have gaps.
- Every call, every store and every block is printed, whether or not a value of a borrowing type takes part. A call that passes a region and takes and returns only data is still subject to the innermost rule.
- Names are the identities of the core program. They are unique in the program.

Where a site lies follows from the rows. A value lies in the block its `within` row names. The result of a call lies where the call lies, and the `out` of a block result where the block lies, so neither has a `within` of its own. A `return` lies in no block, and the use of the `value` of a `block_result` lies in that block.

### What gives a set of rows its integrity

Each constraint below refuses one way of not being a program, and prevents the clean verdict named beside it. The names are proposals; the alignment of `spec/locality` fixes them.

| Constraint | Refuses | The wrong verdict it prevents |
|---|---|---|
| `value_undefined` | A value with no definition | A value that is global because nothing was said: a missing projection, parameter, capture read or allocation |
| `value_defined_twice` | A value with definitions of two kinds | A heap allocation that is also a copy of a region value; an allocation that is also the result of a call |
| `value_defined_by_itself` | A value that `flow` rows lead back to | `flow(x, x)`: a definition with no source |
| One function (schema references) | A row whose values, blocks, regions and calls do not all belong to one function | An argument, a block result, an enclosing block or a region taken from another function, whose origins mean nothing here |
| `blocks_nest_in_a_cycle` | `within` rows that make a block enclose itself | An origin dropped when a block is left, as the origin of a block nested in it |
| `operand_outside_its_block` | An operand that lies in a block, used at a site that lies neither in that block nor in one nested in it | A use after the block is left that no flow fact shows; a lost `within` |
| `call_target` | A call with no `direct` or `indirect` row, or with both; an indirect call whose target has no function type | A call whose arguments and results are checked against nothing |
| `call_args` | A parameter position of the callee, or of the type, with no `call_arg`; a `call_arg` at a position that is none | A local argument that is never tested for retention and never reaches the result |
| `call_env` | A direct call of the code of a closure with no `call_env`; a `call_env` on any other call; a `call_env` that names a closure of other code | Finding F04: the result of a closure call that does not borrow from what the closure captured. A closure called outside the block it lies in, which only this operand shows when the closure captures no value of a borrowing type |
| `call_region` | A call of a function with a region parameter, or through a type with `type_region`, with no `call_region`; the reverse | A result allocated in the region passed that does not borrow from it |
| `call_results` | A `call_result` at a position the callee has no `return` for, or the type no `type_result` | A result read from the wrong position, with another position's borrow set |
| `captures` | An environment slot of the code with no `capture` on a closure; a `capture` at an index that is no slot | A closure that holds a local value its provenance does not show |
| `function_type_differs` | A value handed on unchanged whose two ends are not both function values of one type or both no function value: an argument and its parameter in a direct call of code, a `return` and the `call_result` at its position, a `capture` and its environment slot, the two values of a `block_result`. A `flow` between two function values of different types | A closure checked against one type and called at another |
| `scoped_resource_not_local` | A scoped callback type whose resource position is not marked `local` | A callback that may retain the resource (`loan_view_not_local` in `locality.dl`) |
| `scoped_result_local` | A scoped callback type with a result position marked `local` | A callback whose result may borrow from the resource |

The constraints on the operands of a call apply to a call that has its one target.

Four constraints of `locality.dl` go.

- `block_result_borrows_nested_block` and `result_borrows_block` are the two guards. Both state a use of a value outside the block it lies in, and `operand_outside_its_block` refuses that for every operand.
- `loan_result_not_global` goes because, with `scoped_result_local`, a callback that returns something borrowed from its resource fails `fn_use_result_borrows` like any other function built at a type with an unmarked result, and that constraint needs no exception for loan types.
- `closure_captures_region` goes with `capture_region` ([Region names](#region-names)).

Three properties need no constraint, because something else already gives them.

- *A closure has a type.* The type is a column of its row.
- *A closure has a place.* A closure that is not a region allocation is a heap closure for the rules, which is the strict reading, so a closure with any other definition gains nothing from it.
- *A value that borrows from a block lies in it.* Such a value either names the block as its region, which fails `region_not_innermost` when it lies elsewhere, or is defined from an operand that lies in the block, which fails `operand_outside_its_block`. One scope constraint is enough.

### What integrity establishes, and what establishes the rest

**Decision.** The contract establishes that a set of rows is consistent with itself: every value has one definition, every call its operands, every use lies where its operand does, and a function value handed on unchanged keeps its type. It does not establish that the rows are the program that was written. The table says what establishes each of the four properties that together stand for a sound verdict, and how each is tested.

| Property | Established by | Tested by |
|---|---|---|
| The core program is well scoped and well typed, marks included | Validation, in every build | One ill-formed core program for each validation rule, built through the unvalidated constructor |
| The checker and the printer see every definition and operand that validation saw | The one enumeration of definitions and operands, which all three read | The matrix: the compiler's verdicts against the specification's on the printed facts |
| The printed rows are consistent with themselves | The integrity constraints of `spec/locality`, run in the test suite over the facts printed for the matrix and for generated programs. Strata is never run when an app is compiled | One damaged set of facts for each constraint |
| The rows describe the program that was written | Nothing in the facts | The reference evaluator, which runs the typed tree, shares only the parser and the type checker with the compiler, and reports an operation on a value of a region or a scoped resource that has ended (plan M6.3) |

**What the contract cannot see.** The facts carry marks and not types, and they erase what the rules do not read. These edits each give another set of rows with its integrity, and so another program:

- one branch of a join removed, one store removed, or the one `part` of an allocation removed: no other row says how many there were;
- the `scoped` row of a callback type removed: the two interface checks go with it;
- the type of a function value changed where it is taken out of a datatype, a ref or an array: the type of what holds it is not in the facts.

Validation refuses the last in the compiler, where the types are. The first two are other programs to any check of the facts, and the evaluator is what stands against a printer or an enumeration that drops them.

**Rejected.**

- *Calling the facts complete.* A projection that erases types cannot show that it lost nothing.
- *A list of required facts for each construct.* It is F04's list, and it is complete only until the next construct.
- *A second emitter that derives the facts another way, and a comparison.* Two emitters written from one understanding share its gaps.
- *Carrying full types in the facts so that `spec/locality` rechecks them.* A type checker in Datalog; validation does this in the compiler, where the types are. The facts carry the one thing about types that the rules read, the function type of a function value, and check it where a row hands the value on unchanged.
- *The type of an indirect call on the call's row.* Two rows then state one fact, and nothing makes them agree (H2 of the review).
- *A printer that is "total" because its match over constructors is exhaustive.* A branch can match a node and not print one of its fields.

## After the verdict

**Decision.** The verdict is the core program's, and nothing after it produces a diagnostic about the user's program. The rules are not run again on the lowered program. Lowering instead keeps three properties of the core program.

1. **Placement.** Every allocation of the lowered program comes from an allocation of the core program and has that allocation's destination, the heap or scratch. A region allocation, and a call that passes a region, names the innermost region open where it stands. Lowering may remove a heap allocation. It adds no allocation, moves none between the heap and scratch, and neither removes nor adds a region allocation (design section 5: an explicit `at r` or `…In` allocation is never removed).
2. **Extent.** Region entries and exits are paired and nested on every path. A value of a borrowing type defined between an entry and its exit is used after the exit only as a result that the exit names.
3. **Frame replacement.** A call becomes a tail call only where its frame has no region open. The cleanup record of a scoped call lies below the callback's frame and is protected by the frame boundary of gate G3, not by the compiler.

Each can be read off the lowered program by position, with no provenance and no fixpoint. What checks them is [question 4](#questions-for-the-owner). The recommended answer is a validation of the lowered program, made after tail calls are selected:

| Rule | What it reads |
|---|---|
| Region entries and exits nest | Every path through a function |
| An allocation or a call that names a region names the innermost one open | The entries and exits that dominate the instruction |
| An allocation has the destination of its site | The allocation's identity, which it keeps from the core program through inlining and specialization |
| A value of a borrowing type leaves a region only through the exit | Uses after the exit |
| No tail call under an open region | The entries and exits that dominate the call |

A failure is a compiler error with the instruction and the rule. The rules bind the optimizer: an entry or an exit is a barrier that no value of a borrowing type is reused across, and no allocation or region-passing call moves across.

**Reasons.**

- *The source rules are not a test of lowering.* A correct step can make them stricter. Inlining a function into a caller that passes it an identity function replaces a call through an unmarked type by a direct call. The call through the type made the caller retain the argument, which is what made it global; the direct call retains nothing, and a region closure that returns the argument then needs a `local` result ([use and demo](#use-and-demo)). The same step can turn a recursion through a function value into a cycle of direct calls, which the build error of design section 5 ("Tail calls and loops") counts. That rule is syntactic and stays with the source verdict.
- *The bump stack does not place allocations by itself.* An allocation of `outer` moved below the entry of `inner` is taken from scratch and lies above the inner mark. The innermost rule has to hold where the instruction stands.
- *A check made before tail calls are selected cannot see a wrong selection.*

What the three properties do not cover is a lowering that computes a different value, for example one that names the wrong value as a block's result. That is the general correctness of lowering, and the differential suite against the evaluator, run on a VM that poisons scratch on region exit (plan M6.8), is the evidence for it.

**Rejected.**

- *The same rules over the same rows, printed from SSA.* It fails correct lowerings, as above.
- *The rules rerun with the summaries of the core program taken as declared.* Retention would have to be carried as a fact about each parameter of each inlined body. That is a second calculus with its own soundness argument.
- *Poisoning and differential runs alone.* [Question 4](#questions-for-the-owner) gives the cases they miss.

## Soundness

This is a written argument, not a mechanized proof. It states what is to be shown, the invariants, the induction, and what each rule contributes, and it ends with the places where it is informal.

### Setting

A program runs as steps of one process. Each execution of a `region` block, and each scoped call, opens a **region instance**; instances are opened and left last in, first out. An object lives in the heap, in the image or in one instance. A capability belongs to the instance its scoped call opened.

- The **reach** of a value is the set of instances that hold an object or a capability reachable from it through fields, itself included. Heap and image objects add nothing themselves.
- An **activation** is one call of a function. It reads each origin of the function as a set of instances: a block as the instance this activation opened for it; the region parameter as the instance passed; a parameter position as the reach of the argument; the environment as the reach of the values the running closure captured.
- An activation of the code of a `fn` has a **closure object**: the closure it was called through. The frame holds it in a hidden slot for the whole activation (design section 6), whatever the closure captured.

**To show (safety).** At every step, every instance in the reach of a live value of a running or suspended activation is open, and so is the instance that holds the closure object of every such activation. Then no reference that the program or the interpreter can still use points into a region that has been left. With invariant O below the same holds for every field of an object in an open instance, which the collector reads even when the program cannot reach the object.

### Invariants

- **T, top.** Whenever an activation can name a region by the innermost rule, that region is the instance most recently opened and still open.
- **O, older.** An object in an instance refers only to the heap, the image, and instances opened no later than its own. A heap object and every mutable field refer only to the heap and the image.
- **P, provenance.** For every live value of an activation, its reach lies in the union of what the activation reads its provenance's origins as. A value with empty provenance has empty reach.
- **G, grounded.** If a function retains a parameter position or its environment, every activation reads that origin as the empty set.
- **E, environment.** The closure object of an activation lies in the heap, in the image, or in an instance that was open when the activation began and is left only after the activation has ended.

One fact follows from O and is used throughout: **the reach of a value does not change after the value exists.** The immutable fields of a region object are fixed when it is built, and mutable fields and heap objects reach no instance.

### Induction

The induction is on the number of steps executed. The summaries are those of the least fixpoint, which satisfies every rule as an implication; a step uses a summary only as such an implication, so recursion needs no separate argument. A step is the execution of one definition or one operand row of the core program. Property 3 of the construction is what makes this a complete case analysis: a value comes into being only through its one definition. The predicate of [Borrowing types and capabilities](#borrowing-types-and-capabilities) is what makes P a statement about every value that has a reach: a value of a data type holds no reference and no capability at any depth.

*Start.* A process starts in its entry function with arguments copied into its heap (design section 12). No instance is open, every reach is empty, and the invariants hold.

*A parameter, an environment slot.* P holds by the reading of the origin: the reach of a slot's value is part of the reach of what the closure captured.

*A heap allocation, a heap closure, a standalone value.* The parts and captures are put where only a global value may be (rules 1 and 2). None has a strict origin in its provenance, or the program is rejected. Each open origin in it is thereby retained by this function, so by G it reads as empty, and by P the part has empty reach. O holds for the new object, and P holds with an empty provenance. A standalone value has no part of a borrowing type and so no reach.

*A region allocation, a region closure.* The region named is the innermost (the innermost rule), which by T is the instance opened last. By safety before this step, the reach of every part lies in open instances, and every open instance was opened no later than that one. O holds. The reach of the new value is that instance and the reaches of its parts, which is what rules 1 and 2 give as its provenance, so P holds. For a Basis function that allocates, the roles of its operands are what the Basis declares: a part is as above, an initial element is a store, and an operand that is only read leaves nothing in the object.

*A recursive group of closures.* The members are built in one step: none is a value of the program, and none is an object the collector sees, until every capture of every member is written (an obligation on gate G4). The captures that are not members exist before the step and are as in the two cases above. If the members are heap closures, each captures global values only and the members are heap objects, so O and P hold with empty provenances. If they are region closures, rule 2 makes every member that captures a region member a region closure, and the innermost rule puts them all in one instance, the one opened last; each member's reach is that instance and the reaches of the outside captures, which is the provenance the rules give every member, since each counts the others and itself among its captures.

*A store.* The value is put in a mutable field, where only a global value may be (rule 6). As for a heap allocation its reach is empty. O holds, and no reach changes.

*A copy, a projection, a pattern binding, a join, a flat datatype value.* The reach of the new value lies in the reaches of the values it flows from, whose provenances are united. P holds. For a datatype value this is the reason a field taken from it has the provenance of the whole, and the reason a flat datatype that holds a capability carries the capability's provenance.

*A direct call.* For G in the new activation: if the callee retains a parameter position, the argument there is put where only a global value may be (rule 3), so its reach is empty, as for a part of a heap object; if the callee's code retains its environment, every capture was such a value where the closure was built (rule 2), so the environment's reach is empty. For T: the region passed is the caller's innermost, so the callee's region parameter is the instance opened last, and a callee with no region parameter can name no region until it opens a block of its own. A `fn` body cannot name a region of its context (the scope of region names), so T holds in closures as well. For E: the closure is a live value of the caller at the call, so by safety the instance that holds it is open. That instance was opened either by a block of the caller's own activation, in which case the closure borrows from the block (P), the call that uses it lies in the block (scope), is not a tail call, and leaves the caller suspended with the block open until the callee returns; or by an activation or a scoped call below the caller, which stays suspended until everything above it has ended.

*A return from it.* The provenance of each result position holds only parameters, the environment and the region parameter (rule 5), which are that position's borrow set. By P in the callee, the reach of the result lies in the reaches of the arguments in the borrow set, of the captured values, and in the instance passed. The caller gives the result the provenances of exactly those arguments, of the captures when the closure was built in this activation and of the closure value otherwise (a closure's reach includes its captures'), and of the region passed (rule 3). P holds in the caller. With leaves this is per result position (property 2).

*An indirect call.* The callee is some `fn` code that was checked against a type when its closure was built (rule 4), and by property 4 that type equals the type of the call. If the code retains a parameter position, the type leaves it unmarked, so the argument is tested as for a direct call. If a result position is unmarked in the type, the code's result there borrows only from unmarked parameter positions, whose arguments have empty reach, or from an environment that holds only global values; its reach is empty, as the caller assumes. If the position is marked, the caller gives it the provenances of every argument at a marked position, of the closure and of the region, which cover every borrow the code can have. G for the environment, T for the region passed and E for the closure object are as for a direct call.

*A call of a function behind a signature.* Its marks are its summary (rule 8), and ascription checked the code against them, leaf by leaf of the implementation's types.

*A call of a native function.* Its marks are its summary, and they are an assumption about native code. The assumption is the whole summary, in five parts:

- a result at an unmarked position reaches no instance;
- a result at a marked position reaches only the instances that the arguments at marked positions reach, and the instance passed;
- when the call returns, nothing but the result refers to an argument at a marked position or to anything reachable from it: not native state, not the heap, not an older object;
- the function allocates only in the heap or in the instance passed, and writes into a mutable field only a value that reaches no instance;
- it calls back into the program only as a scoped operation, which is the next case.

With these, P holds for the result, O for what the function built or wrote, and no reach changes. A primitive that keeps no pointer and still returns a view of an argument through an unmarked result breaks the first part and nothing else, which is why "keeps no pointer" is not enough.

*Leaving a `region` block.* Let the instance be I. The result of the block has no provenance origin for the block (rule 5), and by scope none for a block nested in it. Every other origin of this activation reads as a set fixed before I was opened: an enclosing block's instance, the instance passed, the reach of an argument or of a capture. Reaches do not change, so none of them contains I. By P the result does not reach I. Every other value live after the exit was defined before the block, by scope (validation in the compiler, `operand_outside_its_block` in the contract), and so does not reach I. Suspended callers hold only values defined before I was opened. By E no activation that is still running or suspended was called through a closure in I: such an activation began while the block was open and has ended. By O no object outside I refers into I. Nothing refers into I when it is left, and safety holds after the step.

*A scoped call.* The VM opens an instance, places the resource in it and calls the callback with the resource at a parameter marked `local`. Inside, the resource is a strict origin. When the callback returns, its result does not reach the instance (no result position of the callback type is marked `local`, and a result that holds the resource borrows from it), the heap does not (O), and everything the callback allocated in scratch lies in blocks it has left or in the instance itself. The VM then releases the resource and leaves the instance as a block is left. The cleanup record that does so lies below the callback's frame, so a call in the last position of the callback does not remove it (design section 13). This holds for a capability exactly as for a loaned view, because a capability has a reach.

*A tail call.* A call inside a `region` block is not a tail call (design section 5), so a frame is replaced only when no block of it is open, and the argument values have reaches fixed before. The callee's closure object is not in an instance of the replaced frame, for the same reason, so E holds.

*A send.* The message is copied in one step (design section 12). No reference crosses.

*The deadline of a scope passes.* The resource is not reclaimed under a live borrower. The engine ends the process at a step boundary first, or, when a native operation is using the block, waits for it to return (design section 13). So an expiry is the end of the process, and no step of a running program sees a resource that has gone.

*Preemption, collection, a fault, the end of the process.* A pause changes nothing. The collector moves heap objects and updates the references to them; scratch does not move and no reach changes. A fault ends the process with all its instances.

### What each rule contributes

| Rule | Used for |
|---|---|
| The innermost rule | T, and through it O for region objects; it states in the source what the bump stack does physically |
| A region name is in scope only in its function | T inside closures and partial applications |
| Rule 1, allocation | O for heap objects; P for an allocation |
| Rule 2, closures | O for heap closures; P for a closure; G for the environment; one place for a recursive group |
| Rule 3, direct calls | P across a call; G for parameters |
| Rule 4, indirect calls | The same when the callee is unknown, with type equality |
| Rule 5, leaving a scope | Safety when a block is left; the form of a summary |
| Rule 6, mutation | That reach does not change; O for mutable fields |
| Rule 7, sending | Nothing: a send is a call whose parameter is marked `local` |
| Rule 8, types and signatures | That the check is per instance; declared summaries; what is assumed of native code |
| One definition per value | That the case analysis is complete |
| Leaves and the one expansion | P per component, with no rule for aggregates; that a position means the same leaf on both sides of a call and of a signature |
| One function value, one type | That a closure is called only at the type it was checked against |
| Scope | That only the block's result is live when a block is left; E |
| One predicate for borrowing types | That every value with a reach has a provenance, a capability inside a flat datatype included |

### Where the argument is informal

- The steps are named by the definitions of the core program. No operational semantics of the core program is written down, and nothing here is machine checked.
- Type soundness of the core language, with marks as part of types, invariant mutable containers and the value restriction, is assumed, and so is the type checker's scope rule for region names.
- The summary of a native function is an assumption with five parts. The tests of the Basis are the evidence for it.
- The rewrites that produce the core program are assumed to preserve the meaning of the typed tree. The evaluator's dynamic check is the test of that.
- Lowering after the verdict is assumed to keep the three properties of [After the verdict](#after-the-verdict) and to compute the values the core program computes.
- That a recursive group is not visible before it is complete, and that a cleanup record is not removed by a tail call, are obligations on gates G4 and G3.
- Environment and datatype values are each one origin. That is a loss of precision, in the safe direction.

## Concurrency and failure

The check is a pure function of the core program, made when the program is compiled. It has no concurrency and no state.

At run time the rules assume nothing about scheduling. Preemption at any step and a collection at any reservation are steps of the induction above and change no reach. The expiry of a scope ends the borrower before its resource is reclaimed, or waits for the bounded native operation that uses it. A fault ends the process and releases every region with it, so no partly left block is ever observed.

## Costs

| Operation | Cost |
|---|---|
| A call of a known function with all its arguments | One direct call. No closure is built for the call; what the function itself allocates is its own. |
| A use of a closed known function of `n` arguments with `k` of them, `k` at least 1 | One heap closure at once, and one more for each further argument but the last: `n - k` in all. |
| The name alone of a closed known function | `n - 1` heap closures as the arguments arrive. None when `n` is 1: the closure captures nothing and is an image constant. |
| The same uses of a nested function that uses variables of its enclosing function | Decided by question 1. If such a function never builds a closure by itself, its `fn` captures those variables: `n - k` heap closures with `k` at least 1, and `n` for the name alone, so `List.map f xs` builds one. |
| A `fn` given directly to a combinator of `Result` or `Option` | No closure. |
| The check | One count of the leaves of each type, with nothing expanded over 256 leaves; one validation pass over the core program; one fixpoint over its definitions. No pass over source or over types beyond that. |

"Closed" means that the function uses no variable of an enclosing function. The first five rows are counted by tests (below). Host compile time is not a target (the working agreement prefers the simplest correct design on the host), but the leaf bound keeps a short program from asking for unbounded work.

## Refusals

Diagnostics the user sees. Each names the value, the operation that retains it and the origin that makes it local, as design section 5 requires.

| Program | Diagnostic says |
|---|---|
| A known function used one argument at a time where the type marks that argument `local` | The use builds a heap closure that holds the argument; call with all arguments, or write the `fn` with `at r` |
| A partial application that holds a local value | As any heap closure that captures a local value; write the `fn` with `at r` |
| A region name used in a `fn` or in a nested `fun`, or supplied to a function that is not given all its arguments | From the type checker: the region belongs to the enclosing function and a closure cannot hold it; pass the region at the call that allocates, or call with all arguments |
| A capability stored, captured by a heap closure, passed to a retaining parameter or returned from its callback, alone or inside a datatype | The rule broken, with "the writer of this callback" as the origin |
| A result component that leaves a block and borrows from it | The component and the argument it borrows from |
| An implementation whose result borrows from an argument marked `local`, ascribed a signature that leaves that result position unmarked | The function, the component of the implementation's result type, and the argument |
| Two function types with different marks where one type is required | From the type checker: both types, and the position where they differ |
| A type of more than 256 leaves | The type, the binding and the count; declare a datatype for the group, which is one leaf |

Failures that are not about the user's program:

| Failure | Result |
|---|---|
| The core program fails validation | Compiler error: the binder and the validation rule |
| The lowered program does not keep placement, extent or frame replacement | Compiler error: the instruction and the rule |
| An integrity finding on printed facts | A failing test in the suite; never seen by a user |

## Review programs

Each program below has one verdict, which does not depend on a question put to the owner. The programs whose verdict a question decides are listed with the [questions](#questions-for-the-owner).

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

Round 2, N03; L2 of the review.

```sml
fun copy r x = Bytes.copyIn (r, x)
fun choose x y = x
```

`copy r input` and `(copy r) input` are one call each and are accepted. In `let val k = copy r in k input end` the use `copy r` stands for `fn x => copy r x`, which names the region `r` inside a `fn`: rejected by the type checker, whether or not `k` is called at once. `copy` passed as a value is rejected the same way.

With `tmp` in region `r`, `choose tmp` is `fn y => choose tmp y`, a heap closure that captures `tmp`: rejected by rule 2 (`heap_closure_captures_local`). `val k : bytes -> local bytes = (fn y => choose tmp y) at r` is a region closure and is accepted: its result borrows from a captured local value and its type marks the result. `k outer` is a direct call, and its result has the provenance of what `k` captured, so it may not leave `r`. The same binding with no type written is decided by question 3.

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

The verdict is the same for `val p = swap (outer, tmp)` followed by `#2 p`, and for `val args = (outer, tmp)` followed by `swap args` (round 2, N01): a tuple bound to a name is its leaves. Through a function type `local bytes * local bytes -> local bytes * local bytes` both results borrow from both arguments and `keep` is rejected (`block_result_borrows_block`), as an indirect call should be.

A datatype is one value, which is the documented limit:

```sml
datatype pair = P of u32 array * u32 array

fun swapP (P (x, y)) = P (y, x)

fun keepP outer =
  region r limit 128 in
    let
      val tmp = Array.newIn (r, 4, 0w0 : u32)
      val P (_, a) = swapP (P (outer, tmp))
    in
      a
    end
  end
```

`pair` is flat: one constructor and two reference slots. `P (outer, tmp)` is a join of its fields, the result of `swapP` borrows from its one parameter, and `a` has the provenance of the whole: `keepP` is rejected (`block_result_borrows_block`). `datatype pair = P of bytes * bytes` would not show this: it has six payload slots and is boxed, and building it in the heap with `tmp` is rejected first, by rule 1.

### Thunk

Round 2, N02. To be rejected.

```sml
datatype thunk = Thunk of (unit -> bytes)
…
  val tmp = Bytes.copyIn (r, input)
  val f = (fn () => tmp) at r
  val packed = Thunk f
```

`Thunk f` requires `f : unit -> bytes`, with an unmarked result. Unification makes that the one type of the `fn`. Its result borrows from an environment that holds a local value, and the type does not mark the result: rejected where the closure is built (`fn_use_result_borrows`). If `f` is annotated `unit -> local bytes`, `Thunk f` is a type error. No check at the constructor is involved.

### The closure call without its environment

Round 2, F04. The facts of `reject_r1_closure_returns_capture` with `call_env` removed: the callee is the code of a closure, so the call fails `call_env`, and no verdict is read.

### A writer

Round 3, C4; C1 of the review. Inside `Tx.send (tx, done, fn w => …)`, `w` is a parameter marked `local`.

| In the callback | Verdict |
|---|---|
| `Buffer.buildInto (w, <<…>>)` | Accepted: the parameter of `buildInto` is marked `local` |
| `cell := w` | Rejected by rule 6 (`local_in_mutable_field`) |
| `saved := SOME w`, with `saved : writer option ref` | Rejected by rule 6: `writer option` borrows, and `SOME w` has the provenance of `w` |
| `fn () => Buffer.written w` | Rejected by rule 2 (`heap_closure_captures_local`) |
| `fn w => Err w` as the callback | Rejected by rule 4 (`fn_use_result_borrows`): the callback's result type is `(unit, writer) result`, which borrows, its result position is unmarked, and the result borrows from the parameter marked `local` |

None of this depends on how a writer is represented, and each row is tested with a writer held as a scalar and as a reference. `fn w => w` is not a test of confinement: it has the wrong result type whatever the rules say.

### pack

H1 of the review. The ascription is to be rejected.

```sml
structure M :> sig
  type t
  val pack : local bytes -> t
  val get : t -> bytes
end = struct
  type t = int * bytes
  fun pack x = (0, x)
  fun get (_, x) = x
end

fun escape input =
  let
    val a = region r limit 128 in M.pack (Bytes.copyIn (r, input)) end
  in
    M.get a
  end
```

The expansion of `local bytes -> t` has parameter position 1, marked, and result positions 1, an `int`, and 2, a `bytes`, both unmarked: no mark is written on `t`. The summary of `pack` has result 2 borrowing from parameter 1. Ascription rejects it (`fn_use_result_borrows`, at result position 2). `escape` has no finding of its own.

With `val pack : local bytes -> local t` the mark applies to both leaves of `t`, the ascription passes, result 2 of `M.pack` borrows from its argument, and `escape` is rejected where `a` leaves the block (`block_result_borrows_block`).

The same pair of verdicts holds with `type t = unit * bytes`, where the `bytes` is result position 1, and with `type t = {a : bytes, b : bytes}` and `fun pack x = {a = x, b = x}`, where the unmarked signature gives one finding for each of the two positions.

### A call through another type

H2 of the review. The facts of `reject_r1_higher_order`, with the parameter `f` of `apply` given a function type whose result is unmarked while the closure passed to it is built at a type whose result is marked: the argument and the parameter are not of one function type, so the set fails `function_type_differs` and no verdict is read. No source program prints these facts, because the type checker refuses the call of `apply`; in the compiler the same mismatch, built through the unvalidated constructor, fails validation.

### Count

H3 of the review. To be accepted.

```sml
datatype t = Count of int | Both of int * int ref

fun make n = Count n
```

`t` is flat and borrows, because `Both` holds a ref. `Count n` is built from an `int` alone, so its definition is `standalone`: it has no provenance and no reach, and `make` returns a global value. `Both (n, cell)` is a `flow` from `cell`.

### use and demo

H5 of the review. To be accepted, whatever lowering then does.

```sml
fun use (f : bytes -> bytes, x : bytes) =
  region r limit 64 in
    let
      val y = f x
      val get : unit -> bytes = (fn () => y) at r
    in
      get ()
    end
  end

fun demo x = use (fn z => z, x)
```

In the core program `f x` is a call through `bytes -> bytes`. Its parameter is unmarked, so `use` retains `x`, and `y` is the result at an unmarked position and is global. `get` captures a global value and fits `unit -> bytes`. `demo` retains its `x`. No finding.

If `use` is inlined into `demo` and the call of `f` becomes a direct call of the identity, the rules read differently: the call retains nothing, `y` borrows from `x`, which is an open origin, and `get` returns it through an unmarked result (`fn_use_result_borrows`). The lowered program is as safe as the core program: every caller of `demo` still passes a global `x`, by the summary on which they were checked. This is why the rules are not rerun after lowering.

### id

H7 of the review.

```sml
val id : bytes -> bytes = fn x => x
…
  val v = id tmp        (* tmp lies in region r *)
```

`id` is a known function. `id tmp` is a direct call, checked with the summary: nothing is retained, and `v` has the provenance of `tmp`. Accepted, and `v` may not leave `r`. With `val g = id`, `g` is a function value of type `bytes -> bytes`, `g tmp` is a call through that type, and it is rejected: a local argument at an unmarked parameter (`local_argument_retained`).

### A closure that stores one capture and reads another

Round 2, N04: `(fn () => (saved := globalBanner; inspect tmp)) at r`. Rejected: the environment is one origin, the body retains it, so every capture must be global and `tmp` is not. The rejection is sound and conservative, and it is the limit design section 5 accepts for 0.1. An environment slot per capture would accept it; that is recorded as an idea in the tracker items.

### A pair of pairs

M5 of the review. To be rejected, in bounded time.

```sml
val a = (x, x)
val b = (a, a)
…                (* thirty bindings *)
```

The type of the thirtieth binding has 2^30 leaves. The count of each binding is the sum of two counts already known, taken with checked arithmetic. The eighth has 256 leaves and is accepted; the ninth has 512, and the diagnostic is given there. No leaf of that type is ever made.

## Changes to spec/locality

A separate item aligns the specification once, after the owner's answers. It makes these changes.

**Schema.** As in [Rows](#rows): results, block results, returns and type results by position; `env` and `capture` by slot; `standalone`; `type_region`; `store` as a site; `scoped` for `loan`; `native` and `ascribed` for `declared` and `use_at`; a type on `closure`; `function`; `indirect` without a type; `send`, `env_read` and `capture_region` removed. Every row that names a value, a block, a region or a call names it together with its function, as `param` and `return` do, so that one of another function is a `Dangling` finding. That covers the three relations the tracker names and the ten others listed above. Every definition relation but `flow` is keyed by its value.

**Rules.**

- Summaries by result position: `borrows(fn, result, index)`, `borrows_env(fn, result)`, `borrows_region(fn, result)`, and the provenance of each `call_result` from the borrow set of its position.
- An indirect result by position, with the marks of the target's function type: a `type_result` marked `local` borrows from every argument at a marked position, from the target and from the region.
- `local_borrow` and `fn_use_result_borrows` by result position, for each `closure` and each `ascribed` row, without the exception for loan types. `fn_use_retains_local_param` for the same rows.
- The integrity constraints of [What gives a set of rows its integrity](#what-gives-a-set-of-rows-its-integrity). The README says which labels are integrity findings; a set of facts with one has no verdict.
- Removed: `captured_region`, the second rule of `region_origin`, the exception for a captured region in `region_not_innermost`, `closure_captures_region`, `block_result_borrows_nested_block`, `result_borrows_block`, `loan_result_not_global`. Renamed: `loan_view_not_local` to `scoped_resource_not_local`.

**Three suites.** The cases divide by what they are a test of.

1. *Source cases.* Each is a source program that the type checker accepts, the facts of its core program, and its findings. These are what M6.5 runs through the compiler and the evaluator.
2. *Integrity cases.* Each is a source case with one edit to its facts, and the complete list of findings. No source program prints them.
3. *Cases of the type checker and of validation.* A region name out of scope, two types with different marks, an unsendable type, and an ill-formed core program are refused before any facts exist. They are tests of M6.2, M6.4 and M5.4 and are not in `spec/locality`. `reject_r2_closure_captures_region_name` moves here.

**Sources to correct.** The sources of the present cases are comments, and several are not programs of the language. `accept_region_points_at_heap` and `reject_heap_object_holds_region_value` treat a tuple as a heap object; `accept_inner_points_at_outer`, `reject_inner_object_leaves_both_blocks` and others apply `at` to a tuple, which design section 5 rejects; the mutual-recursion cases use a top-level mutable ref, which the language does not have; and the two `reject_guard_*` cases have no source at all. The first three kinds are rewritten with a boxed datatype in place of the tuple and a ref owned by the process in place of the global one. The guard cases become integrity cases. A region closure whose result may be local, as in `reject_r1_closure_returns_capture`, is given a written type, so that the verdict of its case does not wait for question 3.

**Source cases that accept.**

- `keep` with `swap`; the same with the pair bound to a name; a join of two pairs by component.
- `lengthLater tmp ()` with a local `tmp`; `delay` alone.
- `lengthLater` as a value at `bytes -> (unit -> int)`.
- `val k : bytes -> local bytes = (fn y => choose tmp y) at r`, called directly inside `r`.
- A writer used inside its callback.
- `send` of a local value as a call of a native function (replaces the `send` row of `accept_send_local`).
- `make` with `Count n`.
- `use` and `demo`.
- `id tmp` with `val id : bytes -> bytes = fn x => x`.
- `pack` ascribed `local bytes -> local t`, and a client that keeps the result inside its block.
- A call that passes its innermost region to a native function of type `region -> int`.

**Source cases that reject.**

- `lengthLater` as a value at `local bytes -> (unit -> int)`: `heap_closure_captures_local`.
- `choose tmp`: `heap_closure_captures_local`.
- `swap` called through a function type whose positions are all marked: `block_result_borrows_block`.
- `keepP`, the pair as a flat datatype: `block_result_borrows_block`.
- A writer stored in a ref; stored as `SOME w`; captured by a heap closure; returned as `Err w`.
- `pack` ascribed `local bytes -> t`: `fn_use_result_borrows` at result position 2. With the record of two fields: one finding at each position.
- `pack` ascribed `local bytes -> local t`, and `escape`: `block_result_borrows_block`.
- `g tmp` with `val g = id`: `local_argument_retained`.
- A call that passes an outer region to a native function of type `region -> int`: `region_not_innermost`.
- A scoped callback type with a result position marked `local`: `scoped_result_local`.

**Integrity cases.** Each asserts the complete list of findings, written in the test as the existing `db.with` test writes its edit. The lists below are derived by hand from the contract; the alignment confirms each or records the difference as a finding of the specification.

| Edit | Complete findings |
|---|---|
| `call_env` removed from `reject_r1_closure_returns_capture` | `call_env` |
| `call_env` removed from a direct call of a closure that captures only an integer | `call_env` |
| One `capture` removed from a closure of an accepted case | `captures` |
| `call_region` removed from a call of a function that allocates in its region parameter | `call_region` |
| One `call_arg` removed | `call_args` |
| `direct` removed from a call | `call_target` |
| The only `flow` into a value removed | `value_undefined` |
| The allocation row removed from a closure | `value_undefined` |
| `flow(x, x)` as the only definition of `x` | `value_defined_by_itself` |
| A `call_result` moved to a position the callee does not return | `call_results` |
| A value given a second definition of another kind | `value_defined_twice` |
| A value named by the `call_result` of two calls | `Duplicate` |
| The `ascribed` row of `pack` removed | `call_args`, `call_results`: the function the client calls has no positions |
| The type of `f` in `apply` changed, in `reject_r1_higher_order` | `function_type_differs` |
| Two blocks each stated `within` the other | `blocks_nest_in_a_cycle`, once for each block |
| A value of another function as a `call_arg`, as the `value` of a `block_result`, as its `out`; a block of another function in a `within`; a region of another function in a `region_alloc` | `Dangling`, one test each (the refactoring leftovers, and the facts of a captured region) |
| `within` removed from a projection of a value that lies in a block | `operand_outside_its_block` |
| `within` removed from a region allocation that has no parts | `region_not_innermost` |
| A call that lies outside a block given an argument that lies inside it | `operand_outside_its_block` |
| The result of a block stated as a value of a block nested in it; a `return` of a value that lies in a block (the two `reject_guard_*` cases) | `operand_outside_its_block`, one test each |
| One branch of a join removed; one store removed; the one `part` of an allocation removed; the `scoped` row of a callback type removed; the type of a function value changed where it is taken out of a datatype | No finding: the result is another program. The test states this, so that the limit of the contract is on record. |

A closure row cannot lose its type alone, so there is no edit for it.

**README.** The schema and the rules table follow the above. "No scoping" leaves the list of abstractions; "No types" narrows to "the facts carry the function type of a function value and no other type; type agreement is validated in the compiler". The row for "A region is not a value" says that the rule is the type checker's. The findings N1, N2 and N3 close: design section 5 says which environments rule 4 counts, that a closure's captures include itself, and that an escape is reported once for each block. The findings of this gate are added: absence meant global; operands were not tied to a function; scope was assumed; a result was one value; a function value was not tied to the type it is called at; an illegal capture of a region was stated in order to be rejected; the facts were described as coming after closure conversion; the sources of several cases were not programs of the language.

## Tests M5 and M6 derive

Each test is paired with a seeded fault that it must catch. The seed is planted in the code under test, the test is seen to fail, and the seed is removed.

| Test | Passing case | Seeded fault it catches |
|---|---|---|
| Closure counts (M5.4) | The rows of [Costs](#costs): a call with all arguments allocates nothing; `choose a` allocates one heap closure; `List.map f xs` with a closed `f` of one argument allocates none; `Option.map (fn x => …) v` allocates none | The intermediate closure built on a call with all arguments: one allocation where none is allowed |
| Where an application ends (M5.4) | `(choose a) b` is one call and allocates nothing; `let val k = choose a in k b end` allocates one heap closure | Parentheses taken to end an application: `(choose a) b` allocates a closure |
| Rewrites agree with the evaluator (M5.4) | Programs with partial applications and with names used as values give the evaluator's results, with arguments evaluated left to right and once | Arguments of a partial application evaluated when the closure is called: an effect is seen twice or late |
| Leaf bound (M5.4) | Thirty bindings `val b = (a, a)` are rejected with the diagnostic, within the time and memory limit of the test | The count taken after expansion: the limit of the test is exceeded |
| Validation (M5.4, extended in M6) | The core program of every test program validates | One ill-formed core program for each rule, built through the unvalidated constructor: a use outside its block; a region of another function; an operand of another type, among them a function value called at a type with other marks; a `fn` with a capture left out; a call with a leaf left out |
| The checker cannot read an unvalidated program (M5.4) | The compiler builds | A negative compile test: a call of the checker on the unvalidated type does not compile |
| Region names (M6.2) | `copy r input`, `(copy r) input` and a `fn` that takes a region parameter are accepted. A `fn` that names a region of its context, `let val k = copy r in k input end` and `copy` passed as a value are each rejected with the type checker's diagnostic | The scope rule not applied to the `fn` that a partial application stands for: `let val k = copy r in k input end` reaches validation, which fails with a compiler error where the diagnostic is due |
| Matrix (M6.5) | The compiler's findings on every source case equal the findings of `spec/locality` on the facts the compiler prints for it, and both equal the findings the case expects | Each rule disabled in the compiler's checker in turn: a named reject case is accepted |
| Integrity of printed facts (M6.6) | No integrity finding on the facts printed for the matrix and for generated programs | The printer made to skip `call_env`, then `capture`, then `call_region`, then a call with no operand of a borrowing type: the constraint of that name fires, and for the last the case that passes an outer region to `region -> int` is accepted |
| Curried use (M6.5) | `lengthLater tmp ()` and `delay` alone are accepted | `run` checked with the summary of `lengthLater` in place of the rewrite: `run` is accepted |
| Known functions (M6.5) | `id tmp` is accepted and `v` is local to `r` | A binding with a written type called through the type: `id tmp` is rejected |
| Components (M6.5) | `keep` with `swap`, in its three spellings | One borrow set for the whole result: `keep` is rejected. Position matched to position: with `fun pick (x, y) = (x, x)`, the `a` of `val (_, a) = pick (tmp, outer)` leaves the region of `tmp` |
| Positions through an abstract type (M6.4) | `pack` ascribed `local bytes -> local t` passes, with `t` a pair with a leading `int`, a pair with a leading `unit`, and a record of two byte strings | The result of a signature numbered from its written type: `pack` ascribed `local bytes -> t` passes, `escape` is accepted, and the evaluator reports the use of `a` after the block |
| Marks at depth (M6.2, M6.4) | Through each of a datatype field, an `option`, a ref, an array, a returned closure, a polymorphic identity, an abstract type and a signature, a function value with equal marks passes and one with other marks is a type error | Mark comparison skipped under one type constructor: `Thunk f` with `f : unit -> local bytes` type checks |
| Flat values (M6.5) | `make` is accepted and prints `Count n` as `standalone`; `Bytes.copyIn` prints as one `region_alloc` and no call | A flat construction with no field of a borrowing type printed with no definition: `value_undefined`. An allocating Basis function printed as a call as well: `value_defined_twice` |
| Capabilities (M6.5, with the test scoped call of M6.10 and the test writer of M7) | The rows of [A writer](#a-writer), each with the test writer represented as a scalar and as a reference | Classing by slot kind: with the scalar writer, `saved := SOME w` and `fn w => Err w` are accepted |
| Native summaries (M6.5) | For each Basis primitive with a parameter or a result of a borrowing type: a program that relies on each of its marks is accepted, and one that needs the opposite mark is rejected | `Bytes.slice` declared with an unmarked result in a test Basis: a block that returns a slice of its own allocation is accepted, and the evaluator reports the use of the slice after the block |
| Dynamic lifetime check (M6.3) | No generated program that the checker accepts faults in the evaluator. An operation counts when an operand is a reference, a view or a capability of an instance that has ended, whether or not the operation reads through it: the length of a dead view counts | The checker run with rule 5 disabled accepts `reject_block_returns_own_slice`, and the evaluator reports the use after the block. The same for one executable reject case of each rule, so that the dynamic check is seen to fire |
| Lowering keeps placement, extent and frame replacement (M6.6; decided by question 4) | Every test program validates after lowering, with every optimization off and on; `use` and `demo` among them | Four lowering faults, each caught by the rule named: an allocation's destination changed from scratch to the heap and back (destination of its site); an allocation of `outer` moved below the entry of `inner` (innermost); a region exit moved above a use of a value of the region (leaves only through the exit); a tail call selected inside a block (no tail call under an open region) |
| `at` with no object | Decided by question 2 | |

The matrix test needs the source of each case as a file the compiler reads, and the corrected sources of [Changes to spec/locality](#changes-to-speclocality).

## Where the design records this

| Place | Content |
|---|---|
| Section 5, opening | The rules are checked on the core program; the scope of region names is a typing rule; pointer to this note. |
| Section 5, Placing an allocation | `at` applies to a constructor of a boxed datatype, `ref` and `fn`. A bit builder reaches a region through a build function (owner's decision at gate G9). A region name is in scope only in the function body that binds it, and where an application ends. |
| Section 5, What a value may borrow from | The one predicate for borrowing types; capabilities, also inside a flat datatype. Leaves and the expansion, through abstract types and type parameters. Result positions. The environment as one origin, a closure among its own captures, recursive groups. Borrow sets by result position. Marks as part of types, and the two places a summary meets a type. Known functions are called directly. `send` as a marked parameter. Ascription leaf by leaf. Basis functions that allocate, and what the marks of a native function assume. Rows of the verdict table. |
| Section 5, What the rules are checked on | The four properties, the leaf bound, validation, the integrity of the facts and what it does not establish, and what lowering keeps after the verdict. |
| Section 5, A loan is a region | Every scoped operation; a writer; the two properties checked on the interface. |
| Section 6, Slots; References and views | The component order numbers positions, and `unit` is none. A slot's kind says nothing about lifetime, for a flat datatype that holds a capability as for the capability. |
| Section 8, Pipeline | The core program, the leaf bound, validation and the verdict in step 3; the validation of the lowered program in step 4, after tail calls are selected. |
| Section 18 | What `spec/locality` is normative for and what it lacks until aligned; what integrity establishes and what it cannot; the soundness argument; the validation of the lowered program among the checks; adversarial cases. |
| Section 20, G5 row | What the gate settles, with a pointer to this note. |

Step 4 of section 8 states the validation of the lowered program, which is the recommended answer to question 4. A recheck with the rules of the verdict cannot be stated there under any answer, because a correct lowering can fail it ([use and demo](#use-and-demo)). If the owner answers otherwise, that step and the paragraph "After the verdict" of section 5 change with the answer.

Not edited with this note: section 4, whose sentence on partial application stands and whose treatment of a nested `fun` waits for question 1; the clause of section 5 on `at` and constructors, which waits for question 2; the mark of a position that nothing determines, which waits for question 3; section 12, which should say that a type that holds a capability is not sendable; Appendix A.

## What other gates own

- **G4.** The layout of a closure and the representation of a recursive group. Locality needs three things of it: the fields of a closure are the environment slots of its code; the members of a group are placed together; and no member is a value of the program or an object the collector sees before every capture of every member is written. Whatever the representation, the facts give each member a capture for each member it mentions.
- **G3 and G4.** The frame record of a scoped call and its cleanup record, and the boundary that keeps a tail call in the callback from removing the record.
- **G9.** The writer interface. Its note relies on this one for "no stale alias can write later", and its signatures mark the writer parameter `local`, which is what the argument here needs.
- **G7b.** Generation checks on handles, as the dynamic line behind a capability. Bounds, owner generations and the masking of surrounding bits of a view are not established by locality.
- **G6.** The definition of a sendable type. It must exclude a type that holds a capability at any depth, through abbreviations, abstract types and flat datatypes: a scalar representation gives no right to be sent. The limits of design section 12 on encoded and decoded size are the engine's and do not depend on the `send` relation that the facts lose.
- **The gate for untrusted images** (design section 18). The argument here is about what the compiler accepts. The verifier and loader of design section 10 do not establish it, and only trusted builds are admitted until a verifier enforces region lifetimes and capability identity by itself.

## Questions for the owner

These are forks of the language or of its checks. Each has options, a recommendation and the evidence of the review. Each parks only the slice named.

1. **Does a `fun` that uses variables of an enclosing function build a closure?** Design section 8 says "lift closed functions and closure-convert the rest", so a nested `fun` that mentions a local variable is a heap closure built at its declaration. Rule 2 then rejects the common helper

   ```sml
   fun checksum (frame : local bytes) =
     let fun loop (i, acc) = if i = Bytes.length frame then acc
                             else loop (i + 1, acc + Bytes.sub (frame, i))
     in loop (0, 0) end
   ```

   because `loop` captures `frame`, and `@noheap` reports the closure.

   Options: (a) as the text stands: the closure is built at the declaration, and the programmer passes `frame` as a parameter; (b) a `fun` never builds a closure: the variables it uses become parameters, added to the declaration and to every call before the check, through a group of mutually recursive functions as far as their calls reach, and a use of its name as a value is a `fn` like any other, which captures them.

   The two options accept different programs, and neither accepts all that the other does (M4 of the review).

   | Program | (a) | (b) |
   |---|---|---|
   | `checksum` | Rejected: the heap closure of `loop` captures the local `frame` | Accepted, and `@noheap` |
   | `fun example x = let fun h () = x in region r limit 64 in let val k : unit -> bytes = (fn () => h ()) at r in k () end end end` | Accepted: the closure of `h` makes `example` retain `x`, so `k` captures a global closure | Rejected (`fn_use_result_borrows`): `k` captures `x`, which has an open origin, and returns it through an unmarked result. With `unit -> local bytes` it is accepted, and `example` no longer retains `x` |

   Recommendation: (b), which the review also favors "for predictable allocation and the `checksum` helper". The rule is one sentence: a closure is built only by a `fn` expression and by a use of a function without all its arguments. A rejection is reported at the use that builds the closure and not at a declaration far from it. The core program has one kind of closure, a function value with a type. The costs: lifting becomes part of the language definition; a nested function used as a value builds its closure at each use, one for `List.map f xs`, which the placement report shows; and a program of the second kind above must write the `local` mark that (a) lets it leave out. A region name stays out of scope in a nested function under either option. *Parks:* the treatment of nested functions in M5.4, and the fourth row of [Costs](#costs). Under (a) the core program has a second kind of closure, built by a `fun`, which needs its own row and type in the contract.

2. **What is `C e at r` when `C` builds no object?** Round 3, C3: `Sentinel () at r` for `datatype t = Sentinel of unit | More of t` names an image singleton, and a constructor of a flat datatype builds no object either. Design section 5 says `at` allocates and that an explicit allocation is never removed.

   Options: (a) an error, decided on each monomorphic instance, that says the value has no storage of its own and needs no placement; (b) accepted, allocates nothing, and the value still has the origin of `r`; (c) accepted, allocates nothing, and adds no origin.

   Recommendation: (a), which the review also chooses ("reject explicit placement of something with no independently allocated storage"). It is the rule section 5 already has for a tuple, it keeps "the bytes a region uses are exactly the documented sizes of its explicit allocations" true, and under (b) or (c) a written `at` silently does nothing. Its cost is that a polymorphic function with `at` on a constructor can be valid at one instance and an error at another, reported with the instance. Under any option, the advice in section 5, "To place a group of values, declare a datatype for it", is wrong for a small group: `datatype pair = P of u32 array * u32 array` is flat (design section 6) and builds no object. The sentence should say that a value that fits in slots needs no placement. *Parks:* that clause of section 5 and its negative test.

3. **What mark has a position that nothing written determines?** Marks are inferred by unification, a known function is called directly whatever its type, and a `val` binds one value with one type ([Marks at every depth](#marks-at-every-depth)). What is left is a mark that unification has not fixed when a top-level declaration has been checked: the marks of `f` in `fun apply (f, x) = f x`, and of `k` in `val k = (fn y => choose tmp y) at r`. The review (H7) shows that the choice changes verdicts, that generalizing such a mark only moves the choice to each use, and that a use which is a direct call fixes nothing.

   Options:

   - (a) *Unmarked.* An undetermined position is unmarked, so `local` appears in a type only where it is written or unified with a written mark. A `fn` whose result may be local must have the mark written, or it is rejected where it is built.
   - (b) *Unmarked, and generalized in `fun`.* In a `fun` declaration the undetermined marks of a parameter of function type are generalized with the type variables, each call chooses them by unification with its argument, and each choice is an instance checked by itself (rule 8); the instances share code. A mark that is still undetermined, at a `val`, in an expression or at a call, is unmarked.
   - (c) *The type every function fits.* An undetermined parameter position is unmarked and an undetermined result position is marked `local`. No function is rejected against such a type: an unmarked parameter may be retained, and a marked result may borrow. A call through it passes global arguments only, and its result is as local as the closure called.

   | Program | (a) | (b) | (c) |
   |---|---|---|---|
   | `val k = (fn y => choose tmp y) at r`, with `tmp` in `r`, and `k outer` used inside `r` | Rejected (`fn_use_result_borrows`); the diagnostic asks for a written type with `local` on the result | Rejected, as (a): a `val` is not generalized | Accepted: the result of `k` is marked `local` |
   | `fun twice (f, x) = f (f x)` and `fun run (g : bytes -> bytes, v) = twice (g, v)`, which use no region | Accepted | Accepted | Type error: `f` is inferred as `'a -> local 'a` and `g` is written `bytes -> bytes` |
   | `fun apply (f, x) = f x`, and `apply (fn (y : local bytes) => Bytes.length y, tmp)` with a local `tmp` | Type error: the parameter of `f` is unmarked and the argument's is marked | Accepted: the instance of `apply` whose `f` has a `local` parameter does not retain `x` | Type error, as (a) |

   Recommendation: (a) for 0.1, with (b) as later work if the Basis and the examples show higher-order functions written twice. A written arrow with no `local` is unmarked, so an inferred arrow with no evidence has to be unmarked as well, or the two do not unify: the second row is a program with no region in it that (c) refuses. (a) needs no mark variable in a type scheme and no instance per choice of marks, and every program it accepts is accepted under (b). Its cost is the first row. Design section 5 asks of such a closure only that it be written with `at r`; under (a) and (b) its type must also be written when its result may be local, and that is a rejection the owner accepts by choosing either. The review favors generalization, refined so that it is deterministic and respects the value restriction. (b) is that refinement, restricted to `fun`, which builds nothing and so can have instances at no cost. Its gain over (a) is the third row: a higher-order function that serves both a callback that retains its argument and a caller that passes a local one. Under (a) such a function writes the marks of its parameter, `fun apply (f : local 'a -> 'b, x : local 'a)`, and its callers then write none. Soundness does not depend on the answer. *Parks:* the defaulting of marks in M6.2; the unannotated binding of `k`; and, in the corrected case sources, the written types of region closures whose result may be local, which only (c) lets them leave out.

4. **What checks lowering, after the verdict?** Plan M6.6 builds "the same locality check on SSA after lowering". The review shows that such a check cannot be specified, and that the alternative of checking nothing rests on an experiment that cannot carry it.

   - H5: a correct lowering can fail the source rules. The two fact sets of [use and demo](#use-and-demo), one with the call through a type and one with the direct call, give no finding and `fn_use_result_borrows` on `spec/locality` as it stands.
   - H6: scratch poisoning does not see every escape. A view is an owner, an offset and a length, so `Bytes.length s` of a view that outlived its region returns the right number without reading scratch. A later allocation can overwrite the poison with valid data. An allocation placed in the wrong region and consumed before either exit gives identical output. Three seeded faults that are caught show that those three are caught.

   Options: (a) validate the lowered program for placement, extent and frame replacement, as [After the verdict](#after-the-verdict) specifies: five rules read by position, after tail calls are selected, with the differential suite and scratch poisoning as the evidence for what they do not cover; (b) no static check after the verdict, and the differential suite with poisoning alone; (c) the source rules rerun with the summaries of the core program taken as declared, which needs a second calculus and its own soundness argument.

   Recommendation: (a). It checks on every path of every program what lowering itself decides, the destination of an allocation, the extent of a region and the replacement of a frame, and nothing that the verdict already settled. It is smaller than the recheck it replaces: no printer from SSA, no fixpoint, no second run of the specification. The seeded lowering faults are the tests that the validation fires, not a criterion for dropping it. Against (a): it binds the optimizer to treat a region entry and exit as a barrier for values of borrowing types. (b) removes a protection the design promises and rests on evidence H6 shows to be thin, so it is the owner's to choose. *Parks:* the second half of M6.6. Design sections 5 and 8 state (a): a recheck with the rules of the verdict cannot be stated there under any answer, and (a) is the form of the promised check that holds.

**Decisions the owner may treat as forks.** The note settles these, and each changes what a user may write or read.

- A call of a name bound by `val` to a `fn` is a direct call whatever type is written for the name, and not only when no type is expected of the binding. This accepts more: `id tmp` in [id](#id).
- An alias `val g = f` of a known function is a function value, and a call of `g` goes through its type.
- The ban on capturing a region is a scope rule of the type checker. The programs rejected are the same; the diagnostic comes earlier and from another part of the compiler.
- A type has at most 256 leaves, counting a leaf that occupies no slot.
- A type that holds a capability, at any depth, is a borrowing type and is not sendable.
- Result marks are written per component; a mark on a tuple, a record, a type parameter or an abstract type applies to every leaf of it; a mark on a data type has no effect and is not compared.

## Answers to the external review

The review is `records:reviews/2026-12-16-gpt-6.3-astra-g5.md@5f69b1d`. Its verdict is that the note needs another draft. Each finding is taken as a claim and checked against the design and `spec/locality`. H2 and H5 are reproduced on the specification as it stands, with the fact sets described under [What the questions rest on](#what-the-questions-rest-on). Every finding holds. Where a suggested change is declined, in whole or in part, the row says why, and where a decision is the owner's, the row names the question.

| Finding | Answer |
|---|---|
| **C1.** The definitions of data and borrowing types overlap, and a writer inside a flat `writer option` leaves its callback | Right. One predicate, with data as its complement, through flat datatypes, type parameters and abstract types: [Borrowing types and capabilities](#borrowing-types-and-capabilities), design section 5. The review's program and `fn w => Err w` are rows of [A writer](#a-writer) and source cases, with both representations of a writer. |
| **H1.** Leaf numbering across opaque types and instantiation is unspecified | Right. One expansion from a monomorphic type with its marks to its leaves with theirs, transparent to abstract types, with a mark on an aggregate applying to every leaf: [Leaves](#leaves). The review's `pack` is rejected at the ascription: [pack](#pack), with the leading scalar, the leading `unit` and the record of two fields. |
| **H2.** A call through the wrong type gets a clean verdict; the `closure` row has no type; a `use_at` can be lost from an ascribed `fun` | Right, and reproduced. The type is a column of the `closure` row. One `ascribed` row both declares what a client calls and names the code checked. A function value states its type once, an indirect call reads it from its target, and `function_type_differs` refuses a value handed on unchanged at another type; the changed R1 case is an integrity case with that finding: [Rows](#rows), [A call through another type](#a-call-through-another-type). *Declined in part:* agreement where a function value passes through a datatype, a ref or an array is not checked in the facts, which do not carry the type of what holds it. Validation compares it in the compiler, and the limit is stated and tested as an edit with no finding. |
| **H3.** The eight definitions cannot represent `Count n`; an allocating Basis function is both an allocation and a call | Right. `standalone` is the definition of a value made from no value of a borrowing type, an image constant or a flat construction from data. A Basis function that allocates is one allocation, with the role of each operand declared: [Rows](#rows), [Count](#count). |
| **H4.** The one-function constraint conflicts with the diagnostics for a captured region; a call that passes a region and only data can be left out | Right. The ban is a scope rule of the type checker, the core program cannot name a region of another function, and `capture_region` with its three helpers leaves the specification: [Region names](#region-names). Every call is printed. *Declined:* the alternative of printing an illegal capture as an invalid region binding, which keeps a row that exists only to be rejected. |
| **H5.** Lowering can make an accepted program fail the same rules | Right, and reproduced. Neither the note nor the design says that lowering only removes facts or makes them more precise. The rules are not rerun, and the tail-call rule stays with the source verdict: [After the verdict](#after-the-verdict), [use and demo](#use-and-demo), design sections 5 and 8. What checks lowering instead is question 4. |
| **H6.** Three seeded faults cannot justify dropping the check after lowering; the bump stack does not place allocations; a recheck before tail calls are selected cannot see a wrong selection | Right. The three properties lowering must keep are defined before any check is chosen; the innermost rule is checked where the instruction stands and is not left to the bump stack; and the recommended validation runs after tail calls are selected. The decision is the owner's: question 4, with the review's cases as its evidence. |
| **H7.** Unconstrained marks leave required examples without one verdict; the note and rule 4 disagree on a binding with a written type | Right. Settled: inference by unification, no generalization at a `val`, and a direct call of every known function whatever its type ([Function values](#function-values), [id](#id), rule 4 of design section 5). The matrix example of `choose` carries its type and has one verdict under every answer. The default for an undetermined mark is question 3, with a verdict for each program under each option; the default that would accept the unannotated example is option (c) there, and it is not recommended because it refuses programs that use no region. |
| **M1.** The induction omits a recursive group and the hidden closure root | Right. A step for a recursive group, with the obligation on G4; invariant E for the closure object of an activation; `call_env` on every direct call of the code of a closure: [Soundness](#soundness), [What gives a set of rows its integrity](#what-gives-a-set-of-rows-its-integrity). |
| **M2.** The completeness claim exceeds what the constraints establish | Right. The claim is integrity, with a table of what establishes each property and how it is tested: [What integrity establishes, and what establishes the rest](#what-integrity-establishes-and-what-establishes-the-rest). `flow(x, x)`, a second definition of one kind and a cycle of blocks are refused. The printer reads the one enumeration that validation reads, and is not called total. The contract has one scope constraint, and none for what a column of a row or the strict reading of the rules already gives. *Declined in part:* coverage of the parts of an allocation, the branches of a join and stores, which no second row counts; and the `scoped` row. Each is listed as an edit that gives another program. |
| **M3.** The assumption about native code is too weak | Right. The summary of a native function is assumed in five parts, of which "keeps no pointer" is one: [Soundness](#soundness), rule 8 of design section 5. The test with `Bytes.slice` declared wrongly is in the table of tests. |
| **M4.** Lifting nested functions does not preserve every acceptance | Right. Question 1 gives the review's program beside `checksum`, with the verdict of each under each option, and says that lifting follows the calls of a recursive group. |
| **M5.** Leaf expansion needs a bound before anything is built | Right. A type has at most 256 leaves, counted with checked arithmetic before expansion: [Leaves](#leaves), [A pair of pairs](#a-pair-of-pairs). The rewrites add at most the arity of a function for each use, and instances stay under the caps of design section 8. |
| **L1.** The closure counts need qualifications | Right. [Costs](#costs) says "closed", separates the closure of a use from what the function allocates, and counts the nested case under question 1. |
| **L2.** Where a partial application ends is not exact | Right. Parentheses do not end an application and any other expression does: [Function values](#function-values), [copy and choose](#copy-and-choose). |
| Worked examples: the datatype in place of the tuple of `swap` is boxed, and the heap error comes first | Right. The example is a flat datatype of two arrays: [keep and swap](#keep-and-swap). |
| Worked examples: `fn w => w` has the wrong result type whatever the rules | Right. The test is `fn w => Err w`: [A writer](#a-writer). |
| Damaged facts: a removed closure allocation gives two findings; a removed `within` gives two or three; the guard cases are uses outside a block; `use_at` removed from an ascription; a missing field; precedence | Right. Each integrity case states its complete findings. There is one scope constraint and no constraint on the place of a closure, so the double findings do not arise; the guard cases expect `operand_outside_its_block`; the `ascribed` row removed is a case; a missing `part` is among the edits with no finding. |
| The existing matrix: several sources are not programs of the language | Right, and confirmed in the case files. Three suites, and the sources to correct: [Changes to spec/locality](#changes-to-speclocality). Handed to the tracker item on case sources. |
| Security, memory safety | The holes named are C1, H1 to H5 and M1, answered above. Invariant O is stated for every field the collector reads. |
| Security, process and app isolation: sendability must exclude a capability at any depth | Right. Design section 5 says that a type that holds a capability is not sendable. The definition of a sendable type is handed to G6. |
| Security, untrusted images | Agreed, and no change: the argument covers what the compiler accepts, and design section 18 admits only trusted builds until a verifier enforces lifetimes by itself. Stated under [What other gates own](#what-other-gates-own). |
| Security, wire bytes and device data | Agreed, and outside this gate: bounds, generations and masking belong to G7b and G9. The native summary (M3) and the predicate (C1) are what this gate adds. |
| Security, loan expiry and preemption; the last call of a scoped callback | Right. A step for the deadline of a scope, and the cleanup record below the callback's frame: [Soundness](#soundness). |
| Security, resource exhaustion | M5, above. That scratch objects keep heap objects alive until the region exits is design section 5 and is unchanged. |
| Security, costs imposed on other parties | Agreed. Removing the `send` relation removes nothing from design section 12, whose limits are the engine's. |
| Cut 1: keep the single verdict; drop the recheck as a test of preservation | Done in the note and the design. What checks lowering is question 4. |
| Cut 2: keep one environment origin for 0.1 | Kept. |
| Cut 3: keep leaves; define the expansion once | Done. |
| Cut 4: keep the rewrite of partial applications; (b) for nested functions | Kept. Question 1 recommends (b) with its acceptance stated exactly. |
| Cut 5: question 2 (a) | The recommendation is (a). The owner decides. |
| Cut 6: refine generalization as the answer to question 3 | Refined as option (b), restricted to `fun`. The recommendation differs: unmarked for 0.1, with generalization later, because every program accepted without it is accepted with it and it needs mark variables in type schemes and an instance for each choice. The owner decides. |
| Cut 7: reject the criterion of question 4 | Done. The seeded faults are tests of the validation and decide nothing. |
| Cut 8: separate integrity from equivalence with the source; remove redundant constraints | Done. The claim is integrity. The contract has one scope constraint and none on the type or the place of a closure. |
| Tracker: findings for recursive capability classification, opaque expansion, publication of a recursive closure and compiler bounds | The first, second and fourth are settled in this note and need no item. The third is an obligation on G4 and goes on its gate item. The lowering counterexample is recorded on the item for the recheck. |

## Tracker items

For the coordinator to file; tracker files are outside this note's change.

1. `g5_locality`, update: the external review's verdict is that the note needs another draft, and the note is revised. Replace the `asks` with the four questions above and the six decisions the owner may treat as forks. The gate stays open until the owner has answered and `spec/locality` is aligned.
2. `locality_spec_lags_g5`, update, high: the work is the list of [Changes to spec/locality](#changes-to-speclocality). Beyond what the item names: function types on values and `function_type_differs`; `native` and `ascribed`; `standalone`; an allocating Basis function as one allocation; `capture_region`, its three helpers and `closure_captures_region` removed; one scope constraint; `value_defined_by_itself` and `blocks_nest_in_a_cycle`; three suites; the hand-derived findings of the integrity cases confirmed.
3. `locality_case_sources_as_files`, update, medium: the sources need correcting and not only extracting. Tuples are treated as heap objects, `at` is applied to tuples, the mutual-recursion cases use a top-level mutable ref, and the guard cases have no source. Rewrite with boxed datatypes and refs owned by the process; move the guard cases to the integrity suite and the captured region to the type checker's tests.
4. `locality_recheck_after_lowering`, update, medium: the idea `seeded_lowering_faults` is refuted as a criterion. The review (H6) gives three escapes that poisoning does not see, and H5, reproduced on `spec/locality`, shows that the recheck as specified fails a correct lowering. The item becomes question 4: what checks lowering after the verdict. The seeded faults are the tests of the validation under option (a).
5. `plan_wording_after_g5`, update, medium: M4.3 defines a core IR with the one enumeration of definitions and operands, Basis functions that allocate as allocations, and an identity that an allocation keeps through lowering. M5.4 includes the rewrites, where an application ends, the leaf bound and validation, and its lifting depends on question 1. M6.2 includes the scope of region names, a partial application that supplies a region among it, and the defaulting of marks of question 3. M6.3 counts an operation on a dead view that does not read through it. M6.4 checks an ascription leaf by leaf of the implementation's types. M6.5 runs on the core program and adds the tests of native summaries. M6.6 is the integrity of printed facts and, under question 4, the validation of the lowered program in place of "the same locality check on SSA". The G5 row says "integrity" where it says "complete".
6. `capability_not_sendable_in_messaging`, update, raised from low to high: the exclusion is of every type that holds a capability, at any depth, through abbreviations, abstract types and flat datatypes. A scalar representation gives no right to be sent; a capability that crossed in a message would be forged in the receiver.
7. `environment_slot_origins`, no change: the review agrees with one origin for 0.1.
8. `declare_datatype_advice_flat`, no change: follows the answer to question 2.
9. `g4_memory_abi_allocation`, update: from the G5 note, the members of a recursive closure group are placed together, and none is a value of the program or an object the collector sees before every capture of every member is written. The soundness argument of G5 rests on it.
10. `g3_memory_abi_calls`, update: from the G5 note, the cleanup record of a scoped call lies below the callback's frame, so a tail call in the callback does not remove it. The compiler's rule covers only the regions of the frame it replaces.
11. New, area `project`, tag `design`, medium, with a question for the owner: a `val` with a polymorphic type whose right side builds an object, such as `(fn y => tmp) at r`, is one binding in the source and one binding for each instance after monomorphization. Design section 5 says that the bytes a region uses are exactly its explicit allocations. Either the instances share one object where their layouts are equal, or such a binding is not generalized.
12. New, area `spec`, low, idea (untested), only if question 3 is answered (a): generalizing the undetermined marks of a `fun` removes higher-order functions that are written twice. Settled by counting, in `basis/` and `examples/`, the higher-order functions that exist in two versions that differ only in marks.
