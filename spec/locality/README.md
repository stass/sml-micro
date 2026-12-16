# Locality

The normative form of the region and locality rules of design section 5, "Regions and locality". `locality.dl` takes facts about one lowered program and derives the provenance of every value, a summary of every function, and one violation for every rule the program breaks. `cases/` is the accept/reject matrix that the compiler's checker is tested against: the compiler must emit the facts of each case from its source and report the same findings.

```sh
ruby -I tools/strata/lib spec/locality/test_locality.rb
```

"D5" below is design section 5, and "rule N" is a numbered rule of its subsection "What a value may borrow from".

## Fact schema

The facts describe a program after monomorphization (rule 8) and closure conversion: the body of every `fn` expression is a function of its own. Values are in single-assignment form and every name (function, value, block, region parameter, call, function type) is a symbol that is unique in the program. A value of scalar type has no provenance, and the compiler states no `flow`, `part`, `capture`, `env_read` or `call_arg` fact for one.

| Relation | Meaning |
|---|---|
| `fn(id)` | A function: a `fun`, the body of a `fn` expression, or a function that is only declared. |
| `fntype(id)`, `type_param(type, index, mark)`, `type_result(type, mark)` | A function type with its marks, `:local` or `:plain`. Every parameter and the result are stated. |
| `declared(fn, type)` | The function is known only by a signature (an import, or a name behind an opaque ascription). |
| `loan(type, view)` | `type` is the callback type of a loan interface. `view` is the index of the parameter that receives the loaned view. |
| `value(id, fn)` | A value of a function. |
| `param(fn, index, value, mark)` | Parameter `index` (from 1) of a defined function. The mark is the one written on the definition; for the body of a `fn` expression it is the mark of the type expected of the expression (rule 4). |
| `region_param(fn, id)` | The region parameter of a function. At most one. |
| `block(id, fn)` | A `region` block. |
| `within(site, block)` | The nearest block that encloses a site. A site is a block, a region allocation (named by its value) or a call. Absent when no block of the function encloses it. |
| `tail(site)` | The block or call is the last thing its enclosing block does, or the last thing the function does when no block encloses it. |
| `heap_alloc(value)`, `region_alloc(value, region)` | The value is an object allocated in the heap, or in the region the source names (`e at r` or an `...In (r, ...)` primitive). |
| `part(whole, part)` | `part` is stored in an immutable field of `whole` at construction. `whole` is an allocated object or an aggregate spread over slots. |
| `store(target, value)` | `value` is written to a mutable field of `target`, at construction or later. |
| `closure(value, code)`, `capture(closure, value)` | A closure and what it captures. With a `region_alloc` fact it is a region closure, otherwise a heap closure. A recursive closure has a `capture` fact that names the closure itself (rule 3). |
| `capture_region(closure, region)` | The `fn` expression mentions a region name of its context. |
| `env_read(value)` | In a closure body, the value is read from the environment. |
| `flow(from, to)` | `to` is `from`, a projection or pattern binding of it, or a join it reaches. A read of a mutable field is not a flow. |
| `call(id, fn)` | A call made by `fn`. |
| `direct(call, callee)`, `call_env(call, value)` | The call is to a known function. `call_env` names the closure when the callee is the code of one; in the body of a recursive closure that calls itself it names the closure as read from the environment. A call of a name bound to a `fn` expression with no expected type is such a direct call (rule 4). |
| `indirect(call, target, type)` | The call is through the value `target` of function type `type`. |
| `call_arg(call, index, value)`, `call_region(call, region)`, `call_result(call, value)` | Arguments, the region passed, the result. |
| `block_result(block, value, out)` | `value` is the result computed inside the block. `out` is the value of the block expression in the code around it. |
| `return(fn, value)` | A result of the function. |
| `send(value)` | The value is sent in a message. No rule reads it (rule 7). |
| `use_at(code, type)` | The function is used as a value of the function type, or is ascribed a signature that gives it that type. One fact for each use of known code at a type. |

