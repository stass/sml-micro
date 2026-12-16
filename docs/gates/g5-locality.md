# G5 · Locality: the fact contract and a soundness argument

This note settles gate G5 of the [implementation plan](../implementation-plan.md) (section 4), which comes before closure conversion (M5.4). It fixes the form of a program that the locality rules of [design](../design/README.md) section 5 are checked on, which values the rules track, how positions are numbered, the integrity check on the facts printed from that form, what a native function must keep, and what lowering must keep after the verdict, and it gives a written argument that the rules are sound. The rules are stated in the design; this note explains them, gives the reasons and the alternatives that were rejected, and lists what `spec/locality` and the tests of M5 and M6 take from them.

A hole in these rules is a dangling reference, or a capability used after its resource has been released. The note therefore prefers a construction under which a case cannot be forgotten to a list of cases that must each be remembered.

The note has two external reviews. "The first review" below is `records:reviews/2026-12-16-gpt-6.3-astra-g5.md@5f69b1d`, and "the second review" is `records:reviews/2026-12-16-gpt-6.3-astra-g5-round2.md@cadbaa4`. Both use the labels C1, H1 and so on, so a finding is always cited with its review. [Answers to the external review](#answers-to-the-external-review) and [Answers to the external review, round 2](#answers-to-the-external-review-round-2) map each finding to the section that answers it.

Four points are forks of the language or of its checks. They are put to the owner at the end and are not decided here. The gate stays open until the owner has answered them and `spec/locality` is aligned.

## Questions

Design section 20 and the tracker item `g5_locality` list the questions. The findings behind them are in the external reviews, cited by path and commit in the records repository: round 1 is `records:reviews/2026-12-15-gpt-6.3-astra.md@346fb88`, round 2 is `records:reviews/2026-12-15-gpt-6.3-astra-round2.md@346fb88` and round 3 is `records:reviews/2026-12-15-gpt-6.3-astra-round3.md@346fb88`.

| Question | Source | Answered in |
|---|---|---|
| Which form of the program do the flow facts come from, and what in it is declared instead of checked? | F04 and X02 (round 2); the G5 row of round 3 section 3.1; C1 and M6 of the second review | [The core program](#the-core-program) |
| What does a check of the emitted facts establish, and what establishes the rest? | F04 (round 2); H2 and M2 of the first review; H2, H3, M1 and M2 of the second | [The fact contract](#the-fact-contract) |
| Which facts accept a value or a block of another function? | The tracker item (left by the refactoring of `spec/locality`) | [The fact contract](#the-fact-contract) |
| Which values do the rules track? | C4 (round 3 section 2c); C1 of the first review | [Borrowing types and capabilities](#borrowing-types-and-capabilities) |
| How does a summary describe a result with several components, and how are the components numbered through an abstract type or a type parameter? | N01 (round 2); C2 (round 3 section 2c); H1 and M5 of the first review; H7 of the second | [Leaves](#leaves) |
| Where are marks compared inside a type, and which calls do not go through a type at all? | N02 and X20 (round 2); H7 of the first review; M4 of the second | [Marks at every depth](#marks-at-every-depth), [Function values](#function-values) |
| What is checked for each arrow of a curried function, and how is one called through an opaque signature? | N03 (round 2); C1 (round 3 section 2c); L2 of the first review; H4 of the second | [Function values](#function-values) |
| How is a closure kept from holding a region? | N03 (round 2); H4 of the first review | [Region names](#region-names) |
| What must lowering keep, once the verdict is taken? | X02 (round 2); H5 and H6 of the first review; H1 of the second | [After the verdict](#after-the-verdict) |
| What does `at` mean on a constructor that builds no object? | C3 (round 3 section 2c) | [Question 2](#questions-for-the-owner) |
| What must a native function keep? | M3 of the first review; C1 and H6 of the second | [A call of a native function](#induction) |
| Why do the rules exclude a dangling reference? | F04 (round 2); round 3 section 3 ("a written locality soundness argument plus executable checks"); M1 and M3 of the first review; H5 and H6 of the second | [Soundness](#soundness) |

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

Two things are not rules of the locality check. **A region name is a matter of scope**: it is in scope only in the function body that binds it, the type checker reports a use anywhere else, and the core program cannot name a region of another function. **The verdict is taken once**: lowering is not checked by running the rules again.

The core program has three boundaries, and each is held by one statement and not by a list of cases.

- **What is written in the language is checked through its body, and only what has no body is declared.** A Basis function written in SMLMicro is a function like any other. A Basis primitive and an import are native: each is called like any function, its declaration is a type with marks, and those marks stand for a stated obligation on the native code, which is to keep the invariants that every step of the program keeps. The Basis has no second notation that says what a function does with its operands.
- **A position means the same on both sides of every edge.** Code and the type it is built or ascribed at, a call and what it calls, a capture and its slot: where the facts hold both ends, the ends have the same positions, the same marks where both state them, and the same function type.
- **A region is a name from the source to the emitted code.** An operation that uses a region names it as an operand in the lowered program as in the core program, no pass makes or changes such an operand, and what the lowered program must satisfy about it is one statement: the region named is the innermost one open where the operation stands.

The facts that `spec/locality` reads are a print of the core program, one row for each definition and each operand. The contract on them says which sets of rows have their integrity and get a verdict. The soundness argument is an induction over the steps of a program whose every value has one definition, and it needs each of the four properties at a point it names.

## The core program

**Decision.** The locality verdict is taken once, on the core program. The core program is produced from the typed tree by monomorphization and by a fixed set of rewrites that are part of the language definition and not optimizations:

- a use of a known function without all its arguments becomes `fn` expressions ([Function values](#function-values));
- a call of one of the combinators of `Result` and `Option` that design section 4 promises to inline is replaced by the body of the combinator ([The combinators](#the-combinators));
- tuples and records are spread into leaves ([Leaves](#leaves));
- every intermediate result is named, so that each value has one definition.

Nothing else happens before the verdict. Inlining, arity raising, lifting, closure conversion, pattern compilation and every other transformation of design section 8 run after it and cannot change it.

**The Basis is not special.** A Basis function written in SMLMicro is in the core program with its body, and the check reads the body, instance by instance, as it reads any function. `List.map` is one. A Basis primitive and an import have no body. Each is a **native function**: it is called like any function, and its declared type with its marks is its summary ([Rows](#rows)). What the marks assume of the native code is stated once, for every native function, in [Soundness](#soundness). So the core program has three constructs that allocate, a constructor of a boxed datatype, `ref` and `fn`, and each names what it stores. `Bytes.copyIn (r, view)` and `Array.newIn (r, n, init)` are calls that pass a region.

**What the core IR must carry.** M4.3 defines the core IR. For this gate it needs: a type on every binder, with marks on every arrow; leaves as the unit of binding; a source span on every binder, call, allocation and `region` block, so that a diagnostic points at source; an identity for each of those that the printed facts use as their names, and that an allocation keeps through lowering; a region as an operand of every allocation `at r` and of every call that passes one, of a type that lowering can copy and cannot make ([After the verdict](#after-the-verdict)); and the one enumeration of definitions and operands.

**Validation.** The compiler validates the core program on every build, before the check reads it. Validation establishes what the rules assume and the type of an OCaml data structure cannot express:

- every use of a value follows its one definition and lies in its scope: in the same function, and inside the `region` block the definition lies in;
- a region named by an allocation or passed in a call is a block or the region parameter of the same function;
- every operand has the type its position requires, compared by equality with no inference, marks included;
- the captures of a `fn` are exactly the variables its body uses from outside it, and each call passes exactly the leaves its callee takes, a region exactly when the callee takes one, and an environment exactly when the callee is the code of a `fn`, that environment being a closure of that code;
- the code of a `fn`, and the code behind a specification, has the positions of the type it is built or ascribed at.

The check and the printer accept only a validated program. In OCaml the validated program is an abstract type that only the validation function returns, so a checker or printer that reads an unvalidated program does not compile. A validation failure is a compiler error with the binder and the rule, never a diagnostic about the user's program.

**Reasons.** The verdict must not depend on what an optimizer removes (round 2, N03: an optimizer can remove the closure of `copy r` when it is called at once). It must be taken per monomorphic instance (rule 8), with representations known. And a diagnostic must still point at source, which design section 8 already requires.

**Rejected.**

- *Facts from the program after closure conversion,* as the README of `spec/locality` describes. The verdict would follow the optimizer, and the partial application that C1 of round 3 turns on would already be gone or already be an object.
- *Facts chosen for their relevance.* An emitter that decides which facts matter is the list F04 objects to. The printer prints every definition and every operand that the enumeration gives it.
- *Two authoritative checks,* one before and one after lowering. Two verdicts can disagree, and [use and demo](#use-and-demo) shows that they do.
- *A Basis function that allocates its result as one allocation, with a declared role for each operand:* kept in an immutable field, written to a mutable field, or only read. The three roles cannot describe a function that builds its result from what a callback returns or from the elements of an input, so a `List.map` declared this way loses the borrow of every element (C1 of the second review, [List.map](#listmap)). Narrowing the rewrite to named primitives keeps a second notation beside marks and a list of the primitives it is right for. With natives called through their marks the list is empty.
- *Exact summaries for native functions in a notation of their own.* Design section 5 leaves a notation for summaries in signatures to later work. Marks, with the one reading for a native function that takes a region ([Rows](#rows)), are exact for the primitives that section names, `fill`, `newIn`, `slice`, `copyIn` and `copyHeap`, and conservative for any other.

### The combinators

Design section 4 promises that `map`, `bind`, `mapErr` and `withDefault` of `Result` and `Option` add no closure. They are Basis functions written in SMLMicro, and the promise is kept by a rewrite that has one rule.

A call of a combinator with all its arguments is replaced by the body of the combinator. An argument that is a `fn` expression, in parentheses or not, takes the place of the parameter it is bound to, so its application in the body is the body of the `fn`: it builds no closure, captures nothing, and the variables it uses are variables of the calling function. Every other argument is evaluated and bound as an argument is.

Two cases follow, and neither needs a rule of precedence (M6 of the second review).

- `Option.map ((fn x => x) at r) v` builds the closure. `e at r` is an allocation and not a `fn` expression, an explicit allocation is never removed (design section 5), and the body of `map` calls the closure through its type.
- `Option.map (fn x => Bytes.copyIn (r, x)) v` is rejected by the type checker. A region name is out of scope inside a `fn` ([Region names](#region-names)), the type checker reads the program as it is written, and the rewrite runs after it. The programmer writes the `case`.

A combinator used without all its arguments, or as a value, is a known function like any other.

## Function values

**Decision.** A **known function** is a name bound in one of two ways.

- `fun f p1 … pn = e` binds known code of `n` arguments: `n` is the number of argument patterns the declaration writes.
- `val f = fn p => e`, with or without `rec`, binds known code of one argument and builds the closure of the `fn` where the binding stands. The right side may be in parentheses, carry a type constraint, or be placed with `at r`.

Any other binding of a function binds a function value and nothing more, `val g = f` included. A name reached through a structure, with or without an opaque signature, is the same known function with the same number of arguments (below). A native function is known code of one argument. It has no declaration with argument patterns to count, so the Basis and the generated signatures declare each native function with one argument type, a tuple where it takes several values, as every primitive that the design names is written.

**A call** of a known function is an application whose head is the name and which supplies all `n` arguments: `f a1 … an`. Parentheses do not end an application, so `(f a1) a2` is the call `f a1 a2`. A type constraint, a `let`, a `case` or any other expression between the name and an argument does end it: `(f a1 : t) a2` and `let val k = f a1 in k a2 end` each supply one argument to `f`. A call is one direct call. It builds nothing, and it is checked with the summary of `f`, whatever type is written for `f`. A call of a `val`-bound `fn` passes the closure as its environment.

Every other use of a `fun`-bound name stands for `fn` expressions. With `k` arguments supplied, `k` less than `n`:

```sml
f a1 … ak        (* stands for *)

let val x1 = a1 … val xk = ak
in fn x(k+1) => … => fn xn => f x1 … xn end
```

The arguments are evaluated first, left to right, as the application would evaluate them. The name alone is the case `k = 0`. An application with more than `n` arguments is the call followed by a call through its result.

Each `fn` so written is an ordinary `fn` expression. It takes its marks from the type expected at that use (rule 4). It is a heap closure, as design section 4 says of a partial application, and it captures what its body uses: the arguments already supplied. A `fn` whose environment is empty, because it captures no variable or only variables that have no leaf, and that is not written with `at`, is an image constant and allocates nothing, so `List.map f xs` with a closed function of one argument builds no closure. To place the closure in a region the programmer writes the `fn` with `at r`, as design section 5 says.

A use of a `val`-bound name that is not the head of a call is a use of its closure, which is a function value of the one type the `fn` was built at.

**What follows.**

- *Each arrow is checked where it is used one argument at a time.* The summary of `f` describes a call with all `n` arguments and is used for nothing else. The `fn` for arrow `k+1` is checked against arrow `k+1` of the type, and its body builds the closure for the next arrow, which captures the argument just received. If the type marks that argument `local`, rule 2 rejects the capture ([delay and lengthLater](#delay-and-lengthlater)).
- *A written type does not restrict a direct call.* `fun f (x : bytes) = x` may be called with a local argument, because its summary retains nothing. `val id : bytes -> bytes = fn x => x` is the same function and is called the same way. The type governs the closure of `id` where it is used as a value ([id](#id)).
- *A `fun` may be used as a value at several types.* It has no type as a value until it is used as one, and each such use is its own `fn` with its own marks. A `val` binds one value, which has one type.

**Through an opaque signature.** A signature hides types. It does not hide how many arguments a function is declared with: ascription leaves no runtime trace (design section 4), so a client calls the code the structure declares.

- A known function of `n` arguments is, for a client, a known function of `n` arguments. A use with all `n` is one direct call. A use with fewer is a `fn` on the client's side, built and checked there, exactly as without the signature.
- What the signature changes is the summary a client's call is checked with. The specification `val f : t`, with abstract types and abbreviations replaced by their definitions, has at least `n` arrows, because the implementation has that type. Read as **one contract for the call**, its parameter positions are the leaves of the first `n` argument types, numbered across all of them as the positions of the code are, and its result positions are the leaves of what remains after `n` arrows. The client's call is checked with the marks of that contract (rule 8), and ascription checks the summary of the code against the same contract.
- A binding that is not a known function, such as `val pick = if fast then f1 else f2`, is a function value on both sides of the signature. Its type is compared with the specification by type equality, marks included, and a client calls it through that type. No summary is involved.

So the two implementations of `val later : local bytes -> unit -> int` in [later](#later) get different verdicts for a client's `M.later tmp`, and both verdicts are right for the program that runs.

**Reasons.** The definition is the one Standard ML gives for a curried function, so the verdict of a partial application is the verdict of the `fn` the programmer could have written. No rule mentions arity, arrows or wrappers. A direct call is checked against what its callee does because the callee is known, which holds for a `val`-bound `fn` exactly as for a `fun`; making the written type decide would give `fun id (x : bytes) : bytes = x` and `val id : bytes -> bytes = fn x => x` different verdicts.

The number of arguments is the implementation's through a signature as well, because any other choice changes what the program does or what it allocates (H4 of the second review). The compiler sees the whole app (design section 8), so a client is never compiled without the structure.

**Rejected.**

- *A rule that checks the summary of `f` against a curried type arrow by arrow.* It needs one case for each pair of arity and arguments supplied, and it must model the intermediate closures anyway.
- *Removing the closure when the partial application is called at once.* That is the optimizer deciding the verdict. The syntactic rule above is narrower: only parentheses are looked through.
- *Placing the closure of a partial application in the innermost region automatically.* Automatic placement is later work for every allocation (design section 5).
- *A direct call only when the binding has no written type.* The verdict of a call would change when an annotation that agrees with the inferred type is added.
- *The number of arguments read from the signature,* as the arrows its specification writes. For a client to call with that number when the implementation declares another, the compiler must generate a function between them. With `fun later b = (work b; fn () => …)` and a specification of two arrows, a client's `M.later x` would become a `fn` that waits for the second argument, and `work` would run when that arrives and again at every later call. Standard ML runs it once, when `later x` is evaluated, and the evaluator would disagree with the VM. Parentheses in a specification cannot carry the number either: `a -> (b -> c)` and `a -> b -> c` are one type.
- *Every function behind a signature as a function value of one argument.* A call `M.f a b` of a `fun f a b` would then build a closure for every call, which breaks the promise of design section 4 that a call with every argument of a known function is one direct call, and with a first argument marked `local` it would be rejected.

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

Binding a tuple to a name names its leaves. The parameter positions of known code are the leaves of its `n` argument types, numbered from 1 across all of them, and its result positions are the leaves of its result type. The positions of a function type are the leaves of its one argument type and of its result type. The positions of a specification that a client calls with `n` arguments are those of the code ([Function values](#function-values)). A `region` among the components of an argument is no leaf: it is the region parameter of the function, or the region a call through the type passes. A leaf of a data type keeps its number and takes no part in the facts.

The expansion is the only thing that numbers positions. Validation, the printer, the check of a call and the check of an ascription all use it, so a position cannot mean one leaf on one side of a signature and another on the other. An abstract type is transparent to it: the type checker has already enforced the abstraction, and the core program has none (design section 6 represents an abstract type as its implementation). At an ascription the two sides have the same leaves, because the signature's types match the implementation's once the abstract types stand for their definitions, and what is compared is the mark of each leaf against the summary of the code ([pack](#pack)).

**A type has at most 256 leaves and at most 4,096 nodes.** The leaves are bounded by the number of slots in a frame (design section 9), counting a leaf that occupies no slot as one: a value with more slots than a frame could never be compiled. The **nodes** of a type are its type expressions once abstract types and abbreviations stand for their definitions and type parameters for what they are instantiated with: one for each tuple, record and arrow, one for each type constructor with its arguments, and one for each type name, `unit` included. Leaves alone do not bound the work, because a tuple of `unit` has no leaf and a function type is one leaf however large its argument is (H7 of the second review). The node bound is a compiler limit like the caps of design section 8, set well above any type a program writes and low enough that walking one type is cheap.

Both counts of a type are computed from the counts of its parts with checked arithmetic. The counts of a part are kept with it, so a part that occurs twice is counted twice and walked once. A type over either bound is rejected with a diagnostic that names the type, the binding and the count, and nothing walks, expands, compares or prints a type whose counts have not passed. That covers the expansion into leaves and the comparison of marks at every depth ([A pair of pairs](#a-pair-of-pairs)).

A datatype is one node and one leaf whatever it is declared to hold, because nothing in the check walks from a use of a datatype into its declaration: whether a datatype borrows, and how it is laid out, are properties of the declaration, computed once for each instance from the same properties of its fields. A description that does expand declarations, as the canonical schema of a message does (gate G6), is not bounded by these two counts and needs a count of its own over what it expands; that is recorded for G6.

So a function has parameter positions and result positions, both leaves. The summary of rule 3 gives a borrow set for each result position. A call has one argument for each parameter position of its callee and one result value for each result position it uses. A `region` block, a join of control-flow paths and a closure's captures are per leaf in the same way.

A function type carries a mark on each parameter position and on each result position. A mark on a component of a result is written as a mark on a component of a parameter is. Through a type a result position marked `local` borrows from every argument at a parameter position marked `local`, from the closure and from the region argument; an unmarked result position is global. That is rule 4 as it stands, applied per position, and it is deliberately coarser than a summary: an indirect or opaque call loses precision in the safe direction.

A datatype value stays one value, as design section 5 says: it has the union of the provenances of its fields, and a field taken from it has the provenance of the whole. Building a value of a flat datatype is therefore a join of its fields, and building an object is an allocation with parts.

**Reasons.** The layout already spreads tuples and records over slots and never makes them objects (design section 6), so the leaf is the unit the rest of the design uses. With leaves no rule gains a component argument, and "however the argument is written at the call" (design section 5) holds because the form has no other way to write it.

**Rejected.**

- *One borrow set for the whole result.* It rejects `keep` with `swap` (C2 of round 3).
- *Result position `i` depends on parameter position `i`.* Wrong for `swap`.
- *A map from component paths to provenance sets on every value.* The same precision as leaves, with a path in every rule.
- *Spreading flat datatypes into their slots as well.* A verdict would change when a datatype gains a field and becomes boxed. The design keeps a datatype one value.
- *Numbering the positions of a signature from its written types.* An abstract result is then one position, and a borrow at the second leaf of its implementation is compared with nothing (H1 of the first review).
- *Bounding the expansion by the caps on specialization and inlining.* Those bound instances and code. A chain of thirty bindings `val b = (a, a)` needs neither and has a billion leaves.
- *Bounding leaves alone.* Thirty bindings `val b = (a, a)` over `()` have no leaf and a billion nodes, and thirty abbreviations `type t = s -> s` are each one leaf.
- *No bound, with every pass sharing and memoizing the types it walks.* It makes the work small only as long as every walk of a type, in every pass and every generator, is written that way. One count checked first bounds them all.

## Marks at every depth

**Decision.** A mark is part of a function type. Two types are equal only when their marks are equal at every position of a borrowing type, at every depth. A mark on a position of a data type has no effect on any verdict, and between two monomorphic types it is not compared, as rule 4 of design section 5 says. The comparison of marks is type equality, made by the type checker wherever it compares types and made again by validation on the core program, where every type is monomorphic.

The type checker also compares types that are not monomorphic: inside a polymorphic declaration a position may have a type variable, and in a client of a signature an abstract type. Whether a position borrows is not known there. What the type checker does at such a position is the second part of [question 3](#questions-for-the-owner); one of its options compares every mark and would change the sentence of rule 4 as well. Under every answer the marks of the core program are equal at every borrowing position, which is all the soundness argument uses.

The list in rule 4 of where the comparison is made (constructor application, pattern matching, stores and loads, instantiation, ascription) is then a description of where types are compared, not a list of checks that an implementation could leave one out of. A function type inside a datatype field, an `option`, a ref, an array, a tuple or another function type is covered because it is part of a type.

A summary meets a type in two places only: where a `fn` expression builds a function value, and where a known function is ascribed a specification. Everywhere else a function value already has a type and equality decides. The facts carry the type as a column of the row that builds the closure, and one row declares what a client of a signature calls and names the code checked against it ([Rows](#rows)), so neither check can be left unstated. At both places the code and the type have the same positions, and a `fn` has the marks of its type on its parameters, because its type is made from them.

**How marks are chosen** does not bear on soundness: any choice gives a core program whose types are explicit, and the argument below needs only that. It does decide verdicts, so it is deterministic. Three parts are settled here.

- Marks are inferred as types are, by unification, over one top-level declaration. A written type has the marks written in it and no others. Two types that unification brings together with different marks at a borrowing position are a type error that shows both.
- A `fn` takes its marks from the type its context gives it and from marks written on its own parameter patterns.
- A `val` binds one value with one type: its marks are not generalized. A `fun` used as a value is a new `fn` at each use ([Function values](#function-values)).

Two things remain, and both are [question 3](#questions-for-the-owner): the mark of a position that nothing written determines when the declaration has been checked, and the comparison of two marks at a position whose type is not yet known to be data or borrowing.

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

This is the argument design section 5 makes for a loan, with "loaned view" read as "resource". It uses three properties of the callback type of a scoped operation, and each is checked on the interface itself, in the Basis and in every generated signature:

- every parameter position of a borrowing type is marked `local`. The resource is one of them, and the rule does not need to know which: whatever a scoped operation hands to its callback lives in the region of the scope ([Soundness](#soundness));
- no result position is marked `local`;
- a call through it passes no region. The program has no name for the region of a scope, so it could pass none.

A scoped interface that breaks one is refused when the compiler reads it, with the interface named.

Validating a handle's generation when it is used (design section 13, gate G7b) is a second, dynamic check. It is not what confines a writer.

**Rejected.**

- *Two definitions, one of data and one of borrowing types.* Data as "no reference slot and not itself a capability" and borrowing as "holds a reference or a capability" overlap on `writer option`, and under the first a writer stored as `SOME w` leaves its callback (C1 of the first review).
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
| `ascribed(fn, code, type)` | `fn` is what a client of an opaque signature calls. Its summary is read from the marks of `type`, which is the specification read as one contract for a call with all the arguments of `code`. `code` is the implementation, which is checked against `type`. |
| `fntype(id)`, `type_param(type, index, mark)`, `type_result(type, index, mark)`, `type_region(type)` | The contract of a call as the rules see it, one `fntype` for each distinct function type of the program and for each specification that a client calls: a mark for each parameter position and each result position of a borrowing type, and whether a call through it passes a region. |
| `type_param_function(type, index, of)`, `type_result_function(type, index, of)` | The position holds a function value, and `of` is its function type. No row when the position holds anything else. |
| `scoped(type)` | `type` is the callback type of a scoped operation. |
| `value(id, fn)` | A leaf of a borrowing type. |
| `function(value, type)` | The value is a leaf of the function type `type`. A closure has its type on its `closure` row and no `function` row. |
| `region_param(fn, id)`, `block(id, fn)` | The region parameter and the `region` blocks of a function. |
| `within(site, block)` | The nearest block enclosing a site. A site is the definition of a value, a call, a store or a block. No row when the site lies in no block. |
| `tail(site)` | As in `locality.dl`. |
| `part(whole, part)` | `part` is stored in an immutable field of the object `whole`. |
| `store(id, fn, target, value)` | `value` is written to the contents of the ref `target`, by `ref` where the ref is built or by `:=`. A store is a site. |
| `closure(value, code, type)`, `capture(closure, index, value)` | A closure built from the `fn` whose body is `code`, at the type `type`, and the value in each environment slot of its code. The code is checked against the type. A use of a top-level `fn` in a function is a closure of that function, defined as `standalone`. |
| `call(id, fn)`, `direct(call, callee)`, `indirect(call, target)` | A call and what it calls. A call through a value is made at the function type of that value. |
| `call_arg(call, index, value)`, `call_env(call, value)`, `call_region(call, region)` | The operands of a call. `call_env` names the closure whose code a direct call runs, which the code receives as its first parameter word (gate G3). |
| `return(fn, index, value)` | A value of result position `index`. |

A value has one **definition**, which is one of eight rows.

| Definition | The value is |
|---|---|
| `param(fn, index, value, mark)` | A parameter position. |
| `env(fn, index, value)` | Environment slot `index` of the code. |
| `heap_alloc(value)` | An object or a closure allocated in the heap: by a constructor of a boxed datatype, by `ref` or by a `fn`. |
| `region_alloc(value, region)` | The same, built `at r` in the region named. |
| `standalone(value)` | Made from no value of a borrowing type: a literal, a nullary constructor, a top-level constant, a `fn` whose environment is empty, or a value of a flat datatype whose fields are all data, such as `Count n` of [Count](#count). |
| `flow(from, to)`, one or more rows with the same `to` | A copy, a projection or a pattern binding of `from`, a flat datatype value with `from` in a field, or a join that `from` reaches. |
| `call_result(call, index, value)` | Result position `index` of a call. |
| `block_result(block, index, value, out)`, as `out` | Result position `index` of a `region` block, in the code around it. |

Every definition relation but `flow` is keyed by its value, so two definitions of one kind are a `Duplicate` finding of the schema.

**A native function is called.** A Basis primitive and an import are printed as a `direct` call of a function with a `native` row, with a `call_arg` for each argument of a borrowing type, a `call_region` when the function takes a region, and a `call_result` for each result position of a borrowing type. The marks of its type are read as rule 4 reads the marks of a function type, with one difference.

| The function's type | A result position marked `local` borrows from | An unmarked result position |
|---|---|---|
| Passes no region | Every argument at a parameter position marked `local` | Is global |
| Passes a region | The region passed, and nothing else | Is global |

The second row is what makes a primitive that takes a region exact. Such a function returns storage that it allocates in the region passed, holding nothing of its arguments, and that is one of the things a native function must keep ([Soundness](#soundness)). `Bytes.copyIn : region * local bytes -> local bytes` therefore gives a value local to the region and independent of the view, `Array.newIn : region * int * 'a -> local 'a array` takes a global initial element because the element parameter is unmarked, and `Bytes.slice : local bytes * int * int -> local bytes` gives a value that borrows from its argument. A parameter that the function may keep a reference to, in a mutable field or anywhere else, is unmarked. A function that would return, in the region passed, an object that holds one of its arguments is not a native function: it is written in SMLMicro with `at r`, and checked.

The reading changes no verdict. Without it the copy would also borrow from the view, and every local argument of a call lives in the region passed or in an older one, so every operation that the extra origin could fail already fails on the region. Run on the 46 cases of `spec/locality` with the view added as a part of each `Bytes.copyIn`, which 20 of them use, no accepted case gains a finding, and nine rejected cases report a second origin, the view, for a value that is a copy. The reading is kept so that a diagnostic names the true origin and no other.

Against the schema of `locality.dl` this adds `native` and `ascribed` (for `declared` and for the `use_at` of an ascription), a type on `closure` (for the `use_at` of a `fn`), `function`, `type_region`, `type_param_function` and `type_result_function`, `standalone`, `env` with an index (in place of `env_read`), an index on `capture`, `call_result`, `block_result`, `type_result` and `return`, an identity on `store`, and `scoped` in place of `loan`. It removes the type from `indirect`, `capture_region`, and `send`: sending is a call of a native function whose message parameter is marked `local` (design section 12 gives `send` that type), and a relation that no rule reads can be neither required nor checked. A read of a ref or of an array element is likewise a call of a native function with an unmarked result, and a write of an array element is a call of one whose element parameter is unmarked, which is rule 6 for an array. A Basis primitive that allocates is a call, where `locality.dl` has a `region_alloc` with the parts the compiler knows.

Three conventions decide what is printed.

- A leaf of a data type is no `value` and appears in no row. Positions are numbered over all leaves, so the positions of a function may have gaps. A `part`, a `store`, a `capture` or a `call_arg` exists only for a value of a borrowing type: `ref 0` is a `heap_alloc` with no `store`.
- Every call and every block is printed, whether or not a value of a borrowing type takes part. A call that passes a region and takes and returns only data is still subject to the innermost rule.
- Names are the identities of the core program. They are unique in the program.

Where a site lies follows from the rows. A value lies in the block its `within` row names. The result of a call lies where the call lies, and the `out` of a block result where the block lies, so neither has a `within` of its own. A `return` lies in no block, and the use of the `value` of a `block_result` lies in that block.

### What gives a set of rows its integrity

Each constraint below refuses one way of not being a program, and prevents the clean verdict named beside it. The names are proposals; the alignment of `spec/locality` fixes them.

| Constraint | Refuses | The wrong verdict it prevents |
|---|---|---|
| `value_undefined` | A value with no definition | A value that is global because nothing was said: a missing projection, parameter, capture read or allocation |
| `value_defined_twice` | A value with definitions of two kinds | A heap allocation that is also a copy of a region value; an allocation that is also the result of a call |
| `value_defined_by_itself` | A value whose definition depends on the value itself, through any chain of operands that is not made of captures alone. The operands of a definition are the sources of a `flow`, the arguments and the environment of the call a `call_result` belongs to, the inner value of a `block_result`, and the parts and captures of an allocation. A chain made of captures alone is a recursive group of closures | A definition with no source, whose least provenance is empty: `flow(x, x)`; a `block_result` whose two values are one; a call whose argument is its own result |
| One function (schema references) | A row whose values, blocks, regions and calls do not all belong to one function | An argument, a block result, an enclosing block or a region taken from another function, whose origins mean nothing here |
| `blocks_nest_in_a_cycle` | `within` rows that make a block enclose itself | An origin dropped when a block is left, as the origin of a block nested in it |
| `operand_outside_its_block` | An operand that lies in a block, used at a site that lies neither in that block nor in one nested in it | A use after the block is left that no flow fact shows; a lost `within` |
| `call_target` | A call with no `direct` or `indirect` row, or with both; an indirect call whose target has no function type | A call whose arguments and results are checked against nothing |
| `call_args` | A parameter position of the callee, or of the type, with no `call_arg`; a `call_arg` at a position that is none | A local argument that is never tested for retention and never reaches the result |
| `call_env` | A direct call of the code of a closure with no `call_env`; a `call_env` on any other call; a `call_env` whose operand is not a closure of the callee's code (below) | Finding F04: the result of a closure call that does not borrow from what the closure captured. A closure called outside the block it lies in, which only this operand shows when the closure captures no value of a borrowing type. A call checked with the summary of one closure and the captures of another |
| `call_region` | A call of a function with a region parameter, or through a type with `type_region`, with no `call_region`; the reverse | A result allocated in the region passed that does not borrow from it |
| `call_results` | A `call_result` at a position the callee has no `return` for, or the type no `type_result` | A result read from the wrong position, with another position's borrow set |
| `captures` | An environment slot of the code with no `capture` on a closure; a `capture` at an index that is no slot | A closure that holds a local value its provenance does not show |
| `positions_differ` | Code and the type on its `closure` or `ascribed` row that do not have the same positions: a `param` index with no `type_param` or the reverse, a `return` index with no `type_result` or the reverse, a region parameter without `type_region` or the reverse. For a `closure`, also a `param` whose mark is not the mark of its position in the type | A check of the code against the type that has lost its premise: a result position with no row is taken for data, and the borrow at it is compared with nothing |
| `function_type_differs` | An edge whose two ends are not both function values of one type or both no function value (below) | A closure checked against one type and called at another |
| `scoped_parameter_not_local` | A scoped callback type with a parameter position that is not marked `local` | A callback that may retain what the operation hands it (`loan_view_not_local` in `locality.dl`) |
| `scoped_result_local` | A scoped callback type with a result position marked `local` | A callback whose result may borrow from the resource |
| `scoped_takes_region` | A scoped callback type with `type_region` | A callback that allocates in a region the program cannot name |

The constraints on the operands of a call apply to a call that has its one target.

**Edges.** An edge hands a value on unchanged, and the facts hold both of its ends. `function_type_differs` and the test of a `call_env` operand both read the same list.

| Edge | One end | The other end |
|---|---|---|
| An argument | `call_arg` at an index | The `param` at that index, when the callee is code. The `type_param_function` at that index of the type, when the call is through a type or the callee is native or ascribed |
| A result | `call_result` at an index | Every `return` at that index, when the callee is code. The `type_result_function` at that index of the type, in the other three cases |
| A capture | `capture` at an index | The `env` slot at that index of the closure's code |
| A block result | The inner value of a `block_result` | Its `out` |
| A copy | The source of a `flow` whose two values are function values | Its target |
| Code built at a type | The `param` at an index, and every `return` at an index, of the code on a `closure` or `ascribed` row | The `type_param_function` and the `type_result_function` at that index of the type on the row |

A value is a function value of the type on its `function` row or on its `closure` row, and a position of a type is one of the type on its `type_param_function` or `type_result_function` row. Two ends agree when both state the same function type or neither states one. The last row, and the ends of the first two rows that are positions of a type, are what give a function-valued position of a type an identity, so that a function value returned by a call through a type cannot be given another type on its `function` row (H2 of the second review), and a callback handed to a native function is a function value of the callback type or the set has no integrity (H3).

A value is **a closure of code `g`** when its `closure` row names `g`, or when it is reached from such a value along argument, capture and block-result edges, and from no closure of other code. The environment slot through which a recursive closure calls itself is the case with one edge, and a parameter added by lifting is the case with an argument edge. `call_env` requires its operand to be a closure of the callee's code in this sense.

Four constraints of `locality.dl` go.

- `block_result_borrows_nested_block` and `result_borrows_block` are the two guards. Both state a use of a value outside the block it lies in, and `operand_outside_its_block` refuses that for every operand.
- `loan_result_not_global` goes because, with `scoped_result_local`, a callback that returns something borrowed from its resource fails `fn_use_result_borrows` like any other function built at a type with an unmarked result, and that constraint needs no exception for loan types.
- `closure_captures_region` goes with `capture_region` ([Region names](#region-names)).

Three properties need no constraint, because something else already gives them.

- *A closure has a type.* The type is a column of its row.
- *A closure has a place.* A closure that is not a region allocation is a heap closure for the rules, which is the strict reading, so a closure with any other definition gains nothing from it.
- *A value that borrows from a block lies in it.* Such a value either names the block as its region, which fails `region_not_innermost` when it lies elsewhere, or is defined from an operand that lies in the block, which fails `operand_outside_its_block`. One scope constraint is enough.

### What integrity establishes, and what establishes the rest

**Decision.** The contract establishes that a set of rows is consistent with itself: every value has one definition and none depends on itself, every call has its operands, every use lies where its operand does, code has the positions of the type it is built or ascribed at, and the two ends of every edge agree on the function type and, for the environment of a call, on the code. It does not establish that the rows are the program that was written. The table says what establishes each of the four properties that together stand for a sound verdict, and how each is tested.

**Findings are not ordered.** Every constraint, of integrity and of the rules, is evaluated on every set of rows. A set with an integrity finding has no verdict, whatever else is reported on it, and a case states every finding of both kinds. The specification does not suppress the findings of the rules on a damaged set: that would need each integrity condition twice, once as a constraint and once as a relation the rules test.

| Property | Established by | Tested by |
|---|---|---|
| The core program is well scoped and well typed, marks included | Validation, in every build | One ill-formed core program for each validation rule, built through the unvalidated constructor |
| The checker and the printer see every definition and operand that validation saw | The one enumeration of definitions and operands, which all three read | The matrix: the compiler's verdicts against the specification's on the printed facts |
| The printed rows are consistent with themselves | The integrity constraints of `spec/locality`, run in the test suite over the facts printed for the matrix and for generated programs. Strata is never run when an app is compiled | One damaged set of facts for each constraint |
| The rows describe the program that was written | Nothing in the facts | The reference evaluator, which runs the typed tree, shares only the parser and the type checker with the compiler, and reports an operation on a value of a region or a scoped resource that has ended (plan M6.3) |

**What the contract cannot see.** The facts carry marks and not types, they are a set with no order, and they erase what the rules do not read. These edits each give another set of rows with its integrity, and so another program:

- one branch of a join removed, one store removed, or the one `part` of an allocation removed: no other row says how many there were;
- an operand replaced by another value of the same function that lies in the same block and, when it is a function value, has the same type and the same code: the rows are those of the program that names the other value;
- the `scoped` row of a callback type removed: the three interface checks go with it;
- the type of a function value changed where it is taken out of a datatype, a ref or an array: the type of what holds it is not in the facts;
- the order of two definitions in one block: the rules do not read it, and what survives of the order of a source program is that no definition depends on itself and that a use lies in the block of its operand.

Validation refuses the fourth in the compiler, where the types are, and establishes that every use follows its definition. The others are other programs to any check of the facts, and the evaluator is what stands against a printer or an enumeration that drops or exchanges them.

**Rejected.**

- *Calling the facts complete.* A projection that erases types cannot show that it lost nothing.
- *A list of required facts for each construct.* It is F04's list, and it is complete only until the next construct.
- *A second emitter that derives the facts another way, and a comparison.* Two emitters written from one understanding share its gaps.
- *Carrying full types in the facts so that `spec/locality` rechecks them.* A type checker in Datalog; validation does this in the compiler, where the types are. The facts carry the one thing about types that the rules read, the function type of a function value, and check it where a row hands the value on unchanged.
- *The type of an indirect call on the call's row.* Two rows then state one fact, and nothing makes them agree (H2 of the first review).
- *Agreement only between two values,* leaving a function value that crosses a call through a type to validation alone. One changed `function` row then erases the borrow of a whole argument with no finding (H2 of the second review), and that is the kind of defect the contract exists to refuse.
- *Suppressing the findings of the rules on a set that has an integrity finding.* Each integrity condition would be stated twice.
- *A printer that is "total" because its match over constructors is exhaustive.* A branch can match a node and not print one of its fields.

## After the verdict

**Decision.** The verdict is the core program's, and nothing after it produces a diagnostic about the user's program. The rules are not run again on the lowered program. What the verdict relied on is which region each operation uses and how long each region lasts, and lowering keeps both.

**A region stays a name.** The emitted code has no region operand: an allocation in scratch is taken at the bump offset, which is in the innermost region open at that moment (design section 5). So the emitted program uses the regions the verdict relied on exactly when, at every operation that the core program gave a region, that region is the innermost one open. The lowered IR keeps what is needed to check that.

- A region is a name in the lowered IR as in the core program: it is bound by a region entry or as the region parameter of the function, and an allocation `at r` and a call that passes a region carry it as an operand.
- No pass makes a region operand or changes one. A pass may copy an operation with its operand. Inlining a call replaces the callee's region parameter by the region operand of the call, through the one function that replaces every parameter by its argument. The type of a region operand has no other constructor outside the translation from the core program, so a pass that chooses a region for an operation does not compile.
- An allocation of the lowered program is the translation of one allocation of the core program and carries its identity.

Lowering then keeps four properties of the core program.

1. **Region identity.** The region that an operation names is the innermost one open where the operation stands.
2. **Extent.** Region entries and exits are paired and nested on every path. A value of a borrowing type defined between an entry and its exit is used after the exit only as a result that the exit names.
3. **Frame replacement.** A call becomes a tail call only where the function has left every region it entered. Regions are marks of the process, which a call, a return and a tail call do not touch (gate G3), so this is what makes a `region` block be entered and left by one activation. A scoped call needs nothing of the compiler here: its cleanup is on its own mark, its callback is called by an ordinary call, and the last call of the callback may be a tail call.
4. **Effects.** An allocation in a region and a call that passes a region are effects, as a store is: each is executed on the paths on which the core program executes it, once, in the same order. Lowering may remove a heap allocation whose value is not used. It adds no allocation and moves none between the heap and a region (design section 5: an explicit `at r` or `…In` allocation is never removed).

The first three can be read off the lowered program, the first from the name and the position of an operation and the other two from positions, with no provenance and no fixpoint. What checks them is [question 4](#questions-for-the-owner). The recommended answer is a validation of the lowered program, made after tail calls are selected, on the last form that still names regions:

| Rule | What it reads |
|---|---|
| Region entries and exits nest | Every path through a function |
| The region an operation names is the innermost one open where it stands | The region operand, and the entries and exits on the paths to the operation |
| An allocation is in the heap exactly when the allocation of the core program it comes from is | The allocation's identity |
| A value of a borrowing type leaves a region only through the exit | Uses after the exit |
| No tail call under an open region | The entries and exits on the paths to the call |

A failure is a compiler error with the instruction and the rule. The rules bind the optimizer: an entry or an exit is a barrier that no value of a borrowing type is reused across, and no allocation or region-passing call moves across.

The fourth property is about paths and is not read off by position. It rests on the one predicate that says which instructions a pass may remove, duplicate or reorder, which answers no for an instruction with a region operand, and on two tests: the bytes a region uses equal the documented sizes of its explicit allocations (design section 5), and every test program gives the same results with every optimization off and on. The evaluator cannot test it, because the result of `tryNewIn` is one of its inputs.

**The case that needs the name** (H1 of the second review).

```sml
fun make (p : region, input) = Bytes.copyIn (p, input)

fun use input =
  region outer limit 256 in
    let
      val a = make (outer, input)
      val b = region inner limit 128 in a end
    in
      Bytes.length b
    end
  end
```

The program is accepted: `a` belongs to `outer` and may leave `inner`. Suppose lowering inlines `make` and then sinks the copy to its one use, inside `inner`. Read by position, the lowered program is in order: entries and exits nest, the copy stands in an open region and allocates in scratch as it did before, the value leaves `inner` as the result the exit names, and no call is a tail call. Yet `b` lies in the scratch that `inner` released, and `Bytes.length b` still returns the right number. With the name kept, the copy names `outer`, the innermost region open where it now stands is `inner`, and the second rule fails. The variant in which the moved operation is also given `inner` as its region is not a lowering that can be written, because no pass can make that operand.

**Reasons.**

- *The source rules are not a test of lowering.* A correct step can make them stricter. Inlining a function into a caller that passes it an identity function replaces a call through an unmarked type by a direct call. The call through the type made the caller retain the argument, which is what made it global; the direct call retains nothing, and a region closure that returns the argument then needs a `local` result ([use and demo](#use-and-demo)). The same step can turn a recursion through a function value into a cycle of direct calls, which the build error of design section 5 ("Tail calls and loops") counts. That rule is syntactic and stays with the source verdict.
- *The bump stack does not place allocations by itself.* An allocation of `outer` moved below the entry of `inner` is taken from scratch and lies above the inner mark. The innermost rule has to hold where the instruction stands.
- *A check by position alone cannot tell which region an operation was meant for.* It sees that an allocation stands in an open region, and the program above shows that this is not enough. The name is the one fact that ties the lowered operation to the verdict, so it is kept, and kept where no pass can write it.
- *A correct lowering keeps region identity.* Inlining puts the callee's operations where the call stood, and the call passed its innermost region, so an operation that named the callee's region parameter names the innermost region there, and one inside a block of the callee still names that block. This is the difference from the provenance rules, which a correct lowering can fail.
- *A check made before tail calls are selected cannot see a wrong selection.*

What the four properties do not cover is a lowering that computes a different value, for example one that names the wrong value as a block's result. That is the general correctness of lowering, and the differential suite against the evaluator, run on a VM that poisons scratch on region exit (plan M6.8), is the evidence for it.

**Rejected.**

- *The same rules over the same rows, printed from SSA.* It fails correct lowerings, as above.
- *The rules rerun with the summaries of the core program taken as declared.* Retention would have to be carried as a fact about each parameter of each inlined body. That is a second calculus with its own soundness argument.
- *Poisoning and differential runs alone.* [Question 4](#questions-for-the-owner) gives the cases they miss.
- *A region operand that each pass maintains,* with a check that it is the innermost region. A pass that moves an operation and updates its operand passes the check with a dangling result.
- *A static check that every region allocation of the core program is still executed.* That is a property of paths. A count of the allocations that survive is wrong for a branch that constant folding removed and for a block that inlining copied.

## Soundness

This is a written argument, not a mechanized proof. It states what is to be shown, the invariants, the induction, and what each rule contributes, and it ends with the places where it is informal.

### Setting

A program runs as steps of one process, on the machine of gate G3. The process has a frame stack and a stack of region marks. A frame is a window on the frame stack, and a call slides the window. A call, a return and a tail call do not touch the marks: entering a `region` block pushes a mark and leaving it removes the innermost one, and the opening instruction of a scoped call pushes a mark that its closing instruction, or the teardown of the process, removes.

Each mark is a **region instance**; instances are opened and left last in, first out. An object lives in the heap, in the image or in one instance. A capability belongs to the instance its scoped call opened.

- The **reach** of a value is the set of instances that hold an object or a capability reachable from it through fields, itself included. Heap and image objects add nothing themselves.
- An **activation** is one call of a function, from its entry until it returns or is replaced by a tail call. It reads each origin of the function as a set of instances: a block as the instance this activation opened for it; the region parameter as the instance passed; a parameter position as the reach of the argument; the environment as the reach of the values the running closure captured.
- An activation of the code of a `fn` has one parameter more than the core program names: the **closure parameter**, the closure it was called through, which gate G3 makes the first parameter word. The lowered code reads the captures through it. It is an ordinary reference: a root map lists it while a capture is still to be read, and it may be dead before the activation ends. Its reach is the reach of the closure.

**To show (safety).** At every step, every instance in the reach of a live value of a running or suspended activation is open, the closure parameter counted among the values. Then no reference that the program or the interpreter can still use points into a region that has been left. With invariant O below the same holds for every field of an object in an open instance, which the collector reads even when the program cannot reach the object.

### Invariants

- **T, top.** Whenever an activation can name a region by the innermost rule, that region is the instance most recently opened and still open.
- **O, older.** An object in an instance refers only to the heap, the image, and instances opened no later than its own. A heap object and every mutable field refer only to the heap and the image.
- **P, provenance.** For every live value of an activation, its reach lies in the union of what the activation reads its provenance's origins as. A value with empty provenance has empty reach.
- **G, grounded.** If a function retains a parameter position or its environment, every activation reads that origin as the empty set.
- **S, stack.** Every open instance was opened by a frame that is still on the frame stack, and that frame neither returns nor is replaced before the instance is left. For a `region` block the frame is the activation that entered it. For a scoped call it is the frame that executed the opening instruction, which is at the call of the callback or suspended at it until the callback returns, and is then at its closing instruction (gate G3).

Two facts follow and are used throughout.

**The reach of a value does not change after the value exists** (from O). The immutable fields of a region object are fixed when it is built, and mutable fields and heap objects reach no instance.

**What a callee is handed stays open while the callee's frame exists** (from S and P). Take an instance in the reach of an argument or of the closure at a call. It is open at the call, by safety, and its opener is the caller or a frame below it, by S. If the opener is below the caller, it stays suspended until every frame above it has gone, whether or not the caller is replaced by a tail call. If the opener is the caller, the instance belongs to a block of the caller or to its scoped call. For a block, the value that reaches the instance has the block in its provenance (P), so the value lies in the block and so does the call that uses it (scope); a call inside a block is not a tail call, and the caller stays suspended inside the block until the callee has returned. For a scoped call, the call is the call of the callback, which is not a tail call either. This covers the closure parameter as it covers every argument, so the closure of an activation needs no invariant of its own.

### Induction

The induction is on the number of steps executed. The summaries are those of the least fixpoint, which satisfies every rule as an implication; a step uses a summary only as such an implication, so recursion needs no separate argument. A step is the execution of one definition or one operand row of the core program. Property 3 of the construction is what makes this a complete case analysis: a value comes into being only through its one definition. The predicate of [Borrowing types and capabilities](#borrowing-types-and-capabilities) is what makes P a statement about every value that has a reach: a value of a data type holds no reference and no capability at any depth.

*Start.* A process starts in its entry function with arguments copied into its heap (design section 12). No instance is open, every reach is empty, and the invariants hold.

*A parameter, an environment slot.* P holds by the reading of the origin: the reach of a slot's value is part of the reach of what the closure captured. The read goes through the closure parameter, which is live at that point and so, by safety, refers to a closure in the heap, in the image or in an open instance.

*A heap allocation, a heap closure, a standalone value.* The parts and captures are put where only a global value may be (rules 1 and 2). None has a strict origin in its provenance, or the program is rejected. Each open origin in it is thereby retained by this function, so by G it reads as empty, and by P the part has empty reach. O holds for the new object, and P holds with an empty provenance. A standalone value has no part of a borrowing type and so no reach.

*A region allocation, a region closure.* The region named is the innermost (the innermost rule), which by T is the instance opened last. By safety before this step, the reach of every part lies in open instances, and every open instance was opened no later than that one. O holds. The reach of the new value is that instance and the reaches of its parts, which is what rules 1 and 2 give as its provenance, so P holds. The contents of a `ref` built in a region are a store, the next case but one.

*A recursive group of closures.* The members are built in one step: none is a value of the program, and none is an object the collector sees, until every capture of every member is written (an obligation on gate G4). The captures that are not members exist before the step and are as in the two cases above. If the members are heap closures, each captures global values only and the members are heap objects, so O and P hold with empty provenances. If they are region closures, rule 2 makes every member that captures a region member a region closure, and the innermost rule puts them all in one instance, the one opened last; each member's reach is that instance and the reaches of the outside captures, which is the provenance the rules give every member, since each counts the others and itself among its captures.

*A store.* The value is put in a mutable field, where only a global value may be (rule 6). As for a heap allocation its reach is empty. O holds, and no reach changes.

*A copy, a projection, a pattern binding, a join, a flat datatype value.* The reach of the new value lies in the reaches of the values it flows from, whose provenances are united. P holds. For a datatype value this is the reason a field taken from it has the provenance of the whole, and the reason a flat datatype that holds a capability carries the capability's provenance.

*A direct call.* For G in the new activation: if the callee retains a parameter position, the argument there is put where only a global value may be (rule 3), so its reach is empty, as for a part of a heap object; if the callee's code retains its environment, every capture was such a value where the closure was built (rule 2), so the environment's reach is empty. For T: the region passed is the caller's innermost, so the callee's region parameter is the instance opened last, and a callee with no region parameter can name no region until it opens a block of its own. A `fn` body cannot name a region of its context (the scope of region names), so T holds in closures as well. For safety in the new activation: its values at entry are the arguments and, for the code of a `fn`, the closure parameter, and what a callee is handed stays open while its frame exists. S is untouched, because a call opens no instance and removes no frame.

*A return from it.* The provenance of each result position holds only parameters, the environment and the region parameter (rule 5), which are that position's borrow set. By P in the callee, the reach of the result lies in the reaches of the arguments in the borrow set, of the captured values, and in the instance passed. The caller gives the result the provenances of exactly those arguments, of the captures when the closure was built in this activation and of the closure value otherwise (a closure's reach includes its captures'), and of the region passed (rule 3). P holds in the caller. With leaves this is per result position (property 2). The frame that returns has left every block it entered, a block being a syntactic scope with no other way out, and is between the instructions of no scoped call, so it is the opener of no open instance and S holds.

*An indirect call.* The callee is some `fn` code that was checked against a type when its closure was built (rule 4), and by property 4 that type equals the type of the call. If the code retains a parameter position, the type leaves it unmarked, so the argument is tested as for a direct call. If a result position is unmarked in the type, the code's result there borrows only from unmarked parameter positions, whose arguments have empty reach, or from an environment that holds only global values; its reach is empty, as the caller assumes. If the position is marked, the caller gives it the provenances of every argument at a marked position, of the closure and of the region, which cover every borrow the code can have. G for the environment, T for the region passed and safety for the closure parameter are as for a direct call.

*A call of a function behind a signature.* Its marks are its summary (rule 8), and ascription checked the code against them, leaf by leaf of the implementation's types. The client and the code number the same positions, because the specification is read as one contract for the arguments the code declares.

*A call of a native function.* A native function is a step of the program like any other, so what is required of it is what every other step was just shown to do: keep the invariants. Its marks say which of its effects the caller accounts for. The obligation has five parts, and it holds at every point where the program, the collector or the engine can observe the process, not only when the function returns.

1. **It keeps O.** It allocates only in the heap and in the instance passed. An object it builds in that instance refers only to the heap, the image and open instances, and what it puts in a heap object or writes to a mutable field reaches no instance.
2. **It leaves no reference into an instance outside the process's own objects and frames.** When it returns, no native state refers to an object of an instance: not to an argument, not to anything reachable from one, and not to anything the function allocated. What the engine keeps for an open scope names its resource by scalars and is no such reference (gate G3).
3. **Its result reaches what its marks say.** A result at an unmarked position reaches no instance. A result at a marked position reaches only the instance passed, when the function takes a region, and only what the arguments at marked positions reach, when it takes none.
4. **It changes nothing else.** Every object that existed before the call still exists, in the same place unless the collector moved it, with the references it had. The one exception is a mutable field that the operation exists to write, and part 1 covers what is written there.
5. **It runs program code only as a scoped operation,** which is the case after the next.

With these, O holds for what the function built or wrote (1). P holds for the result (3). No reach changes, and every reference the caller or an older object held before the call is still good (4). T and S are untouched, because the function opens and leaves no instance. And when an instance is left later, nothing outside the process's objects and frames refers into it (2).

Each part excludes a function that the others allow. A function of type `region -> int` that allocates in the region passed and keeps the offset of the object in native state breaks only part 2: it retains no argument, its result is data, and its allocation is where it may be. A function that allocates an object in the region and a heap object with an immutable field that points to it breaks only part 1. A function that keeps no pointer and returns a view of an argument through an unmarked result breaks only part 3. Nothing forbids an alias that existed before the call: the caller of `Bytes.length b` still holds `b` afterwards, and part 4 says it may (H6 of the second review).

*Leaving a `region` block.* Let the instance be I. The result of the block has no provenance origin for the block (rule 5), and by scope none for a block nested in it. Every other origin of this activation reads as a set fixed before I was opened: an enclosing block's instance, the instance passed, the reach of an argument or of a capture. Reaches do not change, so none of them contains I. By P the result does not reach I. Every other value live after the exit was defined before the block, by scope (validation in the compiler, `operand_outside_its_block` in the contract), and so does not reach I. The block is left by the activation that entered it (S), which is the running one, so every frame that was above it while the block was open has gone, and its values and its closure parameter with it. Suspended callers hold only values, closure parameters among them, that existed before I was opened. By O no object outside I refers into I, and by part 2 of the native obligation no native state does. Nothing refers into I when it is left, and safety, T and S hold after the step.

*A scoped call.* In the core program it is a call of a native function, the scoped operation, with the callback among its arguments. Gate G3 lowers it to three consecutive instructions, an opening instruction, an ordinary call of the callback and a closing instruction, and the process can be observed, paused or ended between any two of them. The step is therefore five.

- *The open.* The opening instruction either declines, faults or opens. If it declines it acquires nothing and opens no instance, and the result of the operation is the error its declaration gives, bounded by its marks as the result of any native function is. If it faults the process ends. If it opens, it acquires the resource, pushes a mark, places the descriptor in the new instance I and writes the arguments of the callback. I is now the instance opened last (T), its opener is this frame (S), the descriptor refers to nothing in a younger instance (O), and every argument the operation hands to the callback reaches only I, the heap and the image. That last is the operation's own obligation, and it is why every parameter of a scoped callback type is marked `local`.
- *The call of the callback.* It is the direct or the indirect call above, with every argument of a borrowing type at a parameter marked `local`, so inside the callback each is a strict origin. The callback takes no region, so it can name none until it opens a block of its own (T). The frame that opened the scope is suspended at this call.
- *Inside the callback.* Its steps are the steps of this induction. Its blocks are instances above I, and its last call may be a tail call, which removes its frame and no mark.
- *The callback has returned.* Its result is in the slots of the frame that opened the scope, and I is still open. No result position of the callback type is marked `local`, so by the argument for an indirect call the result has empty reach: a result that holds the resource, such as `Err w`, would borrow from a parameter marked `local`, and the callback would not fit its type. The frames of the callback and of everything it called have gone.
- *The close.* The closing instruction acts on the result, releases the resource, removes the mark and writes the result of the operation. When I is left nothing refers into it: not the callback's result, not a value of this frame or of a frame below, all of which existed before I was opened, not the heap or an older instance (O), and not native state (part 2). The result of the operation does not reach I either: part 3 bounds it by what the arguments of the operation reach, and none of them reaches an instance that did not exist when they were passed.

This holds for a capability exactly as for a loaned view, because a capability has a reach. Nothing in it depends on where a frame lies: the mark is the only record of the scope, and no call, return or tail call touches a mark.

*A tail call.* A call inside a `region` block is not a tail call (design section 5), and the call of a scoped callback is not one either, so the frame that is replaced is the opener of no open instance, and S holds. Every instance that an argument or the closure of the callee reaches was opened by a frame below, and stays open. The marks are the same before and after, so T holds for the callee as for a call.

*A send.* The message is copied in one step (design section 12). No reference crosses.

*The deadline of a scope passes.* The resource is not reclaimed under a live borrower. The engine ends the process at a step boundary first, or, when a native operation is using the block, waits for it to return (design section 13). The step boundaries include the two that the lowering of a scoped call adds: after the open and before the call, and after the callback has returned and before the close. At either the operation is abandoned, whatever the callback returned. So an expiry is the end of the process, and no step of a running program sees a resource that has gone.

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
| Scope | That only the block's result is live when a block is left; that a call which is handed a value of a block lies in the block |
| A call inside a block is not a tail call | S for a block, and with it that a callee's arguments and closure stay open |
| The three instructions of a scoped call (gate G3) | S for a scope; that the scope is still open when the callback has returned |
| The obligation of a native function | O, P and safety across a call that the check cannot read |
| One predicate for borrowing types | That every value with a reach has a provenance, a capability inside a flat datatype included |

### Where the argument is informal

- The steps are named by the definitions of the core program. No operational semantics of the core program is written down, and nothing here is machine checked.
- Type soundness of the core language, with marks as part of types, invariant mutable containers and the value restriction, is assumed, and so is the type checker's scope rule for region names.
- The obligation of a native function is an assumption with five parts. The check cannot read native code. The evidence is a test of each Basis primitive and each import against the parts its marks rely on. The evaluator has its own implementation of every primitive, so it tests the declared marks against what the primitive means, and not the native code.
- The rewrites that produce the core program are assumed to preserve the meaning of the typed tree. The evaluator's dynamic check is the test of that.
- Lowering after the verdict is assumed to keep the four properties of [After the verdict](#after-the-verdict) and to compute the values the core program computes.
- The machine is taken from the note of gate G3 as it is written: a frame is a window, the closure is the first parameter word, marks belong to the process, and a scoped call is three instructions with the close as the commit point. That a recursive group is not visible before it is complete is an obligation on gate G4.
- Environment and datatype values are each one origin. That is a loss of precision, in the safe direction.

## Concurrency and failure

The check is a pure function of the core program, made when the program is compiled. It has no concurrency and no state.

At run time the rules assume nothing about scheduling. Preemption at any step and a collection at any reservation are steps of the induction above and change no reach. The expiry of a scope ends the borrower before its resource is reclaimed, or waits for the bounded native operation that uses it. A process can be paused or ended between any two instructions, including the two boundaries inside a scoped call: after its open and before the call of the callback, and after the callback has returned and before the close. Ending it there abandons the operation and removes the scope's mark in the teardown (gate G3). A fault ends the process and releases every region with it, so no partly left block is ever observed.

## Costs

One rule gives every count: **a `fn` expression allocates one closure each time it is evaluated, unless its environment is empty.** The environment of a `fn` is the leaves of the variables it captures. A `fn` with an empty environment that is not written with `at` is an image constant and allocates nothing. `unit` has no leaf, so a `fn` that captures only `()` has an empty environment.

| Operation | Cost |
|---|---|
| A call of a known function with all its arguments | One direct call. No closure is built for the call; what the function itself allocates is its own. |
| A use of a closed known function of `n` arguments with `k` of them, `k` at least 1, completed once, one argument at a time | One heap closure at once, and one more for each further argument but the last: `n - k` in all, when every argument has a leaf. A closure whose captured arguments have no leaf is an image constant: for `fun f () x = x`, `f ()` allocates nothing. |
| The name alone of a closed known function, completed once, one argument at a time | `n - 1` heap closures as the arguments arrive, with the same exception. None when `n` is 1. |
| An intermediate closure applied more than once | Each application evaluates the next `fn` again and builds its closure again. |
| The same uses of a nested function that uses variables of its enclosing function | Decided by question 1. If such a function never builds a closure by itself, its `fn` captures those variables: `n - k` heap closures with `k` at least 1, and `n` for the name alone, so `List.map f xs` builds one. |
| A `fn` given directly to a combinator of `Result` or `Option` | No closure. Written with `at r`, one closure in `r`. |
| A call of a Basis primitive that takes a region | One call. What it allocates in the region is the documented size of its result. |
| The check | One count of the leaves and nodes of each type, with nothing walked over 256 leaves or 4,096 nodes; one validation pass over the core program; one fixpoint over its definitions. No pass over source or over types beyond that. |
| The rewrites | A use of a known function adds at most one `fn` for each argument the function declares, and a `fn` captures at most the leaves of the variables in scope, each of a type within the bound. Instances stay under the caps of design section 8. Nothing else is generated: no function stands between a client and a structure. |

"Closed" means that the function uses no variable of an enclosing function. The rows up to the Basis primitive are counted by tests (below). Host compile time is not a target (the working agreement prefers the simplest correct design on the host), but the two bounds on a type keep a short program from asking for unbounded work.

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
| A function of a structure used with fewer arguments than it declares, with a local value among them | As any partial application, whether or not the structure has an opaque signature; the diagnostic gives the number of arguments the function declares |
| A local value passed to a Basis function that retains it, such as a list to `List.map` whose elements go to an unmarked parameter of the function given | The argument, the parameter that retains it, and the call inside the Basis function that makes it retained |
| A type of more than 256 leaves or 4,096 nodes | The type, the binding, the count and the bound; declare a datatype for the group, which is one leaf and one node |

Failures that are not about the user's program:

| Failure | Result |
|---|---|
| The core program fails validation | Compiler error: the binder and the validation rule |
| A pass makes or changes a region operand | The compiler does not build |
| The lowered program does not keep region identity, extent or frame replacement | Compiler error: the instruction and the rule |
| A scoped interface of the Basis or of a generated signature has a callback parameter of a borrowing type that is not marked `local`, a callback result marked `local`, or a callback that takes a region | Build error that names the interface and the property |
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

Round 2, N03; L2 of the first review.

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

Round 3, C4; C1 of the first review. Inside `Tx.send (tx, done, fn w => …)`, `w` is a parameter marked `local`.

| In the callback | Verdict |
|---|---|
| `Buffer.buildInto (w, <<…>>)` | Accepted: the parameter of `buildInto` is marked `local` |
| `cell := w` | Rejected by rule 6 (`local_in_mutable_field`) |
| `saved := SOME w`, with `saved : writer option ref` | Rejected by rule 6: `writer option` borrows, and `SOME w` has the provenance of `w` |
| `fn () => Buffer.written w` | Rejected by rule 2 (`heap_closure_captures_local`) |
| `fn w => Err w` as the callback | Rejected by rule 4 (`fn_use_result_borrows`): the callback's result type is `(unit, writer) result`, which borrows, its result position is unmarked, and the result borrows from the parameter marked `local` |
| `fn w => Err (fn () => Buffer.written w)` as the callback, at the result type `(unit, unit -> int) result` | Rejected by rule 2 (`heap_closure_captures_local`): the closure in the error is a heap closure and captures `w`. This is the case the G9 note asks of this gate |

None of this depends on how a writer is represented, and each row is tested with a writer held as a scalar and as a reference. `fn w => w` is not a test of confinement: it has the wrong result type whatever the rules say.

### pack

H1 of the first review. The ascription is to be rejected.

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

The same pair of verdicts holds for two other implementations of the structure, each complete:

- `type t = unit * bytes`, `fun pack x = ((), x)` and `fun get ((), x) = x`, where the `bytes` is result position 1;
- `type t = {a : bytes, b : bytes}`, `fun pack x = {a = x, b = x}` and `fun get {a, b} = a`, where the unmarked signature gives one finding for each of the two positions.

### A call through another type

H2 of the first review. The facts of `reject_r1_higher_order`, with the parameter `f` of `apply` given a function type whose result is unmarked while the closure passed to it is built at a type whose result is marked: the argument and the parameter are not of one function type, so the set fails `function_type_differs` and no verdict is read. No source program prints these facts, because the type checker refuses the call of `apply`; in the compiler the same mismatch, built through the unvalidated constructor, fails validation.

### through

H2 of the second review. To be rejected.

```sml
val id : local bytes -> local bytes = fn x => x

val pass : (local bytes -> local bytes) -> (local bytes -> local bytes) = fn f => f

val through = pass

fun escape input =
  region r limit 128 in
    let
      val tmp = Bytes.copyIn (r, input)
      val f = through id
    in
      f tmp
    end
  end
```

`through` is an alias, so `through id` is a call through its type. Its one result position holds a function value, unmarked, so `f` is global, and its function type is the one that the type of `through` states for that position: `local bytes -> local bytes`. `f tmp` is a call through that type, its result borrows from `tmp`, and the block's result borrows from the block (`block_result_borrows_block`).

The facts of this program, with the `function` row of `f` changed to `local bytes -> bytes`: the result of the call through the type of `through` and the `type_result_function` of that type at its position do not state one function type, so the set fails `function_type_differs`. That is its only finding, because with the changed type the result of `f tmp` is global and the escape is no longer derived.

### List.map

C1 of the second review. Both to be rejected.

```sml
fun leak input =
  region r limit 256 in
    let
      val b = Bytes.copyIn (r, input)
      val xs = (b :: []) at r
    in
      List.map (fn x => x) xs
    end
  end

fun save (cell : bytes list ref, frame : local bytes) =
  region r limit 128 in
    let
      val xs = (frame :: []) at r
    in
      cell := List.map (fn x => x) xs
    end
  end
```

`List.map` is written in SMLMicro, `fun map f xs = case xs of [] => [] | x :: rest => f x :: map f rest`, and is checked through its body at the instance `bytes` to `bytes`. Nothing written marks the parameter of `f`, so it is unmarked under every answer to question 3. The call `f x` passes `x` to a parameter that the type lets its function retain, `x` has the provenance of `xs`, because a list is a datatype and one value, and so `map` retains `xs`. In `leak` and in `save` the list is local to `r`, and the call of `map` is rejected (`local_argument_retained`). Where an answer to question 3 lets a caller give `f` a type with both positions marked `local`, the result of `f x` borrows from `xs` and is stored in a heap cell of the result list, so `map` retains `xs` again and the verdict is the same.

To be accepted:

```sml
fun bump input =
  region r limit 256 in
    let
      val xs = (1 :: []) at r
    in
      List.map (fn n => n + 1) xs
    end
  end
```

At the instance `int` to `int` the elements are data. `map` reads `xs` and retains nothing, its result is a heap list of integers, and it leaves `r`.

Declared as one allocation in the heap that reads its two operands, `map` would have an empty provenance in all three programs, and `leak` would return a heap list whose element lies in `r`.

### later

H4 of the second review.

```sml
structure A :> sig val later : local bytes -> unit -> int end = struct
  fun later b () = Bytes.length b
end

structure B :> sig val later : local bytes -> unit -> int end = struct
  fun later b = let val n = Bytes.length b in fn () => n end
end

structure C :> sig val second : int -> local bytes -> bytes end = struct
  fun second i x = x
end
```

| Use, with `tmp` in a region `r` | Verdict |
|---|---|
| `A.later tmp ()` | Accepted. `A.later` declares two arguments, the call supplies both, and the contract of two arrows has one parameter position, marked, and no result position of a borrowing type |
| `A.later tmp` | Rejected by rule 2 (`heap_closure_captures_local`): one argument of two, so the use is `fn () => A.later tmp ()` on the client's side, a heap closure that captures `tmp` |
| `B.later tmp` | Accepted. `B.later` declares one argument. The contract of one arrow has one parameter position, marked, and one result position, the function, unmarked. The result is a global function value, and it may leave `r` |
| `B.later tmp ()` | Accepted: the call above, and then a call through `unit -> int` |
| The ascription of `C.second` | Rejected (`fn_use_result_borrows`, at result position 1): the contract of two arrows has parameter position 2, marked, and result position 1, unmarked, and the result borrows from that parameter |

Inside `B`, the `fn` captures an `int` and is a heap closure with no capture of a borrowing type. Written `fun later b = fn () => Bytes.length b`, the heap closure would capture `b`, so `later` would retain a parameter that the specification marks `local`, and the ascription would be rejected (`fn_use_retains_local_param`), whatever a client does.

A binding that is not a known function has no contract: with `val later = if fast then f1 else f2` in the structure, `later` is a function value of the specification's type, `f1` and `f2` are each built at that type, and a client's `M.later tmp ()` is two calls through types.

### Count

H3 of the first review. To be accepted.

```sml
datatype t = Count of int | Both of int * int ref

fun make n = Count n
```

`t` is flat and borrows, because `Both` holds a ref. `Count n` is built from an `int` alone, so its definition is `standalone`: it has no provenance and no reach, and `make` returns a global value. `Both (n, cell)` is a `flow` from `cell`.

### use and demo

H5 of the first review. To be accepted, whatever lowering then does.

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

H7 of the first review.

```sml
val id : bytes -> bytes = fn x => x
…
  val v = id tmp        (* tmp lies in region r *)
```

`id` is a known function. `id tmp` is a direct call, checked with the summary: nothing is retained, and `v` has the provenance of `tmp`. Accepted, and `v` may not leave `r`. With `val g = id`, `g` is a function value of type `bytes -> bytes`, `g tmp` is a call through that type, and it is rejected: a local argument at an unmarked parameter (`local_argument_retained`).

### A closure that stores one capture and reads another

Round 2, N04.

```sml
fun f (saved : bytes ref, banner : bytes, input) =
  region r limit 128 in
    let
      val tmp = Bytes.copyIn (r, input)
      val k = (fn () => (saved := banner; inspect tmp)) at r
    in
      k ()
    end
  end
```

`saved`, `banner` and `tmp` are variables of `f`, so the closure captures all three. A top-level constant in the place of `banner` would be named directly and would be no capture. Rejected: the environment is one origin, the body retains it, so every capture must be global and `tmp` is not (`closure_retains_local_capture`). The rejection is sound and conservative, and it is the limit design section 5 accepts for 0.1. An environment slot per capture would accept it; that is recorded as an idea in the tracker items.

### A pair of pairs

M5 of the first review. To be rejected, in bounded time.

```sml
val a = (x, x)
val b = (a, a)
…                (* thirty bindings *)
```

The type of the thirtieth binding has 2^30 leaves. The counts of each binding are sums of counts already known, taken with checked arithmetic. With `x` of one leaf, the eighth binding has 256 leaves and 511 nodes and is accepted; the ninth has 512 leaves, and the diagnostic is given there. No leaf of that type is ever made.

H7 of the second review gives two programs that have few leaves and as many nodes.

```sml
val a0 = ()
val a1 = (a0, a0)
…                (* thirty bindings *)

type t0 = int
type t1 = t0 -> t0
…                (* thirty abbreviations *)
```

Every `a` has no leaf, and every `t` is one leaf. Binding `n` and abbreviation `n` have 2^(n+1) - 1 nodes each: the eleventh has 4,095 and is accepted, and the twelfth has 8,191 and is rejected with the diagnostic, before any type of that size is walked, compared or printed.

## Changes to spec/locality

A separate item aligns the specification once, after the owner's answers. It makes these changes.

**Schema.** As in [Rows](#rows): results, block results, returns and type results by position; `env` and `capture` by slot; `standalone`; `type_region`; `type_param_function` and `type_result_function`; `store` as a site; `scoped(type)` for `loan(type, view)`; `native` and `ascribed` for `declared` and `use_at`; a type on `closure`; `function`; `indirect` without a type; `send`, `env_read` and `capture_region` removed. A Basis primitive is a call of a `native` function and no longer a `region_alloc`. Every row that names a value, a block, a region or a call names it together with its function, as `param` and `return` do, so that one of another function is a `Dangling` finding. That covers the three relations the tracker names and the ten others listed above. Every definition relation but `flow` is keyed by its value.

**Rules.**

- Summaries by result position: `borrows(fn, result, index)`, `borrows_env(fn, result)`, `borrows_region(fn, result)`, and the provenance of each `call_result` from the borrow set of its position.
- An indirect result by position, with the marks of the target's function type: a `type_result` marked `local` borrows from every argument at a marked position, from the target and from the region. The same for an `ascribed` function, without a target.
- A result of a `native` function by position: a `type_result` marked `local` borrows from the region passed when the type has `type_region`, and from every argument at a marked position when it has none.
- `local_borrow` and `fn_use_result_borrows` by result position, for each `closure` and each `ascribed` row, without the exception for loan types. `fn_use_retains_local_param` for each `ascribed` row: the code of a `closure` has the marks of its type on its parameters (`positions_differ`), so a parameter that the type marks is strict in the code and a retention of it is reported there.
- The integrity constraints of [What gives a set of rows its integrity](#what-gives-a-set-of-rows-its-integrity), with the edges and the closure of a code as derived relations. The README says which labels are integrity findings; a set of facts with one has no verdict, and no finding suppresses another.
- Removed: `captured_region`, the second rule of `region_origin`, the exception for a captured region in `region_not_innermost`, `closure_captures_region`, `block_result_borrows_nested_block`, `result_borrows_block`, `loan_result_not_global`. Renamed: `loan_view_not_local` to `scoped_parameter_not_local`, which now reads every parameter position.

**Three suites.** The cases divide by what they are a test of.

1. *Source cases.* Each is a source program that the type checker accepts, the facts of its core program, and its findings. These are what M6.5 runs through the compiler and the evaluator.
2. *Integrity cases.* Each is a source case with one edit to its facts, and the complete list of findings. No source program prints them.
3. *Cases of the type checker and of validation.* A region name out of scope, two types with different marks, an unsendable type, a type over a bound, a scoped interface that breaks one of its three properties, and an ill-formed core program are refused before any facts exist. They are tests of M6.2, M6.4 and M5.4 and are not in `spec/locality`. `reject_r2_closure_captures_region_name` moves here.

**Sources to correct.** The sources of the present cases are comments, and several are not programs of the language. `accept_region_points_at_heap` and `reject_heap_object_holds_region_value` treat a tuple as a heap object; `accept_inner_points_at_outer`, `reject_inner_object_leaves_both_blocks` and others apply `at` to a tuple, which design section 5 rejects; the mutual-recursion cases use a top-level mutable ref, which the language does not have; and the two `reject_guard_*` cases have no source at all. The first three kinds are rewritten with a boxed datatype in place of the tuple and a ref owned by the process in place of the global one. The guard cases become integrity cases. A region closure whose result may be local, as in `reject_r1_closure_returns_capture`, is given a written type, so that the verdict of its case does not wait for question 3.

Four cases change with the new rows, and their findings are derived again (M3 of the second review).

- `reject_recursive_region_closure_returns_itself`. The field of `Walker` is `unit -> walker`, with an unmarked result, and with a type on its `closure` row the closure is checked against that type where it is built: it returns itself, a region closure, so the case would gain `fn_use_result_borrows` beside the escape. The field becomes `unit -> local walker`, and the case keeps its one finding, the escape of rule 5.
- `reject_fn_use_retains_local_param`. `Frames.each stash` uses a `fun` as a value, which is `fn x => stash x` at `local bytes -> unit`; its call of `stash` fails `local_argument_retained`, and nothing fails `fn_use_retains_local_param`. The case becomes an ascription, `val stash : bytes ref * local bytes -> unit` over `fun stash (cell, x) = cell := x`, which is the one place where that constraint can fire.
- The two mutual-recursion cases call `pong` with 3, and the run reaches the store in `ping` through `ping 2`, `pong 1` and `ping 0`. The rewrite with a ref owned by the process keeps a count for which the store is executed, so that the evaluator sees it.
- `accept_send_local` loses its `send` row and becomes a call of a native function.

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
- `bump`: `List.map` over a list of integers that lies in a region, with a result that leaves it.
- `A.later tmp ()`, `B.later tmp` and `B.later tmp ()`, with `tmp` in a region.
- `make` and `use` of [After the verdict](#after-the-verdict).
- A value copied by `Bytes.copyIn` from a parameter marked `local`, then returned by a function that takes the region: the result borrows from the region and not from the parameter.

**Source cases that reject.**

- `lengthLater` as a value at `local bytes -> (unit -> int)`: `heap_closure_captures_local`.
- `choose tmp`: `heap_closure_captures_local`.
- `swap` called through a function type whose positions are all marked: `block_result_borrows_block`.
- `keepP`, the pair as a flat datatype: `block_result_borrows_block`.
- A writer stored in a ref; stored as `SOME w`; captured by a heap closure; returned as `Err w`; captured by a heap closure that is returned in the error, `Err (fn () => Buffer.written w)`: `heap_closure_captures_local`.
- `pack` ascribed `local bytes -> t`: `fn_use_result_borrows` at result position 2. With the record of two fields: one finding at each position.
- `pack` ascribed `local bytes -> local t`, and `escape`: `block_result_borrows_block`.
- `g tmp` with `val g = id`: `local_argument_retained`.
- A call that passes an outer region to a native function of type `region -> int`: `region_not_innermost`.
- `leak` and `save` with `List.map`: `local_argument_retained`, at the list.
- `escape` with `through id`: `block_result_borrows_block`.
- `A.later tmp`: `heap_closure_captures_local`. The ascription of `C.second`: `fn_use_result_borrows` at result position 1.
- The two-capture closure of [A closure that stores one capture and reads another](#a-closure-that-stores-one-capture-and-reads-another): `closure_retains_local_capture`.

**Integrity cases.** Each is one base case, one edit to its facts, and the complete list of findings, written in the test as the existing `db.with` test writes its edit. Findings are not ordered, so a base that has a finding of its own keeps it unless the edit removes what it was derived from; the bases below are chosen so that the list is the integrity finding alone, and the table says so where a base's own finding goes. The lists are derived by hand from the contract. The alignment confirms each or records the difference as a finding of the specification.

| Base | Edit | Complete findings |
|---|---|---|
| `reject_r1_closure_returns_capture` | `call_env` removed from the call of the closure | `call_env`. The escape of the base is no longer derived |
| A function that builds `fn () => n` over an integer `n` and calls it (accepted) | `call_env` removed from the call | `call_env` |
| `accept_direct_call_of_region_closure_over_heap_value` | `call_env` changed from the closure to the byte string it captures | `call_env`: the operand is no closure of the callee's code |
| `accept_region_closure_returns_heap_capture` | The `capture` of the closure removed | `captures` |
| `accept_alloc_in_region_param` | `call_region` removed from the call of `mk` | `call_region` |
| `accept_alloc_in_region_param` | `call_region` removed from the call of `Array.newIn` inside `mk` | `call_region` |
| `accept_first_returns_outer` | The second `call_arg` of the call of `first` removed | `call_args` |
| `accept_first_returns_outer` | `direct` removed from the call of `first` | `call_target` |
| `keepP` | The `flow` into `a` removed | `value_undefined`. The escape of the base is no longer derived |
| `accept_region_closure_returns_heap_capture` | `region_alloc` removed from the closure | `value_undefined`. The closure is a heap closure for the rules, and it captures a global value |
| `keepP` | The `flow` into `a` replaced by `flow(a, a)` | `value_defined_by_itself` |
| `accept_first_returns_outer` | The `block_result` of `r` given its `out` as its inner value as well | `value_defined_by_itself` |
| `accept_first_returns_outer` | The first `call_arg` of the call of `first` changed to the result of that call | `value_defined_by_itself` |
| `keep` with `swap` | The `call_result` at position 2 moved to position 3 | `call_results` |
| `accept_first_returns_outer` | The result of the call of `first` given a `heap_alloc` as well | `value_defined_twice` |
| `keep` with `swap` | The call of `swap` given a `call_result` that names `tmp`, the result of the call of `Bytes.copyIn` | `Duplicate` |
| `pack` ascribed `local bytes -> local t`, with `escape` | The `ascribed` row removed | `call_args`, `call_results`: the function the client calls has no positions. The escape of the base is no longer derived |
| `reject_r1_higher_order` | The parameter `f` of `apply` given a function type whose result is unmarked | `function_type_differs`. The escape of the base is no longer derived |
| `escape` with `through id` | The `function` row of `f` changed to `local bytes -> bytes` | `function_type_differs`. The escape of the base is no longer derived |
| A writer returned as `Err w` | The `type_result` row of the callback type removed | `positions_differ`: the code returns at a position the type does not have. `fn_use_result_borrows` of the base has lost its premise |
| `pack` ascribed `local bytes -> t` | The `return` of `pack` moved from position 2 to position 3 | `positions_differ`, once for each of the two positions. `fn_use_result_borrows` of the base is no longer derived |
| A writer used inside its callback | The `closure` row of the callback removed | `function_type_differs`: the argument at the callback position of `Tx.send` is no function value |
| `accept_inner_points_at_outer` | `outer` stated `within` `inner` as well | `blocks_nest_in_a_cycle`, once for each block |
| `accept_summarize`, with one more function | A value of the other function as a `call_arg`, as the inner value of a `block_result`, as its `out`; a block of the other function in a `within`; a region of the other function in a `region_alloc` | `Dangling`, one test each (the refactoring leftovers, and the facts of a captured region) |
| A join of two pairs by component (accepted) | `within` removed from one joined leaf | `operand_outside_its_block` |
| A function that builds `ref 0 at r` and reads it inside `r` (accepted) | `within` removed from the ref | `region_not_innermost` |
| `accept_call_after_block` | The call that follows the block given the array of the block as an argument | `operand_outside_its_block` |
| `reject_guard_inner_value_in_outer_result`, `reject_guard_return_of_block_value` | None: the facts as they stand | `operand_outside_its_block`, one test each |
| A scoped callback type of an accepted case | One parameter position changed to unmarked; one result position changed to `local`; `type_region` added | One test each: `scoped_parameter_not_local` with `positions_differ`, because the callback's code still marks the parameter; `scoped_result_local`; `scoped_takes_region` with `positions_differ`, because the code takes no region |
| Accepted cases | One branch of a join removed; one store removed; the one `part` of an allocation removed; the `scoped` row of a callback type removed; the type of a function value changed where it is taken out of a datatype; a `call_arg` changed to another value of the same block and type | No integrity finding: the result is another program. The test states this, so that the limit of the contract is on record |

A closure row cannot lose its type alone, so there is no edit for it. The recursive cases keep their findings: the `call_env` of a closure's call of itself names the environment slot that holds the closure, which is a closure of the callee's code by one capture edge.

**README.** The schema and the rules table follow the above. "No scoping" leaves the list of abstractions; "No types" narrows to "the facts carry the function type of a function value and no other type; type agreement is validated in the compiler". The row for "A region is not a value" says that the rule is the type checker's. The findings N1, N2 and N3 close: design section 5 says which environments rule 4 counts, that a closure's captures include itself, and that an escape is reported once for each block. "Basis allocation primitives are allocation sites" leaves the list of abstractions: a primitive is a call of a native function. The findings of this gate are added: absence meant global; operands were not tied to a function; scope was assumed; a result was one value; a function value was not tied to the type it is called at, and a function-valued position of a type had no type of its own; code and the type it is checked against could have different positions; a definition could depend on itself through a call or a block result; an illegal capture of a region was stated in order to be rejected; the facts were described as coming after closure conversion; a Basis function that allocates was an allocation with the parts the compiler knows, which loses the borrows of a function such as `List.map`; the sources of several cases were not programs of the language.

## Tests M5 and M6 derive

Each test is paired with a seeded fault that it must catch. The seed is planted in the code under test, the test is seen to fail, and the seed is removed.

| Test | Passing case | Seeded fault it catches |
|---|---|---|
| Closure counts (M5.4) | The rows of [Costs](#costs): a call with all arguments builds no closure; `choose a` builds one heap closure; `f ()` with `fun f () x = x` builds none; `List.map f xs` with a closed `f` of one argument builds none; with `fun pick3 a b c = a`, `val k = pick3 a` builds one closure and each of `k b c` and `k b' c` builds one more; `Option.map (fn x => …) v` builds none, and `Option.map ((fn x => x) at r) v` builds one closure in `r`. Each count is the same with every optimization off and on | The intermediate closure built on a call with all arguments: one allocation where none is allowed. The combinator rewrite applied to a `fn` written with `at r`: no closure in `r` where one is counted |
| Where an application ends (M5.4) | `(choose a) b` is one call and allocates nothing; `let val k = choose a in k b end` allocates one heap closure | Parentheses taken to end an application: `(choose a) b` allocates a closure |
| Rewrites agree with the evaluator (M5.4) | Programs with partial applications and with names used as values give the evaluator's results, with arguments evaluated left to right and once | Arguments of a partial application evaluated when the closure is called: an effect is seen twice or late |
| Type bounds (M5.4) | The three programs of [A pair of pairs](#a-pair-of-pairs), thirty steps each: pairs over a value of one leaf, pairs over `()`, and abbreviations `type t = s -> s`. Each is rejected with the diagnostic at the step the section names, within the time and memory limit of the test. The step before it compiles | The count taken after expansion: the limit of the test is exceeded. Leaves counted and nodes not: the second and third programs exceed the limit |
| Validation (M5.4, extended in M6) | The core program of every test program validates | One ill-formed core program for each rule, built through the unvalidated constructor: a use outside its block; a region of another function; an operand of another type, among them a function value called at a type with other marks; a `fn` with a capture left out; a call with a leaf left out |
| The checker cannot read an unvalidated program (M5.4) | The compiler builds | A negative compile test: a call of the checker on the unvalidated type does not compile |
| Region names (M6.2) | `copy r input`, `(copy r) input` and a `fn` that takes a region parameter are accepted. A `fn` that names a region of its context, `let val k = copy r in k input end`, `copy` passed as a value and `Option.map (fn x => Bytes.copyIn (r, x)) v` are each rejected with the type checker's diagnostic | The scope rule not applied to the `fn` that a partial application stands for: `let val k = copy r in k input end` reaches validation, which fails with a compiler error where the diagnostic is due. The scope rule applied after the combinator rewrite: the `Option.map` program is accepted |
| Matrix (M6.5) | The compiler's findings on every source case equal the findings of `spec/locality` on the facts the compiler prints for it, and both equal the findings the case expects | Each rule disabled in the compiler's checker in turn: a named reject case is accepted |
| Integrity of printed facts (M6.6) | No integrity finding on the facts printed for the matrix and for generated programs | The printer made to skip `call_env`, then `capture`, then `call_region`, then a call with no operand of a borrowing type: the constraint of that name fires, and for the last the case that passes an outer region to `region -> int` is accepted |
| Curried use (M6.5) | `lengthLater tmp ()` and `delay` alone are accepted | `run` checked with the summary of `lengthLater` in place of the rewrite: `run` is accepted |
| Known functions (M6.5) | `id tmp` is accepted and `v` is local to `r` | A binding with a written type called through the type: `id tmp` is rejected |
| Components (M6.5) | `keep` with `swap`, in its three spellings | One borrow set for the whole result: `keep` is rejected. Position matched to position: with `fun pick (x, y) = (x, x)`, the `a` of `val (_, a) = pick (tmp, outer)` leaves the region of `tmp` |
| Positions through an abstract type (M6.4) | `pack` ascribed `local bytes -> local t` passes, with `t` a pair with a leading `int`, a pair with a leading `unit`, and a record of two byte strings | The result of a signature numbered from its written type: `pack` ascribed `local bytes -> t` passes, `escape` is accepted, and the evaluator reports the use of `a` after the block |
| Marks at depth (M6.2, M6.4) | Through each of a datatype field, an `option`, a ref, an array, a returned closure, a polymorphic identity, an abstract type and a signature, a function value with equal marks passes and one with other marks is a type error | Mark comparison skipped under one type constructor: `Thunk f` with `f : unit -> local bytes` type checks |
| Flat values (M6.5) | `make` is accepted and prints `Count n` as `standalone`; `ref 0` prints as a `heap_alloc` with no `store` | A flat construction with no field of a borrowing type printed with no definition: `value_undefined` |
| Basis functions through their bodies (M6.5) | `bump` is accepted and its result leaves the region. `leak` and `save` are rejected at the list they pass to `List.map` | `List.map` given a declared summary in a test Basis, a heap allocation that reads its operands: `leak` is accepted, and the evaluator reports the use of the element after the block |
| Opaque functions (M6.4) | The rows of [later](#later): `A.later tmp ()`, `B.later tmp` and `B.later tmp ()` are accepted, `A.later tmp` and the ascription of `C.second` are rejected, and a structure whose `later` is a `val` that selects between two closures is called through its type. Each program gives the evaluator's results | The number of arguments read from the arrows of the specification: `B.later tmp` is rejected, and with a `later` that has an effect before its `fn`, the effect is seen late. The contract of `C.second` numbered from the outer arrow alone: the ascription passes |
| Scoped interfaces (M6.4) | Every scoped operation of the Basis and of a generated test signature is read without a finding | A test Basis with a scoped callback whose parameter is unmarked, one whose result is marked `local` and one that takes a region: each is refused with the interface and the property named |
| Capabilities (M6.5, with the test scoped call of M6.10 and the test writer of M7) | The rows of [A writer](#a-writer), each with the test writer represented as a scalar and as a reference | Classing by slot kind: with the scalar writer, `saved := SOME w` and `fn w => Err w` are accepted |
| Native summaries (M6.5) | For each Basis primitive with a parameter or a result of a borrowing type: a program that relies on each of its marks is accepted, and one that needs the opposite mark is rejected. A copy made by `Bytes.copyIn` from a parameter marked `local` and then stored in the heap is rejected with one origin, the region | `Bytes.slice` declared with an unmarked result in a test Basis: a block that returns a slice of its own allocation is accepted, and the evaluator reports the use of the slice after the block. The result of a primitive that takes a region read as for a function type: the copy is reported with a second origin, the parameter |
| Native obligations (with each primitive, from M5; imports from M9) | Each Basis primitive and each test import has a test of the parts of the obligation its marks rely on: what it allocates and where, that its result holds what the marks say, and that it keeps no reference after it returns | A test primitive of type `region -> int` that keeps the offset of what it allocated and reads through it at its next call, after the region has been left: the VM that poisons scratch reports the read |
| Dynamic lifetime check (M6.3) | No generated program that the checker accepts faults in the evaluator. An operation counts when an operand is a reference, a view or a capability of an instance that has ended, whether or not the operation reads through it: the length of a dead view counts | The checker run with rule 5 disabled accepts `reject_block_returns_own_slice`, and the evaluator reports the use after the block. The same for one executable reject case of each rule, so that the dynamic check is seen to fire |
| Lowering keeps region identity, extent and frame replacement (M6.6; decided by question 4) | Every test program validates after lowering, with every optimization off and on; `use` and `demo`, and `make` and `use` of [After the verdict](#after-the-verdict), among them | Five lowering faults, each caught by the rule named: the copy of `make` sunk into `inner` after inlining (the region named is not the innermost); an allocation of `outer` moved below the entry of `inner` (the same rule); a region allocation translated as a heap allocation (in the heap exactly when its core allocation is); a region exit moved above a use of a value of the region (leaves only through the exit); a tail call selected inside a block (no tail call under an open region) |
| A pass cannot choose a region (M4.3) | The compiler builds | A negative compile test: a pass that makes a region operand, or assigns one to an operation, does not compile. This is the variant of the first fault above in which the moved copy is also given `inner` |
| Lowering keeps region effects (M6.6, M6.8) | The bytes each region uses equal the documented sizes of its explicit allocations, and every test program gives the same results, with every optimization off and on. Among the programs: a block of 64 bytes that allocates an array of eight words it never uses and then returns whether `Array.tryNewIn` of eight more words succeeds, which it does not | The unused allocation removed as dead: the program returns the other result with optimizations on, and the region uses 36 bytes fewer than the report states |
| `at` with no object | Decided by question 2 | |

The matrix test needs the source of each case as a file the compiler reads, and the corrected sources of [Changes to spec/locality](#changes-to-speclocality).

## Where the design records this

| Place | Content |
|---|---|
| Section 5, opening | The rules are checked on the core program; the scope of region names is a typing rule; pointer to this note. |
| Section 5, Placing an allocation | `at` applies to a constructor of a boxed datatype, `ref` and `fn`. A bit builder reaches a region through a build function (owner's decision at gate G9). A region name is in scope only in the function body that binds it, and where an application ends. |
| Section 5, What a value may borrow from | The one predicate for borrowing types; capabilities, also inside a flat datatype. Leaves and the expansion, through abstract types and type parameters. Result positions. The environment as one origin, a closure among its own captures, recursive groups. Borrow sets by result position. Marks as part of types, and the two places a summary meets a type. Known functions are called directly. `send` as a marked parameter, for a sendable type. Ascription leaf by leaf, and the number of arguments through an opaque signature. Basis functions checked through their bodies; a native function called through its marks, the reading for one that takes a region, and what a native function must keep. Rows of the verdict table. |
| Section 5, What the rules are checked on | The four properties, the two bounds on a type, the combinators, validation, the integrity of the facts and what it does not establish, and what lowering keeps after the verdict: a region as a name, and the four properties. |
| Section 5, A loan is a region | Every scoped operation; a writer; the three properties checked on the interface. |
| Section 6, Slots; References and views | The component order numbers positions, and `unit` is none. A slot's kind says nothing about lifetime, for a flat datatype that holds a capability as for the capability. |
| Section 8, Pipeline | The core program, the bounds on a type, validation and the verdict in step 3; region operands kept through lowering, and the validation of the lowered program in step 4, after tail calls are selected. |
| Section 18 | What `spec/locality` is normative for and what it lacks until aligned; what integrity establishes and what it cannot; the soundness argument; the validation of the lowered program among the checks, and what it leaves to tests; adversarial cases. |
| Section 20, G5 row | What the gate settles, with a pointer to this note and to its two reviews. |

Step 4 of section 8 states the validation of the lowered program, which is the recommended answer to question 4. A recheck with the rules of the verdict cannot be stated there under any answer, because a correct lowering can fail it ([use and demo](#use-and-demo)). If the owner answers otherwise, that step and the paragraph "After the verdict" of section 5 change with the answer. That a region stays a name through lowering does not wait for the answer: it is what the emitted code needs to be right, whatever checks it.

Not edited with this note: section 4, whose sentence on partial application stands and whose treatment of a nested `fun` waits for question 1; the clause of section 5 on `at` and constructors, which waits for question 2; the mark of a position that nothing determines, and the sentence of rule 4 that a mark on a position of a data type is not compared, which wait for question 3; section 12, which states that a type that holds a capability is not sendable; the G3 row of section 20, which belongs to that gate; Appendix A.

## What other gates own

- **G3.** The machine the soundness argument runs on. This note takes four statements of the G3 note as they are written and asks for nothing else: a frame is a window on the frame stack and a call slides it; the closure is the first parameter word of its function, an ordinary reference that a root map lists while it is live; region marks belong to the process, and a call, a return and a tail call do not touch them; a scoped call is three consecutive instructions, with the close as the commit point and the mark as the only record of the scope. The G3 note says that in a compiled program a `region` block is entered and left by one activation, and names the compiler as what makes it so. That is the rule of design section 5 that a call inside a block is not a tail call, which this note keeps through lowering as frame replacement.
- **G4.** The layout of a closure and the representation of a recursive group. Locality needs three things of it: the fields of a closure are the environment slots of its code; the members of a group are placed together; and no member is a value of the program or an object the collector sees before every capture of every member is written. Whatever the representation, the facts give each member a capture for each member it mentions. The descriptor of a scope is an object in scratch that refers to nothing in a younger instance.
- **G9.** The writer interface. Its note relies on this one for "no stale alias can write later", and its signatures mark the writer parameter `local`, which is what the argument here needs. The case it asks for, a closure over the writer returned in the error, is a row of [A writer](#a-writer).
- **G7b.** Generation checks on handles, as the dynamic line behind a capability. Bounds, owner generations and the masking of surrounding bits of a view are not established by locality. The rows of each scoped import keep the three properties of a scoped callback type, and what the operation hands to its callback lives in the region of the scope.
- **G6.** The definition of a sendable type. It must exclude a type that holds a capability at any depth, through abbreviations, abstract types and flat datatypes: a scalar representation gives no right to be sent. The limits of design section 12 on encoded and decoded size are the engine's and do not depend on the `send` relation that the facts lose. The canonical schema of a message is a tree that expands tuples, records and the declarations of datatypes. The two bounds of [Leaves](#leaves) bound the tuples and records of one type and stop at a datatype, so a chain of datatypes that each hold the last one twice still gives a schema of exponential size with no byte on the wire. G6 needs a count of the schema's nodes, taken from the counts of the parts before the schema is built, as the counts of a type are taken here. `receiveIn` decodes into a region (design section 12). As a native function that takes a region, its result positions of a borrowing type are marked `local` and borrow from that region, however many objects it builds.
- **The gate for untrusted images** (design section 18). The argument here is about what the compiler accepts. The verifier and loader of design section 10 do not establish it, and only trusted builds are admitted until a verifier enforces region lifetimes and capability identity by itself.

## Questions for the owner

These are forks of the language or of its checks. Each has options, a recommendation and the evidence of the two reviews. Each parks only the slice named. The second review bears on three of them: its M5 is the third program of question 1, which only option (a) accepts; its M4 is the second part of question 3; and its H1 is why option (a) of question 4 keeps the region as a name.

1. **Does a `fun` that uses variables of an enclosing function build a closure?** Design section 8 says "lift closed functions and closure-convert the rest", so a nested `fun` that mentions a local variable is a heap closure built at its declaration. Rule 2 then rejects the common helper

   ```sml
   fun checksum (frame : local bytes) =
     let fun loop (i, acc) = if i = Bytes.length frame then acc
                             else loop (i + 1, acc + Bytes.sub (frame, i))
     in loop (0, 0) end
   ```

   because `loop` captures `frame`, and `@noheap` reports the closure.

   Options: (a) as the text stands: the closure is built at the declaration, and the programmer passes `frame` as a parameter; (b) a `fun` never builds a closure: the variables it uses become parameters, added to the declaration and to every call before the check, through a group of mutually recursive functions as far as their calls reach, and a use of its name as a value is a `fn` like any other, which captures them.

   The two options accept different programs, and neither accepts all that the other does (M4 of the first review, M5 of the second).

   | Program | (a) | (b) |
   |---|---|---|
   | `checksum` | Rejected: the heap closure of `loop` captures the local `frame` | Accepted, and `@noheap` |
   | `fun example x = let fun h () = x in region r limit 64 in let val k : unit -> bytes = (fn () => h ()) at r in k () end end end` | Accepted: the closure of `h` makes `example` retain `x`, so `k` captures a global closure | Rejected (`fn_use_result_borrows`): `k` captures `x`, which has an open origin, and returns it through an unmarked result. With `unit -> local bytes` it is accepted, and `example` no longer retains `x` |
   | `fun sum4 (a : bytes, b : bytes, c : bytes, d : bytes) = let fun at (i, j) = Bytes.sub (a, i) + Bytes.sub (b, j) + Bytes.sub (c, i) + Bytes.sub (d, j) in at (0, 1) end` | Accepted: one heap closure that captures four global byte strings, which `@noheap` reports | Rejected: `at` has two argument words of its own and uses four byte strings of three words each, fourteen argument words where a call passes at most twelve (design section 9) |

   Under (b) the variables a nested function uses count against the limit of twelve argument words, with the function's own arguments. The diagnostic is given at the nested declaration, names the variables with their words, and gives the ways out: use fewer of them, group them in a datatype, or write the function as a `val`-bound `fn`, which holds them in a closure. Nothing builds a closure in place of the parameters without being asked, because that would break the allocation promise that is the reason for (b). The interpreter's limit of thirteen words in one move (gate G3) is never reached, because the language's limit is checked first.

   Recommendation: (b), which both reviews favor, the first "for predictable allocation and the `checksum` helper" and the second "once generated argument widths are settled". The rule is one sentence: a closure is built only by a `fn` expression and by a use of a function without all its arguments. A rejection is reported at the use that builds the closure and not at a declaration far from it. The core program has one kind of closure, a function value with a type. The costs: lifting becomes part of the language definition; a nested function used as a value builds its closure at each use, one for `List.map f xs`, which the placement report shows; a program of the second kind above must write the `local` mark that (a) lets it leave out; and a nested function that uses more variables than fit in the argument words is rejected, as in the third row, which is a rejection the owner accepts by choosing (b). A region name stays out of scope in a nested function under either option. *Parks:* the treatment of nested functions in M5.4, and the row of [Costs](#costs) on nested functions. Under (a) the core program has a second kind of closure, built by a `fun`, which needs its own row and type in the contract.

2. **What is `C e at r` when `C` builds no object?** Round 3, C3: `Sentinel () at r` for `datatype t = Sentinel of unit | More of t` names an image singleton, and a constructor of a flat datatype builds no object either. Design section 5 says `at` allocates and that an explicit allocation is never removed.

   Options: (a) an error, decided on each monomorphic instance, that says the value has no storage of its own and needs no placement; (b) accepted, allocates nothing, and the value still has the origin of `r`; (c) accepted, allocates nothing, and adds no origin.

   Recommendation: (a), which both reviews choose (the first: "reject explicit placement of something with no independently allocated storage"). It is the rule section 5 already has for a tuple, it keeps "the bytes a region uses are exactly the documented sizes of its explicit allocations" true, and under (b) or (c) a written `at` silently does nothing. The second review adds that (b) gives an origin to a value that may be of a data type, and a value of a data type has no provenance. Its cost is that a polymorphic function with `at` on a constructor can be valid at one instance and an error at another, reported with the instance. Under any option, the advice in section 5, "To place a group of values, declare a datatype for it", is wrong for a small group: `datatype pair = P of u32 array * u32 array` is flat (design section 6) and builds no object. The sentence should say that a value that fits in slots needs no placement. *Parks:* that clause of section 5 and its negative test.

3. **What mark has a position that nothing written determines, and where are two marks compared when the type of the position is not yet known?** The question has two parts. The second comes from the second review (M4), and the two are answered together because both are rules of mark inference.

   *First part: the default.* Marks are inferred by unification, a known function is called directly whatever its type, and a `val` binds one value with one type ([Marks at every depth](#marks-at-every-depth)). What is left is a mark that unification has not fixed when a top-level declaration has been checked: the marks of `f` in `fun apply (f, x) = f x`, and of `k` in `val k = (fn y => choose tmp y) at r`. The first review (H7) shows that the choice changes verdicts, that generalizing such a mark only moves the choice to each use, and that a use which is a direct call fixes nothing.

   Options:

   - (a) *Unmarked.* An undetermined position is unmarked, so `local` appears in a type only where it is written or unified with a written mark. A `fn` whose result may be local must have the mark written, or it is rejected where it is built.
   - (b) *Unmarked, and generalized in `fun`.* In a `fun` declaration the undetermined marks of a parameter of function type are generalized with the type variables, each call chooses them by unification with its argument, and each choice is an instance checked by itself (rule 8); the instances share code. A mark that is still undetermined, at a `val`, in an expression or at a call, is unmarked.
   - (c) *The type every function fits.* An undetermined parameter position is unmarked and an undetermined result position is marked `local`. No function is rejected against such a type: an unmarked parameter may be retained, and a marked result may borrow. A call through it passes global arguments only, and its result is as local as the closure called.

   | Program | (a) | (b) | (c) |
   |---|---|---|---|
   | `val k = (fn y => choose tmp y) at r`, with `tmp` in `r`, and `k outer` used inside `r` | Rejected (`fn_use_result_borrows`); the diagnostic asks for a written type with `local` on the result | Rejected, as (a): a `val` is not generalized | Accepted: the result of `k` is marked `local` |
   | `fun twice (f, x) = f (f x)` and `fun run (g : bytes -> bytes, v) = twice (g, v)`, which use no region | Accepted | Accepted | Type error: `f` is inferred as `'a -> local 'a` and `g` is written `bytes -> bytes` |
   | `fun apply (f, x) = f x`, and `apply (fn (y : local bytes) => Bytes.length y, tmp)` with a local `tmp` | Type error: the parameter of `f` is unmarked and the argument's is marked | Accepted: the instance of `apply` whose `f` has a `local` parameter does not retain `x` | Type error, as (a) |

   Recommendation: (a) for 0.1, with (b) as later work if the Basis and the examples show higher-order functions written twice. A written arrow with no `local` is unmarked, so an inferred arrow with no evidence has to be unmarked as well, or the two do not unify: the second row is a program with no region in it that (c) refuses. (a) needs no mark variable in a type scheme and no instance per choice of marks, and every program it accepts is accepted under (b). Its cost is the first row. Design section 5 asks of such a closure only that it be written with `at r`; under (a) and (b) its type must also be written when its result may be local, and that is a rejection the owner accepts by choosing either. The first review favors generalization, refined so that it is deterministic and respects the value restriction; the second chooses (a) for 0.1, on the condition that the second part below is specified. (b) is the refinement of generalization, restricted to `fun`, which builds nothing and so can have instances at no cost. Its gain over (a) is the third row: a higher-order function that serves both a callback that retains its argument and a caller that passes a local one. The Basis has such functions: under (a) `List.map` over a list that lies in a region is accepted only when the elements are data ([List.map](#listmap)), and under (b) also when the function given takes its element at a parameter marked `local` and returns data. Under (a) such a function writes the marks of its parameter, `fun apply (f : local 'a -> 'b, x : local 'a)`, and its callers then write none. Soundness does not depend on the answer.

   *Second part: comparison where the type is not known.* A mark on a position of a data type has no effect, and between two monomorphic types it is not compared ([Marks at every depth](#marks-at-every-depth)). The type checker also compares types in which a position has a type variable, or an abstract type of another structure, and there it cannot tell whether the position is data (M4 of the second review).

   ```sml
   fun pick (b, f : local 'a -> int, g : 'a -> int) = if b then f else g

   structure Key :> sig type t  val ofInt : int -> t end = struct type t = int  fun ofInt n = n end

   fun either (b, f : local Key.t -> int, g : Key.t -> int) = if b then f else g
   ```

   At `int` the two branches of `pick` have types that differ only in a mark with no effect. At `bytes` they are different types.

   Options:

   - (i) *Every written mark is compared,* on data as on anything else. `local int -> int` and `int -> int` are different types.
   - (ii) *The comparison waits for the instance.* A position whose type is a variable or an abstract type is compared on each monomorphic instance, and a difference at an instance where the position borrows is a type error that names the instance.
   - (iii) *A mark is compared unless the type checker sees that the position is data.* When a top-level declaration has been checked, a position whose type is built from the integer types, `bool`, `unit`, enumerations, handles, and tuples, records and flat datatypes of these is not compared. Every other position is, a type variable and an abstract type of another structure among them. Inside its own structure an abstract type is its definition.

   | Program | (i) | (ii) | (iii) |
   |---|---|---|---|
   | `pick` | Type error at the declaration | Accepted at `int`; type error at `bytes`, reported at the use that makes the instance | Type error at the declaration |
   | `either` | Type error | Accepted while `Key.t` is `int`; a type error in the client when the structure changes it to `bytes` | Type error, whatever `Key.t` is |
   | `val inc : int -> int = fn n => n + 1` passed to `fun apply (f : local 'a -> 'b, x : local 'a) = f x` as `apply (inc, 5)` | Type error: `inc` is a value of type `int -> int`, and `local int -> int` is expected. `apply (fn n => inc n, 5)` is accepted | Accepted | Accepted: at this use the position is `int` |

   Recommendation: (iii). It gives one verdict for a declaration, at the declaration, as (i) does, and it keeps the third row, which is why a mark on data is not compared in the first place. Under (ii) a polymorphic function can pass the type checker and fail at a use far from it, and the type of a client can stop checking when a structure changes the representation of an abstract type, which is what an opaque signature is meant to prevent. (i) is the simplest rule and has no notion of data in the type checker at all; its cost is the third row, a rejection that the present text of rule 4 does not make, so it is the owner's to choose. Under every option the marks of the core program are equal at every borrowing position: (i) and (iii) compare more than soundness needs, and (ii) compares exactly that.

   *Parks:* the defaulting and the comparison of marks in M6.2; the unannotated binding of `k`; the sentence of rule 4 that a mark on a position of a data type is not compared, which stands under (ii) and (iii) and goes under (i); and, in the corrected case sources, the written types of region closures whose result may be local, which only (c) lets them leave out.

4. **What checks lowering, after the verdict?** Plan M6.6 builds "the same locality check on SSA after lowering". The first review shows that such a check cannot be specified, and that the alternative of checking nothing rests on an experiment that cannot carry it. The second shows that a check by position alone accepts a dangling result.

   - H5 of the first review: a correct lowering can fail the source rules. The two fact sets of [use and demo](#use-and-demo), one with the call through a type and one with the direct call, give no finding and `fn_use_result_borrows` on `spec/locality` as it stands.
   - H6 of the first review: scratch poisoning does not see every escape. A view is an owner, an offset and a length, so `Bytes.length s` of a view that outlived its region returns the right number without reading scratch. A later allocation can overwrite the poison with valid data. An allocation placed in the wrong region and consumed before either exit gives identical output. Three seeded faults that are caught show that those three are caught.
   - H1 of the second review: the program `make` and `use` of [After the verdict](#after-the-verdict), with the copy sunk into the inner block, passes every rule that reads positions only, and returns a view of released scratch whose length is still right. The same finding notes that removing an unused region allocation changes the result of a later `tryNewIn`, which no rule of positions sees.

   Under every option a region stays a name through lowering, made by the translation from the core program and by the substitution of inlining and by nothing else. That is part of what lowering is, because the emitted code has no region operand and is right only if the name and the position agree. The options differ in what reads the name.

   Options: (a) validate the lowered program for region identity, extent and frame replacement, as [After the verdict](#after-the-verdict) specifies: five rules, after tail calls are selected, of which one compares the region an operation names with the innermost region open where it stands; the removal and duplication of region allocations is left to the resource tests and to the comparison of runs with optimizations off and on, and what lowering computes to the differential suite with scratch poisoning; (b) no static check after the verdict, and those tests alone; (c) the source rules rerun with the summaries of the core program taken as declared, which needs a second calculus and its own soundness argument.

   Recommendation: (a), which the second review endorses "with the preservation changes above". It checks on every path of every program what lowering itself decides, where an operation stands, how far a region extends and whether a frame is replaced, against the one thing the verdict fixed for it, the region each operation names, and nothing that the verdict already settled. It is smaller than the recheck it replaces: no printer from SSA, no fixpoint, no second run of the specification. The seeded lowering faults are the tests that the validation fires, not a criterion for dropping it. Against (a): it binds the optimizer to treat a region entry and exit as a barrier for values of borrowing types and for operations that name a region, and it is a check of the compiler's own output, which the working agreement allows only where no single step determines the property; here the property is a relation between a name that one pass fixes and a position that every later pass can change. (b) removes a protection the design promises and rests on evidence that H6 of the first review and H1 of the second show to be thin, so it is the owner's to choose. *Parks:* the second half of M6.6. Design sections 5 and 8 state (a): a recheck with the rules of the verdict cannot be stated there under any answer, and (a) is the form of the promised check that holds.

**Decisions the owner may treat as forks.** The note settles these, and each changes what a user may write or read.

- A call of a name bound by `val` to a `fn` is a direct call whatever type is written for the name, and not only when no type is expected of the binding. This accepts more: `id tmp` in [id](#id).
- An alias `val g = f` of a known function is a function value, and a call of `g` goes through its type.
- The ban on capturing a region is a scope rule of the type checker. The programs rejected are the same; the diagnostic comes earlier and from another part of the compiler.
- A type has at most 256 leaves, counting a leaf that occupies no slot, and at most 4,096 nodes. The second number is a compiler limit: thirty lines can otherwise ask for a billion steps.
- A type that holds a capability, at any depth, is a borrowing type and is not sendable.
- Result marks are written per component; a mark on a tuple, a record, a type parameter or an abstract type applies to every leaf of it; a mark on a data type has no effect. Whether it is compared is the second part of question 3.
- An opaque signature does not hide the number of arguments a function is declared with. A client's use with fewer arguments builds its closure on the client's side, so changing `fun f a b = e` to `fun f a = fn b => e` behind a signature can change a client's verdict and what it allocates.
- No Basis function has a declared summary beyond its type with marks. A Basis function written in SMLMicro is checked through its body, so `List.map` over a list that lies in a region is accepted only where its body allows it. A Basis primitive is called through its marks, and one that takes a region gives a result that borrows from that region alone. A local value passed to the element parameter of an array primitive is reported as passed to a parameter that retains it.
- Every parameter of a scoped callback is marked `local`, and a scoped callback takes no region.

## Answers to the external review

This section answers the first review, `records:reviews/2026-12-16-gpt-6.3-astra-g5.md@5f69b1d`, and "the review" in it is that one. Its verdict is that the note needs another draft. Each finding is taken as a claim and checked against the design and `spec/locality`. H2 and H5 are reproduced on the specification as it stands, with the fact sets described under [What the questions rest on](#what-the-questions-rest-on). Every finding holds. Where a suggested change is declined, in whole or in part, the row says why, and where a decision is the owner's, the row names the question. Each row describes the note as it stands, so a row says where the second review took an answer further.

| Finding | Answer |
|---|---|
| **C1.** The definitions of data and borrowing types overlap, and a writer inside a flat `writer option` leaves its callback | Right. One predicate, with data as its complement, through flat datatypes, type parameters and abstract types: [Borrowing types and capabilities](#borrowing-types-and-capabilities), design section 5. The review's program and `fn w => Err w` are rows of [A writer](#a-writer) and source cases, with both representations of a writer. |
| **H1.** Leaf numbering across opaque types and instantiation is unspecified | Right. One expansion from a monomorphic type with its marks to its leaves with theirs, transparent to abstract types, with a mark on an aggregate applying to every leaf: [Leaves](#leaves). The review's `pack` is rejected at the ascription: [pack](#pack), with the leading scalar, the leading `unit` and the record of two fields. |
| **H2.** A call through the wrong type gets a clean verdict; the `closure` row has no type; a `use_at` can be lost from an ascribed `fun` | Right, and reproduced. The type is a column of the `closure` row. One `ascribed` row both declares what a client calls and names the code checked. A function value states its type once, an indirect call reads it from its target, and `function_type_differs` refuses a value handed on unchanged at another type; the changed R1 case is an integrity case with that finding: [Rows](#rows), [A call through another type](#a-call-through-another-type). A function-valued position of a type states its function type as well, so the agreement holds across a call through a type (H2 of the second review). *Declined in part:* agreement where a function value passes through a datatype, a ref or an array is not checked in the facts, which do not carry the type of what holds it. Validation compares it in the compiler, and the limit is stated and tested as an edit with no finding. |
| **H3.** The eight definitions cannot represent `Count n`; an allocating Basis function is both an allocation and a call | Right. `standalone` is the definition of a value made from no value of a borrowing type, an image constant or a flat construction from data. A Basis primitive that allocates is a call of a native function and has one definition, the result of that call; it is no allocation of the core program (C1 of the second review): [Rows](#rows), [Count](#count). |
| **H4.** The one-function constraint conflicts with the diagnostics for a captured region; a call that passes a region and only data can be left out | Right. The ban is a scope rule of the type checker, the core program cannot name a region of another function, and `capture_region` with its three helpers leaves the specification: [Region names](#region-names). Every call is printed. *Declined:* the alternative of printing an illegal capture as an invalid region binding, which keeps a row that exists only to be rejected. |
| **H5.** Lowering can make an accepted program fail the same rules | Right, and reproduced. Neither the note nor the design says that lowering only removes facts or makes them more precise. The rules are not rerun, and the tail-call rule stays with the source verdict: [After the verdict](#after-the-verdict), [use and demo](#use-and-demo), design sections 5 and 8. What checks lowering instead is question 4. |
| **H6.** Three seeded faults cannot justify dropping the check after lowering; the bump stack does not place allocations; a recheck before tail calls are selected cannot see a wrong selection | Right. The properties lowering must keep are defined before any check is chosen; the innermost rule is checked where the instruction stands, against the region the operation names, and is not left to the bump stack; and the recommended validation runs after tail calls are selected. The decision is the owner's: question 4, with the review's cases as its evidence. |
| **H7.** Unconstrained marks leave required examples without one verdict; the note and rule 4 disagree on a binding with a written type | Right. Settled: inference by unification, no generalization at a `val`, and a direct call of every known function whatever its type ([Function values](#function-values), [id](#id), rule 4 of design section 5). The matrix example of `choose` carries its type and has one verdict under every answer. The default for an undetermined mark is question 3, with a verdict for each program under each option; the default that would accept the unannotated example is option (c) there, and it is not recommended because it refuses programs that use no region. |
| **M1.** The induction omits a recursive group and the hidden closure root | Right. A step for a recursive group, with the obligation on G4; the closure of an activation as its first parameter word, which invariant S keeps open as it keeps every argument (H5 of the second review); `call_env` on every direct call of the code of a closure: [Soundness](#soundness), [What gives a set of rows its integrity](#what-gives-a-set-of-rows-its-integrity). |
| **M2.** The completeness claim exceeds what the constraints establish | Right. The claim is integrity, with a table of what establishes each property and how it is tested: [What integrity establishes, and what establishes the rest](#what-integrity-establishes-and-what-establishes-the-rest). `flow(x, x)`, a second definition of one kind and a cycle of blocks are refused. The printer reads the one enumeration that validation reads, and is not called total. The contract has one scope constraint, and none for what a column of a row or the strict reading of the rules already gives. *Declined in part:* coverage of the parts of an allocation, the branches of a join and stores, which no second row counts; and the `scoped` row. Each is listed as an edit that gives another program. |
| **M3.** The assumption about native code is too weak | Right. A native function has an obligation of five parts, of which "keeps no reference" is one, stated as what the function does to the objects and to native state (H6 of the second review): [Soundness](#soundness), rule 8 of design section 5. The test with `Bytes.slice` declared wrongly is in the table of tests. |
| **M4.** Lifting nested functions does not preserve every acceptance | Right. Question 1 gives the review's program beside `checksum`, with the verdict of each under each option, and says that lifting follows the calls of a recursive group. |
| **M5.** Leaf expansion needs a bound before anything is built | Right. A type has at most 256 leaves and 4,096 nodes, counted with checked arithmetic before anything walks it (H7 of the second review): [Leaves](#leaves), [A pair of pairs](#a-pair-of-pairs). The rewrites add at most the arity of a function for each use, and instances stay under the caps of design section 8. |
| **L1.** The closure counts need qualifications | Right. [Costs](#costs) says "closed", separates the closure of a use from what the function allocates, counts the nested case under question 1, and derives every count from one rule, a closure for each `fn` evaluated with an environment that is not empty. |
| **L2.** Where a partial application ends is not exact | Right. Parentheses do not end an application and any other expression does: [Function values](#function-values), [copy and choose](#copy-and-choose). |
| Worked examples: the datatype in place of the tuple of `swap` is boxed, and the heap error comes first | Right. The example is a flat datatype of two arrays: [keep and swap](#keep-and-swap). |
| Worked examples: `fn w => w` has the wrong result type whatever the rules | Right. The test is `fn w => Err w`: [A writer](#a-writer). |
| Damaged facts: a removed closure allocation gives two findings; a removed `within` gives two or three; the guard cases are uses outside a block; `use_at` removed from an ascription; a missing field; precedence | Right. Each integrity case states its complete findings. There is one scope constraint and no constraint on the place of a closure, so the double findings do not arise; the guard cases expect `operand_outside_its_block`; the `ascribed` row removed is a case; a missing `part` is among the edits with no finding. |
| The existing matrix: several sources are not programs of the language | Right, and confirmed in the case files. Three suites, and the sources to correct: [Changes to spec/locality](#changes-to-speclocality). Handed to the tracker item on case sources. |
| Security, memory safety | The holes named are C1, H1 to H5 and M1, answered above. Invariant O is stated for every field the collector reads. |
| Security, process and app isolation: sendability must exclude a capability at any depth | Right. Design section 5 says that a type that holds a capability is not sendable. The definition of a sendable type is handed to G6. |
| Security, untrusted images | Agreed, and no change: the argument covers what the compiler accepts, and design section 18 admits only trusted builds until a verifier enforces lifetimes by itself. Stated under [What other gates own](#what-other-gates-own). |
| Security, wire bytes and device data | Agreed, and outside this gate: bounds, generations and masking belong to G7b and G9. The native summary (M3) and the predicate (C1) are what this gate adds. |
| Security, loan expiry and preemption; the last call of a scoped callback | Right. A step for the deadline of a scope, with the two boundaries inside a scoped call. The last call of a callback may be a tail call, because the cleanup of a scope is on its mark and on no frame (gate G3): [Soundness](#soundness). |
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

## Answers to the external review, round 2

This section answers the second review, `records:reviews/2026-12-16-gpt-6.3-astra-g5-round2.md@cadbaa4`, and "the review" in it is that one. Its verdict is another draft, keeping the central provenance discipline: one finding it calls potentially critical, seven high, six medium and two low. Each finding is taken as a claim and checked against the design, the G3 note as it stands on the default branch, and `spec/locality`. Every finding holds. The suite of `spec/locality` was run again, 63 tests and 260 assertions, and one claim of this revision was tested on it ([Rows](#rows)). Where a suggested change is declined, in whole or in part, the row says why.

| Finding | Answer |
|---|---|
| **C1.** Treating every allocating Basis function as one allocation loses the borrow of what a callback returns or an input holds | Right. The fix is by removal, and it goes further than the suggestion. No Basis function is an allocation of the core program. One written in SMLMicro is checked through its body, and a primitive is a native function called through its marks: [The core program](#the-core-program), [Rows](#rows), rule 8 of design section 5. `leak` and `save` are rejected at the list they pass to `List.map`, and `bump`, which maps over a list of integers that lies in a region, is accepted: [List.map](#listmap). *Declined:* a narrower rewrite for named primitives. It keeps a second notation beside marks and a list of the primitives it is right for. The one thing it gave, a copy that does not borrow from what it copies, is kept by one reading of marks for a native function that takes a region. That reading changes no verdict on the 46 cases; it keeps a false origin out of the diagnostic of nine rejected cases. |
| **H1.** A validation by position accepts a call sunk into an inner region; a removed region allocation changes a later `tryNewIn` | Right, both. A region stays a name in the lowered IR, of a type that no pass can make or change, with the substitution of inlining as its only rewrite, and the validation compares the region an operation names with the innermost one open where it stands: [After the verdict](#after-the-verdict), with the review's program. The sunk call fails that rule. The variant in which the moved call is also given the inner region does not compile, and a negative compile test says so. *Declined in part:* a static account of every region allocation on every path. It is a property of paths, and a count is wrong for a folded branch and for an inlined block. Region allocations and region-passing calls are effects that the one removal predicate refuses, and the removal the review describes is a named test: region bytes against the report, and the same results with optimizations off and on. |
| **H2.** A function value returned by a call through a type can be given another type | Right. A position of a type that holds a function value states its function type (`type_param_function`, `type_result_function`), and `function_type_differs` reads one list of edges that includes a call through a type, a native call, an ascribed call and code built at a type: [What gives a set of rows its integrity](#what-gives-a-set-of-rows-its-integrity). The review's program is [through](#through), a source case, and its mutation is an integrity case with that one finding. *Declined:* narrowing the claim and leaving the class to validation, for the reason the review gives. |
| **H3.** A missing callback result row, a moved `return` behind a signature and a removed `closure` row erase the check | Right, all three. `positions_differ` requires code and the type on its `closure` or `ascribed` row to have the same positions and the same region, and a closure's parameters to have the marks of its type. The callback position of a native function states the callback type, so an argument there is a function value of that type or the set has no integrity. The three single edits are integrity cases with their bases and complete findings: [Changes to spec/locality](#changes-to-speclocality). The closure and its type were already one row. |
| **H4.** An opaque signature does not say how many arguments a curried function takes | Right. The number is the implementation's and a signature does not hide it; the specification is read as one contract for a call with that many arguments, and a binding that is not a known function is a function value compared by type equality: [Function values](#function-values), [later](#later), rule 8 of design section 5. The review's two implementations, `second`, and a `val` that selects between closures are cases. *Declined:* the number read from the signature, which needs a generated function between client and structure and runs the effects of a first stage late and repeatedly; and a unary function value behind every signature, which allocates on every call of a curried function. |
| **H5.** The soundness argument assumes a hidden closure slot and a cleanup record under the callback's frame, which G3 does not have | Right. The argument runs on the machine of the G3 note. The closure is the first parameter word, an ordinary value that may be dead before the activation ends. Invariant S, on the frame that opened each instance, replaces the invariant about a closure object, and gives the closure what it gives every argument. A scoped call is five steps, with the state in which the callback has returned and the scope is still open, and with expiry at both added boundaries. A tail call and a release are justified by the marks, which no call touches: [Soundness](#soundness). This note asks nothing of G3 beyond what the G3 note states, and the tracker item that records a request for a cleanup record is corrected: [What other gates own](#what-other-gates-own), [Tracker items](#tracker-items). |
| **H6.** The five assumptions about native code do not imply invariant O, and one of them is too strong | Right. The obligation is restated as what a native function does to the objects of the process and to native state, at every point where the process can be observed: it keeps O; it leaves no reference into an instance outside the process's objects and frames, to an argument or to what it allocated; its result reaches what its marks say; it changes nothing else; it runs program code only as a scoped operation. The review's two countermodels each break exactly one part, and an alias that existed before the call is allowed: [Soundness](#soundness), rule 8 of design section 5. A scoped callback type marks every parameter `local`, marks no result and takes no region, and all three are checked on the interface. |
| **H7.** The leaf bound does not bound the work | Right. A type has at most 4,096 nodes as well as 256 leaves, both counted with checked arithmetic and with the counts of a part kept with it, before anything walks the type: [Leaves](#leaves), [A pair of pairs](#a-pair-of-pairs), with the pairs of units and the nested arrows. *Declined:* no bound, with sharing and memoizing in every pass. That is right only while every walk of a type is written that way; one count checked first bounds them all. Nothing stands between a client and a structure, so there are no generated functions to bound, and [Costs](#costs) bounds what the rewrites add. *Handed to G6:* the canonical schema of a message expands the declarations of datatypes, which the two counts stop at, so it needs a count of its own: [What other gates own](#what-other-gates-own). |
| **M1.** A store of data cannot be printed; a region-taking primitive may give no value or several | Right. A `part`, a `store`, a `capture` and a `call_arg` exist only for a value of a borrowing type. A primitive that takes a region is a call, printed whether or not it gives a value of a borrowing type, with a result row for each such position: [Rows](#rows). |
| **M2.** A definition can depend on itself through a block result or a call; the environment through which a recursive closure calls itself has no code | Right. `value_defined_by_itself` refuses every chain of operands that leads back to its value and is not made of captures alone. A value is a closure of a code when its row says so or when it is reached from such rows, and from no other, along argument, capture and block-result edges, which covers an environment slot and a parameter added by lifting. What survives of source order is stated under [What integrity establishes, and what establishes the rest](#what-integrity-establishes-and-what-establishes-the-rest). |
| **M3.** Several vectors have no unique expected findings | Right, each. A scoped callback type with a marked result is an integrity case and a refusal of the interface, not a source case. The `Walker` field becomes `unit -> local walker`. The retention check is exercised by an ascription. The `unit` and record variants of `pack` have complete structures. A removed closure allocation has a base, and findings are not ordered: a damaged set lists every finding. The two-capture closure captures a parameter. The closure in a writer's error is a row and a case. The rewritten mutual recursion keeps a count that reaches its store: [Changes to spec/locality](#changes-to-speclocality), [A writer](#a-writer), [pack](#pack). |
| **M4.** Ignoring marks on data leaves a question where the type is not yet known | Right, and it is the owner's with the default: question 3 has a second part, with `pick`, an abstract type implemented by data and by a borrowing type, and a verdict for each program under each of three options. |
| **M5.** Lifting can exceed the argument limit | Right. Question 1 has the program, fourteen argument words, as a third row that only option (a) accepts, with where the diagnostic is given and the statement that nothing builds a closure in place of the parameters. |
| **M6.** Explicit placement against the combinator rewrite | Right. One rule: an argument that is a `fn` expression is applied in place; `e at r` is an allocation and is built; the type checker's scope rule reads the program as written: [The combinators](#the-combinators). Both cases are tests with optimizations off and on. |
| **L1.** The closure counts fail for an argument with no leaf | Right. One rule gives every count, and the rows state one complete sequence of applications: [Costs](#costs). |
| **L2.** Two rows of the verdict table are too broad | Right. The closure row names the escaping use, and the send row and rule 7 say "of a sendable type": design section 5. |
| First-review disposition | Agreed in every row. Each row it marks partly resolved is taken further by a finding above: the calling convention of an opaque function (H4), the function type of a position (H2, H3), the allocation rewrite (C1, M1), the validation after lowering (H1), the comparison of marks where the type is not known (M4), the root and cleanup assumptions (H5), the reach of the integrity claim (H2, H3, M2), the native obligation (H6), the argument width after lifting (M5), expansion (H7) and the counts (L1). |
| Security, memory safety | C1, H1 and H6, above. |
| Security, loan and writer confinement | Retention through a derived library result is C1; missing callback facts are H3; the G3 cleanup protocol is H5. |
| Security, collector safety | O is kept by a native function at every point where the collector can run (H6), and a recursive group is not visible before it is complete (an obligation on G4, unchanged). |
| Security, process and app isolation; costs imposed on others | Agreed, and unchanged: a type that holds a capability is not sendable (design sections 5 and 12), and the limits of design section 12 are the engine's. |
| Security, untrusted images; wire bytes and device data | Agreed, and unchanged: the argument covers what the compiler accepts, and bounds, generations and masking are separate checks of G7b and G9. |
| Security, expiry and preemption | The two states the review names are steps: [Soundness](#soundness), [Concurrency and failure](#concurrency-and-failure). |
| Security, resource exhaustion | H7, above. |
| Cuts 1 to 5 | Done: one verdict with region identity kept; no allocation rewrite; one environment origin; the G3 construction; integrity apart from agreement with the source, consistent wherever the facts hold both ends of an edge, with the rest listed. |
| Cuts 6 to 9 | The recommendations are (b), (a), (a) with (iii), and (a), which agree with the review. The owner decides. |

## Tracker items

For the coordinator to file; tracker files are outside this note's change. The list is complete for both reviews: an item of the first review that needs nothing more is listed with "no change".

1. `g5_locality`, update, critical: the second external review (`records:reviews/2026-12-16-gpt-6.3-astra-g5-round2.md@cadbaa4`) asks for another draft and keeps the provenance discipline (C1: an allocating Basis function declared as one allocation loses a borrow; seven high). The note is revised. Replace the `asks` with the four questions as they stand: question 1 with the third program, which only (a) accepts; question 3 with its second part; question 4 with option (a) restated. The decisions the owner may treat as forks are nine. The gate stays open until the owner has answered and `spec/locality` is aligned.
2. `locality_spec_lags_g5`, update, high: the work is the list of [Changes to spec/locality](#changes-to-speclocality). Beyond what the item names: a Basis primitive as a call of a native function, with the reading for one that takes a region; `type_param_function` and `type_result_function`; `positions_differ`; `function_type_differs` over the list of edges; `value_defined_by_itself` over every operand but a chain of captures; `call_env` with the closure of a code; `scoped(type)` with three constraints; a contract of `n` arrows on `ascribed`; no row for a data operand; integrity cases with a base, an edit and complete findings, and no order among findings.
3. `locality_case_sources_as_files`, update, medium: four more corrections. The field of `Walker` becomes `unit -> local walker`; `reject_fn_use_retains_local_param` becomes an ascription over a ref owned by the process; the rewritten mutual recursion keeps a count for which the store is executed; the scoped callback with a marked result moves to the integrity suite. New sources: `leak`, `save` and `bump` with `List.map`; `through`; the three structures of `later`; the two-capture closure with a captured parameter; `Err (fn () => Buffer.written w)`; `make` and `use`.
4. `locality_recheck_after_lowering`, update, medium: the second review (H1) shows that a validation by position accepts a call sunk into an inner region. Option (a) of question 4 is restated: a region is a name that no pass can make or change, and the validation compares it with the innermost region open. The removal of a region allocation is a test of resources and of runs with optimizations off and on, not of the validation.
5. `plan_wording_after_g5`, update, medium: M4.3 defines a core IR with the one enumeration of definitions and operands, a region operand that lowering copies and cannot make, an identity that an allocation keeps through lowering, and no allocation for a Basis function. M5.4 includes the rewrites, where an application ends, the one rule for the combinators, the two bounds on a type and validation, and its lifting depends on question 1, with the argument limit. M6.2 includes the scope of region names and both parts of question 3. M6.3 counts an operation on a dead view that does not read through it. M6.4 checks an ascription leaf by leaf, with the number of arguments of the implementation, and refuses a scoped interface that breaks one of its three properties. M6.5 runs on the core program, checks Basis functions through their bodies, and adds the tests of native summaries. M6.6 is the integrity of printed facts and, under question 4, the validation of the lowered program for region identity in place of "the same locality check on SSA", with the two tests of region effects. The G5 row says "integrity" where it says "complete".
6. `writer_escape_through_callback_error`, update, medium: both cases the item names are in the note's matrix, `fn w => Err w` by rule 4 and `fn w => Err (fn () => Buffer.written w)` by rule 2, each with both representations of a writer. The item closes with the alignment of `spec/locality`.
7. `g3_memory_abi_calls`, update: the request recorded from the G5 note, a cleanup record below the callback's frame that a tail call does not remove, is withdrawn. The G3 note has no such record, and the G5 note takes its statements as written: the closure as the first parameter word, marks that belong to the process, three instructions with the close as the commit point. G5 supplies the compiler's half of "a block is entered and left by one activation": a call inside a block is not a tail call, kept through lowering.
8. `g4_memory_abi_allocation`, no change to what the item records from the G5 note: the members of a recursive closure group are placed together, and none is a value of the program or an object the collector sees before every capture of every member is written. Add: the descriptor of a scope refers to nothing in a younger region.
9. `marks_written_twice_count`, update, low: `List.map` is the first example. Under option (a) of question 3 it accepts a list that lies in a region only when the elements are data; a version whose function parameter is marked `local` would be the second copy.
10. `environment_slot_origins`, no change: both reviews agree with one origin for 0.1.
11. `declare_datatype_advice_flat`, no change: follows the answer to question 2.
12. `polymorphic_val_allocation`, no change.
13. New, area `runtime`, tag `design`, medium: every Basis primitive and every import has a test of the parts of the native obligation its marks rely on (G5 note, [Soundness](#soundness)): what it allocates and where, that its result holds what its marks say, that a primitive that takes a region returns nothing of its arguments, and that it keeps no reference after it returns. The check of the compiler cannot read native code, so these tests are the evidence.
14. New, area `project`, tag `design`, medium, needs `g6_messaging`: the canonical schema of a message type is a tree that expands the declarations of datatypes (G6 note, "The schema"). The bounds of the G5 note count one type and stop at a datatype, so thirty declarations `datatype d = D of c * c`, each over the last, give a schema of 2^30 nodes that encodes to no byte. The schema needs a node count computed from the counts of its parts with checked arithmetic before it is built, a bound, a diagnostic, and a test with that chain.
15. New, area `spec`, tag `simplify`, low, idea (confirmed on the present matrix): the reading of a native function that takes a region, a marked result that borrows from the region alone, changes no verdict. With the copied view added as a part of every `Bytes.copyIn` in the 46 cases, no accepted case gains a finding and nine rejected cases report a second origin. Dropping the reading would remove one rule at the cost of a false origin in those diagnostics.
16. New, area `spec`, low, idea (untested): for a call through a function type that passes a region, a result marked `local` could borrow from the region alone, as it does for a native function, because every local argument of a call lives in the region passed or in an older one. It needs invariant P restated with "or in an older instance", and a case that the present rule rejects and the weaker one accepts would settle whether it is worth that.