A dangling name, a parameter or result that is not a value of its own function, a second region parameter or a name used for two things is a `Dangling` or `Duplicate` finding of the schema, not a violation, and suppresses the rules that depend on the bad relation.

A case is written the way the program is: each `fn` is a block that holds its `value`, `block` and `call` facts, and each of those is a block that holds the facts about it. A parameter, a result and the flows into a value are stated under the value (`value(id: :x) { param(index: 1, mark: :local). return(). }`), a store under its target. The rows are the ones in the table; nesting only supplies the columns the enclosing row already gives.

### Strata features used

- **Parent clauses and blocks.** `value`, `block` and `call` are declared `in fn(fn)`, `param` and `return` `in value(value, fn)`, and `flow` `in value(to)`. The clauses decide what a nested fact inherits, which is what lets a case nest as described above.
- **References over two columns.** The parent clauses of `param` and `return` are also references: a parameter or result that names a value of another function is a `Dangling` finding (`columns` `value, fn`, `target` `value`). The column type alone accepted any value of the program. `test_a_parameter_and_a_result_of_another_function_dangle` shows the finding. No finding of a case changed.
- **Edits from text.** That test states its broken program as `accept_summarize` with three more facts, through `db.with(text: ...)`, and needs no case file.
- **Closed domains.** `mark` and `kind` are stated in `locality.dl`, so a misspelt `:local` or `:block` in a rule is an error when the program is built.
- **Upper-case letters in symbols.** `Rx.withFrame` is `:withFrame` in its case.

## Derived relations

| Relation | Meaning |
|---|---|
| `origin(id, fn, kind)` | The origins of D5: `:block`, `:region_param`, `:env`, and a parameter as `:local_param` or, unmarked, `:param`. An origin is named by the block, the region parameter, the parameter's value or, for the environment, the function. `:block`, `:region_param` and `:local_param` are strict; `:param` and `:env` are open. |
| `provenance(value, origin)` | The origins a value may borrow from. |
| `local_by(value, origin)` | The value is local: the origin is strict. |
| `env_stands_for(closure, origin)` | What the environment of a called closure stands for at a direct call: the provenances of what a region closure captured. |
| `retains(fn, index)`, `retains_env(fn)` | Summary: the function may retain the parameter, or its environment. |
| `borrows(fn, index)`, `borrows_env(fn)`, `borrows_region(fn)` | Summary: the borrow set of the result. |
| `innermost(site, region)` | The innermost region open at a site that names a region. |
| `sink(value)`, `arg_retained(call, index)`, `local_borrow(code, type)` | Helpers: a value put where only a global value may be, a retaining parameter position, a use whose result may be local. |

## Rules and the design

| Design | In `locality.dl` | Constraint |
|---|---|---|
| D5 "Placing an allocation", the innermost rule | `names_region`, `innermost` | `region_not_innermost` |
| D5 "Placing an allocation", at most one region parameter | `region_param ... lone per fn` | `Duplicate` |
| D5 "A region is not a value" | `capture_region` | `closure_captures_region` |
| D5 origins table and its Kind column | `origin`, `strict`, `local_by` | |
| Rule 1, allocation | `provenance` from `region_alloc` and `part` | `local_in_heap_object` |
| Rule 2, closures | `provenance` from `capture`, `sink` from `retains_env` | `heap_closure_captures_local`, `closure_retains_local_capture` |
| D5 "Several operations need a global value" | `sink`, `retains`, `retains_env` | the constraints of rules 1, 2, 3 and 6 |
| Rule 3, direct calls | `retains`, `retains_env`, `borrows`, `borrows_env`, `borrows_region`, `env_stands_for`, `provenance` of a call result | `local_argument_retained` |
| Rule 4, indirect calls | `arg_retained`, `provenance` of an indirect result, `local_borrow` | `local_argument_retained`, `fn_use_retains_local_param`, `fn_use_result_borrows` |
| Rule 5, leaving a scope | `provenance` of `block_result.out`, `borrows` | `block_result_borrows_block` |
| Guards on the facts (lexical scoping) | | `block_result_borrows_nested_block`, `result_borrows_block` |
| Rule 6, mutation | `sink` from `store` | `local_in_mutable_field` |
| Rule 7, sending | `send`, read by no rule | |
| Rule 8, signatures | `declared`, `use_at` | the constraints of rule 4 |
| D5 "A loan is a region" | `loan` | `loan_result_not_global`, `loan_view_not_local` |
| D5 "Tail calls and loops", build error | `reaches`, `last_block` | `region_never_left` |

The summaries are the least fixpoint of mutually recursive rules, which is the "fixpoint over the whole program" of rule 3. The accept/reject matrix is owned here; its programs map to cases as follows, and a case's name gives its verdict.

| Program | Case |
|---|---|
| Region object points at a heap object | `accept_region_points_at_heap` |
| Heap ref or heap closure retains a region object, also through arrays and abstract functions | `reject_heap_ref_holds_region_value`, `reject_heap_closure_captures_region_value`, `reject_local_stored_in_array`, `reject_region_value_to_abstract_function`, `reject_region_value_through_function_value` |
| Inner object points at an object of an enclosing region; the reverse cannot be constructed | `accept_inner_points_at_outer`, `reject_alloc_in_outer_region` |
| Region block returns a slice of its own allocation | `reject_block_returns_own_slice` |
| `first (outer, tmp)` | `accept_first_returns_outer` |
| Region closure returns a captured region value | `reject_r1_closure_returns_capture`, `reject_r1_higher_order` |
| Closure captures the name of a region | `reject_r2_closure_captures_region_name` |
| Loan callback returns a slice of the loaned frame | `reject_r3_loan_callback_returns_slice` |
| Local value stored into an array, in any region | `reject_local_stored_in_array` |
| Local value sent in a message | `accept_send_local` |

## Abstractions

- **No types.** The facts carry marks, not types. That a value is scalar, that two function types are equal, that a call passes a region exactly when the callee takes one, and the `@nosuspend` obligation of a loan callback are checked elsewhere.
- **No scoping.** The specification does not check that a value is used only inside the block that built it. The source language gives that by lexical scoping. Two guard constraints catch the lowerings that would break rule 5 (`reject_guard_*`); no source program makes them fire.
- **One origin for the environment.** As in D5, everything read from the environment borrows from the environment as a whole, so the result of a direct call that returns one capture has the provenances of all of them (rule 3). A call through a type with a `local` result also borrows from the closure itself, and so from the region it is built in (rule 4).
- **Basis allocation primitives are allocation sites.** `Array.newIn`, `Bytes.copyIn` and the like are `region_alloc` facts with the parts the compiler knows they store. `copyIn` stores none. A user function behind an opaque signature stays conservative (rule 8).
- **Sizes, limits and faults** are not modeled. Nor are the two warnings of D5 (a recursive cycle that allocates in a region parameter, a `receive` with a region open), the placement report, or the "suggested copy destination" of a diagnostic. A violation's bindings give the value, the operation and the origin.
- **One escape, one violation.** A violation does not flow on: a heap object or heap closure that wrongly holds a local value is itself global, and an origin that wrongly leaves a block is removed from the block's value.

## Findings

F1 to F13 are the places where the design text was ambiguous, incomplete or wrong when this specification was first written. O1 to O4 are what a first round of edits to draft 0.4 of the design left open. The text of D5 now decides all of them. "Open" lists what it still leaves.

### Resolved in design draft 0.4

Each entry gives the finding, the decision and the sentence of D5 that states it. The specification made the same choice except where an entry says it changed.

- **F1. Unmarked parameters were missing from the origin table.** Every parameter is an origin. Origin table: "A parameter marked `local`, including a loaned buffer" and "An unmarked parameter", and below it "Every parameter is an origin, so that a summary can say which arguments a result points into."
- **F2. Nothing checked a retained environment.** A closure whose body may retain something from its environment captures global values only. Rule 2: "The summary of a closure's body says whether a call may retain something from the environment. If it may, every capture must be global wherever the closure is built." `closure_retains_local_capture`; `reject_region_closure_stores_capture`, `accept_heap_closure_updates_captured_ref`.
- **F3. "If its result borrows from anything" rejected `fn x => x` at `bytes -> bytes`.** Only a borrow that can make the result local counts. Rule 4: "if its result can borrow from a parameter that the type marks `local`, from an environment that holds a local value or a value with an open origin, or from the region parameter, the type marks the result `local`. A parameter that the type leaves unmarked receives global values only, so a result that borrows from it is still global: `fn x => x` fits `bytes -> bytes`." *Changed:* the specification counted every borrow from the environment of a region closure. It now counts one only when a capture has a provenance, so a region closure over global values fits a type with an unmarked result (`accept_region_closure_returns_heap_capture`, `reject_region_closure_result_at_plain_type`). Also `accept_identity_at_plain_type`, `accept_fn_identity_at_plain_type`, `reject_fn_use_result_borrows`. See O1b and N1.
- **F4. Marks cannot say "borrows from the region only".** Accepted as a limit of 0.1. Rule 8: "Marks cannot say that a result lives in the region argument without also borrowing from the other local arguments, so a call through a signature is conservative on that point. The Basis `...In` functions are allocation sites that the compiler knows, with exact summaries. A notation for summaries in signatures is later work."
- **F5. Rule 1 and rule 6 overlapped for refs and arrays.** Rule 6: "This rule, not rule 1, decides what a ref or an array may hold: `ref v at r` needs a global `v`." `part` is for immutable fields; the contents of a ref or array are always a `store`.
- **F6. Rule 5 reported one escape several times.** Rule 5: "The result of a `region` block must not have that block in its provenance. An escape is reported once, at the innermost block that the value would outlive." *Changed:* `block_result_borrows_block` now names the block itself only. The clause "or a block nested in it" is gone from the design; the specification keeps it as `block_result_borrows_nested_block`, a guard on the facts beside `result_borrows_block`. See N3.
- **F7. The loan argument cited rule 5.** D5 "A loan is a region": "Every loan interface declares a callback whose result is global or scalar, so by rule 4 a callback that returns something borrowed from the loan does not fit the interface." `loan_result_not_global`. "The loaned view is a local parameter of the callback" is `loan_view_not_local`. The next sentence, "By rule 6 nothing borrowed from it is stored in an older object", covers mutation only; rules 1 to 3 are what keep the view out of a new heap object, a heap closure and a retaining call.
- **F8. The innermost rule was ambiguous inside a `fn` body.** D5 "Placing an allocation": "Inside a function body that is either the nearest enclosing `region` block of that same body or, when the body has no block open at that point, the function's region parameter. The body of a `fn` is a function body of its own and does not see the regions of the function that contains it." Naming an outer region there is reported once, as `closure_captures_region`.
- **F9. The tail-call build error was narrower than its reason.** D5 "Tail calls and loops": "The build error covers cycles of direct calls. Recursion through a function value, and recursion inside a `region` block that is not a tail call, are not found statically. They end in a `RegionLimit` fault when the region marks are used up, or in `StackLimit`." The specification counts a call of a known closure as a direct call, as rule 4 now does.
- **F10. The meaning of a `local` mark on a defined parameter was not stated.** D5: "A `local` mark on a parameter of a function definition makes the parameter strict, and so is a promise that the compiler checks against the body: the function does not retain that argument." `retains` is derived for unmarked parameters only (`reject_local_param_stored`).
- **F11. An unstated invariant carried the soundness of objects in the region parameter.** D5 "Placing an allocation": "It follows that every local value a function receives lives in the region it was handed or in an older one, so an object allocated in the region parameter may hold any local argument." `region_not_innermost` is the check it rests on.
- **F12. A raise that leaves a block.** Rule 5: "The language has no exceptions, so a block is left only through its result or by a fault, and a fault ends the process with all its regions." Nothing to model.
- **F13. Function types were compared only against summaries.** Rule 4: "A `fn` expression takes its marks from the type expected of it and is checked against them. Between two function types that already carry marks, the marks must be equal in 0.1." The specification has no types; equality of marks is the type checker's. A `fn` body's `param` marks are those of the expected type.
- **O1. "Local" and "retain" were defined as if every origin made a value local.** Origins have a kind. D5: "A value with a strict origin in its provenance is local. An open origin stands for something the caller supplies, which may be global or local", and "Several operations need a global value: storing into the heap or into any mutable field, capture by a heap closure, and passing to a parameter that is retained. Given a local value, such an operation is rejected. Given a value whose provenance holds only open origins, it is allowed, and the function's summary records that it retains those parameters, or the environment." This is `strict`, `local_by`, `sink` and `retains` as they were. A store of a parameter into a region array is a retain (`reject_local_to_param_stored_in_region_array`). The list leaves out one operation that rule 2 adds, capture by a closure whose body retains its environment; the specification has it as a sink.
- **O1b. A captured unmarked parameter in rule 4.** Rule 4: "from an environment that holds a local value or a value with an open origin". *Changed:* the specification made the function that builds the closure retain the parameter. It now rejects the use of the closure at a type with an unmarked result (`reject_region_closure_over_param_at_plain_type`). See N1 for the heap closure.
- **O2. Rules 3 and 4 disagreed about a region closure over global values.** Rule 3: "the environment stands for what the called closure captured, a recursive closure counting itself among its captures ... So a call of `(fn () => banner) at r` with a global `banner` gives a global result." *Changed:* the result of a direct call took the provenance of the closure, the region it is built in included. It now takes the provenances of the captures (`env_stands_for`; `accept_direct_call_of_region_closure_over_heap_value`). A recursive closure states itself as a capture, so one that returns itself still gives a local result (`reject_recursive_region_closure_returns_itself`). See N2.
- **O3. The marks of a `fn` expression with no expected type.** Rule 4: "A `fn` bound to a name with no expected type is known code, and each call of it is a direct call under rule 3." The sentence speaks of calls. Where the name is passed as a value, the specification applies the sentence before it, "A function may be used at a function type only when its summary is at least as strict", to each use on its own (`use_at`).
- **O4, the build error.** D5 "Tail calls and loops": "the block is the last thing the function does, directly or through further blocks that are each last". `last_block`; `reject_tail_call_in_nested_region`.

### Open

What the text still leaves, each with a program and the choice this specification makes.

- **N1. The open-origin clause of rule 4, read word for word, rejects an ordinary heap closure.** In `fun const x = fn () => x`, used at `unit -> bytes`, the environment "holds a value with an open origin", so the type would have to mark the result `local`. But capture by a heap closure already made `const` retain `x`, so every caller passes a global value and the result is global. The same holds for a region closure whose body retains its environment. *Choice:* the clause applies only where nothing has made the captures global, that is to a region closure whose code does not retain its environment (`accept_heap_closure_returns_param_capture`, `reject_region_closure_over_param_at_plain_type`). The text could say "a region closure's environment that holds ...".
- **N2. A recursive region closure may retain nothing from its environment.** Rule 2 wants every capture global when the body may retain something from the environment, and by rule 3 a recursive closure counts itself among its captures. `val rec loop = (fn n => (cell := banner; if n = 0 then () else loop (n - 1))) at r`, with `cell` and `banner` in the heap, is therefore rejected, although the store is harmless: the environment is one origin and the closure itself, which belongs to `r`, is in it. Sound, and stricter than it looks from the text. *Choice:* follow the text (`reject_recursive_region_closure_retains_env`). The text does not say whether the "captures" of rule 2 include the closure itself.
- **N3. Rule 5 does not yet say how often a value that borrows from two blocks is reported.** The sentence is unchanged: "An escape is reported once, at the innermost block that the value would outlive." `region outer in let val a = ... at outer in region inner in (a, 1) at inner end end end` returns from both blocks a value that borrows from both. *Choice, as decided:* one report for each block the value borrows from, at that block (`reject_inner_object_leaves_both_blocks`, two violations).

Nothing in D5 was beyond Strata. Warnings have no counterpart to `forbid` and would be derived relations read by the caller; they are not written yet.
