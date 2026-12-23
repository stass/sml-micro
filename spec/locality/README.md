# Locality

The normative form of the region and locality rules of design section 5, "Regions and locality". `locality.dl` takes the facts printed from one validated core program, checks that the set of facts has its **integrity**, and derives the provenance of every value, a summary of every function, and one violation for every rule the program breaks. `cases/` is the accept/reject matrix that the compiler's checker is tested against: the compiler prints the facts of each source case from its core program and must report the same findings.

```sh
ruby -I tools/strata/lib spec/locality/test_locality.rb
```

"D5" below is design section 5, and "rule N" is a numbered rule of its subsection "What a value may borrow from".

## Fact schema

The facts are a print of the **core program** (D5 "What the rules are checked on"): the core IR as monomorphization leaves it, before any optimization and before closure conversion, after validation and after the top-level constants are written back. Every function value is built by a `fn` at one type, every value is a leaf with exactly one definition, and names are the identities of the core program, unique in it.

Three conventions decide what is printed.

- A leaf of a data type (D5 "Borrowing types") is no value and appears in no row. Positions are numbered over all the leaves of a parameter tuple or result, so the positions of a function may have gaps. A region component of an argument tuple is no leaf and takes no number: a function's region is its `region_param`, a type's is `type_region`, a call's is `call_region`. `Bytes.copyIn (r, view)` has its view at position 1.
- Every call and every block is printed, whether or not a value of a borrowing type takes part. A result leaf of a call of code that nothing binds, such as one matched by a wildcard, is no value and has no `call_result` (`keep` in `accept_results_by_position`).
- A site is the definition of a value, a call, a store or a block. A site in a block has a `within` row; the result of a call lies where the call lies and the `out` of a block result where the block lies, so neither has one. A `return` lies in no block, and the use of the inner value of a `block_result` lies in that block.

| Relation | Meaning |
|---|---|
| `fn(id)` | A function: the code of a `fun` or of a `fn` expression, a native function, or what a client of an opaque signature calls. |
| `native(fn, type)` | A Basis primitive or an import. Its summary is read from the marks of `type` (rule 8). A primitive compiled as Basis code, such as `Vector.fromList`, has no such row: its body is code. |
| `ascribed(fn, code, type)` | What a client of an opaque signature calls. Its summary is read from `type`, the specification read as one contract for a call with all the arguments of `code`; `code` is the implementation, checked against `type`. |
| `fntype(id)`, `type_param(type, index, mark)`, `type_result(type, index, mark)`, `type_region(type)` | The contract of a call: a mark, `:local` or `:plain`, for each parameter and result position of a borrowing type, and whether a call passes a region. |
| `type_param_function(type, index, of)`, `type_result_function(type, index, of)` | The position holds a function value of type `of`. No row for a position that holds anything else. |
| `scoped(type)` | The callback type of a scoped operation (D5 "A loan is a region"). |
| `value(id, fn)` | A leaf of a borrowing type, a value of `fn`. |
| `function(value, type)` | The value is a function value of type `type`. A closure has its type on its `closure` row instead. |
| `region_param(fn, id)`, `block(id, fn)` | The region parameter (at most one) and the `region` blocks of a function. |
| `within(site, block)`, `tail(site)` | The nearest block enclosing a site; the block or call is the last thing its block, or its function, does. |
| `part(whole, part)` | `part` is stored in an immutable field of the object `whole`. |
| `store(id, fn, target, value)` | `value` is written to the contents of the ref `target`, by `ref` where it is built or by `:=`. |
| `closure(value, code, type)`, `capture(closure, index, value)` | A closure built from the `fn` whose body is `code`, at `type`, and the value in each environment slot of its code. A closure that is no `region_alloc` is a heap closure for the rules. |
| `call(id, fn)`, `direct(call, callee)`, `indirect(call, target)` | A call and what it calls. A call through a value is made at the function type of that value. |
| `call_arg(call, index, value)`, `call_env(call, value)`, `call_region(call, region)` | The operands of a call. `call_env` names the closure whose code a direct call runs. |
| `known_code(value, code)` | A parameter added by lifting, or an environment slot, stands for a known binding of an enclosing function, a closure of `code` (D5 "What the rules are checked on"; design section 8 "Nested code is closed"). |
| `return(fn, index, value)` | A value of result position `index`. |

A value has one **definition**, one of eight rows; every definition relation but `flow` is keyed by its value.

| Definition | The value is |
|---|---|
| `param(fn, index, value, mark)` | A parameter position of code. The code of a `fn` carries the marks of its type. |
| `env(fn, index, value)` | Environment slot `index` of the code. |
| `heap_alloc(value)`, `region_alloc(value, region)` | An object or closure built by a constructor of a boxed datatype, by `ref` or by a `fn`, in the heap or `at r`. |
| `standalone(value)` | Made from no value of a borrowing type: a literal, a nullary constructor, a top-level constant, a `fn` with an empty environment, a flat datatype value whose fields are all data. |
| `flow(from, to)`, one or more | A copy, projection or pattern binding of `from`, a flat datatype value with `from` in a field, or a join `from` reaches. |
| `call_result(call, index, value)` | Result position `index` of a call. |
| `block_result(block, index, value, out)`, as `out` | Result position `index` of a `region` block, in the code around it. |

**A native function is called.** A Basis primitive and an import are a `direct` call of a function with a `native` row, with a `call_arg` for each argument of a borrowing type, a `call_region` when its type has `type_region`, and a `call_result` for each result position of a borrowing type. A Basis primitive that allocates, such as `Bytes.copyIn` or `Array.newIn`, is such a call and no allocation row. A read of a ref or an array element is a call with an unmarked result; a write of an array element is a call whose element parameter is unmarked, which is rule 6 for an array; `send` is a call whose message parameter is marked `local` (rule 7).

A case is written the way the program is: each `fn` is a block holding its `value`, `block`, `call` and `store` facts, and each of those holds the facts about it. The rows are the ones in the tables; nesting only supplies the columns the enclosing row already gives.

### Strata features used

- **Parent clauses and references over two columns.** `value`, `block`, `call` and `store` are declared `in fn(fn)`; `param`, `env` and `return` `in value(value, fn)`, so a parameter, slot or result that names a value of another function is a `Dangling` finding; `flow` `in value(to)`.
- **One parent per relation.** A relation has one parent clause, so the other operands of a row cannot also be references with their function. One constraint, `operand_of_another_function`, refuses them all: every row that names a value, a block or a region (`call_arg`, `call_env`, `call_result`, the target of `indirect`, `call_region`, `block_result`, `within`, `capture`, `part`, `store`, the source of `flow`, the region of `region_alloc`) names one of its own function.
- **Edits.** The integrity tests remove, replace or add rows of a source case through `db.without`, `db.replace` and `db.with(text: ...)`, and need no case file.
- **Closed domains.** `mark`, `kind` and `definition` are stated in `locality.dl`, so a misspelt symbol in a rule is an error when the program is built.

## Integrity

D5 "What the rules are checked on": the specification checks the integrity of a set of facts before it gives a verdict. The constraints below are integrity findings; a set with any of them, or with a `Dangling` or `Duplicate` finding, has **no verdict**. Findings are not ordered: every constraint, of integrity and of the rules, is evaluated on every set, a case states every finding of both kinds, and no finding suppresses another. The one exception is a schema finding: after a `Dangling` or `Duplicate` the engine skips what reads the refused relation, so a case with one states its findings and nothing more is asserted.

| Constraint | Refuses | The wrong verdict it prevents |
|---|---|---|
| `value_undefined` | A value with no definition | A value global because nothing was said: a missing projection, parameter, slot or allocation |
| `value_defined_twice` | Definitions of two kinds | A heap allocation that is also a copy of a region value |
| `value_defined_by_itself` | A definition that depends on its own value through a chain of operands. Operands: the sources of a `flow`, the arguments, environment and target of the call a `call_result` belongs to, the inner value of a `block_result`, the parts of an object, the captures of a closure (no closure captures itself or a member of its recursive group, D5 rule 2) | A definition with no source, whose least provenance is empty |
| `operand_of_another_function` | An operand, block or region of another function | Origins that mean nothing in this function |
| `blocks_nest_in_a_cycle` | `within` rows that make a block enclose itself | An origin dropped when a block is left |
| `operand_outside_its_block` | An operand that lies in a block, used where neither that block nor one nested in it is | A use after the block is left that no flow shows; a lost `within` |
| `call_target` | A call with no `direct` or `indirect` row, or both; an indirect call whose target has no function type | Arguments and results checked against nothing |
| `call_args` | A parameter position of the callee or type with no `call_arg`, or a `call_arg` at no position | A local argument never tested for retention |
| `call_env_operand` | A direct call of a closure's code with no `call_env`; one on any other call; an operand that does not hold the identity of the callee's code; an edge into a value with a `known_code` row from one that does not hold that identity | A closure call whose result does not borrow from what the closure captured; the summary of one closure with the captures of another |
| `call_region_operand` | A call of a function or type that takes a region with no `call_region`, or the reverse | A result allocated in the region passed that does not borrow from it |
| `call_results` | A `call_result` at a position the callee has no `return` for, or its type no `type_result` | A result read with another position's borrow set |
| `captures` | An environment slot of the code with no `capture`, or a `capture` at no slot | A closure holding a local value its provenance does not show; slots of code no closure is built of, unchecked |
| `positions_differ` | Code and the type on its `closure` or `ascribed` row with different parameter, result or region positions; for a closure, a parameter whose mark is not its type's | A check of code against a type that has lost its premise |
| `function_type_differs` | An edge whose two ends do not both state one function type or both none | A closure checked against one type and called at another |
| `scoped_parameter_not_local`, `scoped_result_local`, `scoped_takes_region` | A scoped callback type with an unmarked parameter, a marked result, or a region | A callback that retains, returns or allocates in what its scope owns |

Calls whose operands are checked are those with their one target. **Edges** hand a value on unchanged, and `function_type_differs` reads them: an argument and the parameter of code (or the `type_param_function` of the type a call is read through), a result and every `return` of code (or the `type_result_function`), a capture and its environment slot, the inner value of a block result and its `out`, a `flow` between two function values, and the parameters and returns of code and the positions of the type it is built or ascribed at. An edge hands its first value on to its second. A value **holds the identity of code `g`** (`holds_code`) when its `closure` row names `g`, or when it is an environment slot, or a parameter of code built or ascribed at no type, whose `known_code` row names `g`; a copy, a join, a call result and a parameter of code that calls through a type can reach never hold it, whatever they carry. `call_env_operand` requires the operand of `call_env` to hold the identity of the callee's code, and every edge into a value with a `known_code` row to come from a value that holds the same identity: each edge is checked where it is, so a recursive function that forwards its lifted parameter keeps the identity with no reasoning over the call graph.

**What the contract cannot see.** The facts carry marks and the function type of a function value and no other type, are a set with no order, and erase what the rules do not read. Each of these edits gives another set with its integrity, so another program: one branch of a join, one store or the one `part` of an allocation removed; an operand replaced by another value of the same function, block and function type; the `scoped` row of a callback type removed; the function type of a value projected out of a datatype changed, since a projection is a `flow` from a value of no function type and no edge joins the two. A read of a ref or an array is a native call, so its result agrees with the `type_result_function` of the native's type. The order of two definitions in one block is no edit at all: the facts are a set. Validation in the compiler, the one enumeration of the core IR and the reference evaluator stand against them (D5). `test_edits_the_contract_cannot_see` records each edit as a case.

## Derived relations

| Relation | Meaning |
|---|---|
| `origin(id, fn, kind)` | The origins of D5: `:block`, `:region_param`, `:env`, and a parameter as `:local_param` or, unmarked, `:param`. `:block`, `:region_param` and `:local_param` are strict. |
| `provenance(value, origin)`, `local_by(value, origin)` | The origins a value may borrow from; those that make it local. |
| `env_stands_for(closure, origin)` | What the environment of a called closure stands for at a direct call: the provenances of what a region closure captured. |
| `retains(fn, index)`, `retains_env(fn)` | Summary: the code may retain the parameter, or its environment. |
| `borrows(fn, result, index)`, `borrows_env(fn, result)`, `borrows_region(fn, result)` | Summary: the borrow set of each result position. |
| `calls_code(call, code)`, `calls_type(call, type)` | A call read through the summary of code (rule 3), or through the marks of a type: of a native or ascribed function (rule 8) or of a function value (rule 4). |
| `innermost(site, region)` | The innermost region open at a site that names a region. |
| `sink(value)`, `arg_retained(call, index)`, `local_borrow(code, type, result)` | A value put where only a global value may be; a retaining position; a result position of code that may be local. |
| `reads`, `defined`, `operand`, `depends`, `names`, `belongs`, `lies`, `at`, `used`, `nested`, `encloses`, `edge`, `arg_edge`, `result_edge`, `holds_code` | The helpers of the integrity constraints. `reads`, the value operands of each call, store and definition, is the one list `names`, `used` and `operand` are derived from. |

## Rules and the design

| Design | In `locality.dl` | Constraint |
|---|---|---|
| D5 "Placing an allocation", the innermost rule | `names_region`, `innermost` | `region_not_innermost` |
| D5 "Placing an allocation", at most one region parameter | `region_param ... lone per fn` | `Duplicate` |
| D5 "A region is not a value" | A scope rule of the type checker; no row states a captured region | |
| D5 origins table and its Kind column | `origin`, `strict`, `local_by` | |
| Rule 1, allocation | `provenance` from `region_alloc` and `part` | `local_in_heap_object` |
| Rule 2, closures | `provenance` from `capture`, `sink` from `retains_env` | `heap_closure_captures_local`, `closure_retains_local_capture` |
| Rule 3, direct calls | `retains`, `retains_env`, `borrows*` by result position, `env_stands_for`, `provenance` of a `call_result` | `local_argument_retained` |
| Rule 4, indirect calls and code built at a type | `arg_retained`, `provenance` of a result read through a type, `local_borrow` | `local_argument_retained`, `fn_use_result_borrows` |
| Rule 5, leaving a scope | `provenance` of a block's `out`, `borrows*` | `block_result_borrows_block` |
| Rule 6, mutation | `sink` from `store`; an array element through its native write | `local_in_mutable_field`, `local_argument_retained` |
| Rule 7, sending | `send` is a native call whose message parameter is marked | |
| Rule 8, signatures and native functions | `native`, `ascribed`, read through their types as rule 4 reads a function type | `fn_use_retains_local_param`, `fn_use_result_borrows` |
| D5 "Every scoped operation is confined the same way" | `scoped` | `scoped_parameter_not_local`, `scoped_result_local`, `scoped_takes_region` |
| D5 "Tail calls and loops", build error | `reaches`, `last_block` | `region_never_left` |
| D5 "What the rules are checked on", integrity | the helpers above | the integrity constraints |

The summaries are the least fixpoint of mutually recursive rules, the "fixpoint over the whole program" of rule 3. The code of a closure carries the marks of its type (`positions_differ`), so a retained marked parameter of a `fn` is reported in its body; `fn_use_retains_local_param` reads `ascribed` rows, where the implementation keeps its own marks.

## Suites

1. **Source cases**, `cases/accept_*` and `cases/reject_*`: a program the type checker accepts, written as a comment, the facts of its core program, and its complete findings. A case's name gives its verdict. These are what the compiler and the evaluator run.
2. **Integrity cases**: a source case with one edit to its facts and the complete findings, in `test_locality.rb`; and `cases/broken_*`, sets of facts that no source program prints.
3. **Type checker and validation cases** are not here. A region name out of scope (a closure that names a region of its context), two region parameters, two types with different marks, a type that holds `region`, a scoped interface that breaks one of its three properties and an ill-formed core program are refused before any facts exist, by the tests of M5.4, M6.2 and M6.4.

The matrix:

| Program | Case |
|---|---|
| Region object points at a heap object | `accept_region_points_at_heap` |
| Heap object, ref or closure retains a region value, also through arrays and functions | `reject_heap_object_holds_region_value`, `reject_heap_ref_holds_region_value`, `reject_heap_closure_captures_region_value`, `reject_local_stored_in_array`, `reject_region_value_to_abstract_function`, `reject_region_value_through_function_value` |
| Inner object points at an object of an enclosing region; the reverse cannot be built | `accept_inner_points_at_outer`, `reject_alloc_in_outer_region` |
| Region block returns a slice of its own allocation | `reject_block_returns_own_slice` |
| `first (outer, tmp)` | `accept_first_returns_outer` |
| Region closure returns a captured region value | `reject_r1_closure_returns_capture`, `reject_r1_higher_order` |
| Loan callback returns a slice of the loaned frame | `reject_r3_loan_callback_returns_slice` |
| Local value sent in a message | `accept_send_local` |
| Message received into a region: read there, returned from its block | `accept_received_message_read`, `reject_received_message_leaves_region` |
| Results and joins by position (`keep` with `swap`, a join of two pairs); the pair as a datatype is one value | `accept_results_by_position`, `reject_keep_pair_datatype` |
| A known function of two arguments used with one, at a type that marks it (`lengthLater`), and called with both | `reject_length_later_as_local_value` |
| A writer inside its callback, stored, captured, returned in an error | `accept_writer_used_in_callback`, `reject_writer_escapes_callback`, `reject_writer_returned_in_err` |
| An abstract type through a signature, unmarked and marked (`pack`) | `reject_pack_ascribed_unmarked`, `reject_pack_escape` |
| A function value handed out by a call through a type (`through`) | `reject_through_escape` |
| `List.map` checked through its body | `reject_list_map_retains_list` |
| `Vector.fromList` and `Vector.fromListIn` checked through their bodies: a list of data, a list of a borrowing element, a vector of a region | `reject_vector_from_list_checked_through_body` |
| The number of arguments through a signature (`later`, `second`) | `reject_later_by_arity` |
| A call through an unmarked type, which inlining would make direct (`use` and `demo`) | `accept_use_demo` |
| A borrowing flat datatype built from data (`Count`) | `accept_count_standalone` |
| A region closure that stores one capture and reads another | `reject_region_closure_stores_one_capture_reads_another` |
| A placed closure over a lifted recursive function | `reject_region_closure_over_recursive_function_escapes`, `accept_region_closure_over_recursive_function` |
| Top-level aliases of a `fun` and of a `val`-bound `fn`; an alias bound inside a function | `accept_call_through_alias_of_val_bound_fn`, `reject_call_through_local_alias_of_known_fn` |
| A nested `fun` and a placed closure that call a `val`-bound `fn` of their enclosing function, through a lifted parameter forwarded by recursion and through a capture | `accept_known_closure_through_lifted_parameter` |

## Abstractions

- **The function type of a function value is the only type.** That a value is of a data type, that two types are equal, and the `@nosuspend` obligation of a loan callback are checked by the type checker and validation.
- **What produces the core program is not modeled.** The facts show its result: a full application of a known function is one direct call; a nested `fun` is lifted with its variables as parameters; a `val rec` is lowered as the `fun` group it declares, so a member of a recursive group is known code called directly and a closure over one is a `fn` of its own; a `while` is a function that takes the region it names as its region parameter; a top-level alias of a known function, bound by `fun` or by `val` directly to a `fn`, is that function, so a call through it is a direct call of its code; a lifted parameter or a capture that stands for a known binding says so (`known_code`); a `fn` given to a combinator of `Result` or `Option` at a parameter the fully expanded body only applies is part of the caller and builds no closure; region type formation keeps `region` out of every value. Each is a rule of the front end or of validation, tested there (D5 Verification).
- **One origin for the environment.** Everything read from the environment borrows from the environment as a whole, so the result of a direct call that returns one capture has the provenances of all of them (rule 3).
- **Native functions are read through their marks**, as rule 4 reads a function type: a marked result borrows from every marked argument and from the region passed. A Basis function written in SMLMicro is code, checked through its body, and so is the body of a primitive compiled as Basis code; the operations that only such a body reaches, the new array of zeros in the heap and in a region and the freeze, are native functions.
- **Sizes, limits and faults** are not modeled. Nor are the accumulation line of the memory report, the warning about a `receive` with a region open, the placement report, or the suggested copy destination of a diagnostic. A violation's bindings give the value, the operation and the origin.
- **One escape, one violation.** A violation does not flow on: a heap object or heap closure that wrongly holds a local value is itself global, and an origin that wrongly leaves a block is removed from the block's value.

## Findings

Where the design text was ambiguous, incomplete or wrong. Each is closed by a design change or a recorded decision.

### Closed by the design

- **F1 to F13, O1 to O4** (first draft of this specification, design draft 0.4): unmarked parameters as origins; a retained environment (rule 2); `fn x => x` at `bytes -> bytes` (rule 4: only a borrow that can make the result local counts); marks cannot say "the region alone" (rule 8, a precision loss of 0.1); rules 1 and 6 for refs and arrays (rule 6 decides); one report per escape (rule 5); the loan argument (D5 "A loan is a region"); the innermost rule inside a `fn` body; the reach of the tail-call build error; the meaning of a `local` mark on a definition; objects in the region parameter (the innermost rule); a block left by a raise (no exceptions); function types compared only against summaries (marks are part of types); strict and open origins; a captured unmarked parameter in rule 4; a region closure over global values in rules 3 and 4; the marks of a `fn` with no expected type (it takes its type's); nested last blocks.
- **N1. The open-origin clause of rule 4 read word for word rejected an ordinary heap closure.** Rule 4 now names "the environment of a region closure that holds a local value or a value with an open origin". `local_borrow`; `accept_heap_closure_returns_param_capture`, `reject_region_closure_over_param_at_plain_type`.
- **N2. Whether a recursive closure counts itself among its captures.** Closed by the owner's answer (`recursive_region_closure_lifting`, option a): a `val rec` is lowered as a `fun` group and takes no `at`, and rule 2 reads "no closure captures itself or a member of a recursive group". A capture is an operand like any other (`value_defined_by_itself`); `reject_region_closure_over_recursive_function_escapes`, `accept_region_closure_over_recursive_function` and the integrity case `closure_captures_itself`.
- **N3. How often a value that borrows from two blocks is reported.** Rule 5: "once for each block the value borrows from and would outlive". `reject_inner_object_leaves_both_blocks`.
- **G1. Absence meant global.** A value with no fact was global. Every value now has one definition (`value_undefined`, `value_defined_twice`).
- **G2. Operands were not tied to a function.** Thirteen relations accepted a value, block or region of another function (`operand_of_another_function`).
- **G3. Scope was assumed.** Two guards caught two shapes of a use outside a block; `operand_outside_its_block` refuses every one, and the guard cases are `broken_*`.
- **G4. A result was one value.** Results, returns, block results and type results are by position (D5 "Leaves"), which `keep` with `swap` needs.
- **G5. A function value was not tied to the type it is called at.** `indirect` carried a type of its own; now the target's type is its `function` or `closure` row, and every edge agrees (`function_type_differs`).
- **G6. Code and the type it is checked against could have different positions** (`positions_differ`).
- **G7. A definition could depend on itself** through a flow, a call or a block result (`value_defined_by_itself`).
- **G8. A captured region was stated in order to be rejected.** D5 makes it a scope rule of the type checker; `capture_region` and `closure_captures_region` are gone.
- **G9. The facts were described as coming after closure conversion**, which contradicts D5's core program.
- **G10. A Basis function that allocates was an allocation with the parts the compiler knows,** which loses the borrows of a function such as `List.map`. A primitive is a native call; a Basis function in SMLMicro is code.
- **G11. The sources of several cases were not programs of the language:** a tuple as a heap object, `at` on a tuple, a top-level mutable ref. They use a boxed datatype and a ref owned by the process.
- **G12. A native function that takes a region read as borrowing from that region alone.** D5 rule 8 drops that reading; a marked native result borrows from every marked argument and the region, as rule 4 reads a type.
- **A3. A top-level alias of a `val`-bound `fn`.** D5 rule 4 makes a top-level alias of a known function, whether bound by `fun` or by `val` directly to a `fn`, that function, with one verdict for both names; an alias bound inside a function stays a function value. `accept_call_through_alias_of_val_bound_fn`, `reject_call_through_local_alias_of_known_fn`; `reject_through_escape` binds its alias inside the function so that its call stays a call through a type.
- **V1. Where a vector of local values is refused.** D5 "Vectors need no rule of their own" named the diagnostic of rule 6, and design section 8 placed it at the element write in the body of the builder. In the body the list has an open origin, so the write is allowed and makes the builder retain its list; the finding is the caller's local list at the application (`local_argument_retained`), and it is the same for a list of a region whose elements are global, since an element has the provenance of its list. D5 and section 8 state the application as the site and the write as the reason. `reject_vector_from_list_checked_through_body`.
- **V2. One new array of zeros could not be placed in both the heap and a region.** A function type either takes a region or does not. Section 8 gives the operation a heap form and a region form, and the freeze a marked argument and result, so a vector has the provenance of the array it was frozen from (`keep` in the same case).
- **A4. The position of a parameter added by lifting.** Design section 8 ("Nested code is closed") puts them after the function's own, in the order the variables were bound.
- **H1. The identity of a direct call's environment was inferred.** The operand of `call_env` was a closure of the callee's code when it was reached from one along argument, capture and block-result edges and from no closure of other code; a closure of other code reaching a lifted parameter through a flow or a call result was not seen, so one code's summary ran over another closure's captures. D5 "What the rules are checked on" states that a direct call takes its environment from the known binding it calls, and each lifted parameter and capture that stands for it keeps its code's identity on every incoming edge. The facts say which binding it stands for (`known_code`), and `call_env_operand` checks identity locally at `call_env` and on each edge into such a value; `accept_known_closure_through_lifted_parameter` and its integrity edits (another closure of the same type, a join, a call result, a parameter of built code).
- **A6. The surface grammar of `region` and `at`.** Closed by design section 4 ("The words of regions"), decided after a consult of two reviewers (records:reviews/2026-12-19-region-syntax-consult.md@1aa8eb2): `region` and `at` are reserved words, `limit` is read as a word only after `region r`, and `at` binds as a type constraint does, left associative, so `x :: xs at r` places the outer cons and `if c then A x else B y at r` places only `B y`.
- **A7. What `n` in `limit n` may be.** Closed by D5 (`region r limit n in e end`) and the owner's decision on region limits (design 20, "Region limits"): any expression of an integer or word type, evaluated each time the block is entered, before the region opens, with the region not in scope; a negative value opens an empty region and one beyond the scratch left opens what is left, no value wrapping (design 5, "Overview"). The spec carries no limit: its facts are about region names and the flows of references, and a limit is a scalar.
- **A12. A `fn` applied where it stands.** This specification's design text names a function bound by `fun`, or by `val` directly to a `fn`, as known, and its application as a direct call; it says nothing of `(fn y => e) x`, placed or not, which no name binds. Closed by design section 8 ("Calls are direct"): a `fn` itself applied is one direct call of its code, with the closure it builds as its environment, and the compiler reads it so.
- **C1. Which check of the compiler enforces the innermost rule.** D5 states the rule on the program as written, and gave no check of the core program for it. Closed by D5 ("What the rules are checked on", "Verification"): validation of the core program refuses a region that is not the innermost one open where it is named, so the compiler's locality checker, which reads only validated programs, has no check of the rule, and a source case that breaks it stops at the type checker's diagnostic (`reject_alloc_in_outer_region`). `region_not_innermost` states the rule, and the compiler's integrity run requires that no print breaks it, an independent check of validation on every compiled program.

### Open

- **A1. Whether the region component of an argument tuple is a leaf.** D5 "Leaves" numbers positions by one expansion and gives `unit` no leaf; it does not say whether a `region` component takes a number. *Choice:* it is no leaf and takes no number (`Bytes.copyIn`'s view is position 1), as in the compiler's core program, where a region is a name and no leaf stands for it, so the printer numbers the leaves it has. The verdict does not depend on it, only the agreement of printer and specification, which the compiled case `reject_vector_from_list_checked_through_body` checks at a position after a region.
- **A2. An array element write reports under rule 3.** Rule 6 names an array element, and the write is a native call whose element parameter is unmarked, so a local element is `local_argument_retained` at the write, not `local_in_mutable_field` (`reject_local_stored_in_array`). Same verdict, another label; the diagnostic of rule 6 is the front end's to word.
- **A5. The types of a writer operation's other operands.** Sections 7 and 13 name `Tx.send (tx, done, fn w => ...)` and `Buffer.buildInto (w, ...)` without settling whether `tx`, `done`, the builder and the result of `Tx.send` borrow. *Choice:* data leaves, so they have no rows and the callback is position 3. If one borrows, the print gains rows and positions shift; the verdicts of the writer cases do not change, because each rests on the callback alone.
- **A8. How environment slots are numbered.** The schema numbers positions over all the leaves of a parameter tuple or result, and says only "environment slot `index`" for `env` and `capture`. *Choice:* slots are numbered from 1 over all the captured leaves, data leaves included, as positions are, so the slots of a code may have gaps. Only the agreement of `env` and `capture` matters to integrity.
- **A9. The marks of the operations on refs, arrays and vectors.** The schema states an unmarked result for a read of a ref or an element, an unmarked element parameter for an element write, and a marked argument and result for the freeze; it does not state the mark of the object a read, a write or a length is applied to. *Choice:* that object is marked `local`, as the cases' `Array.update`, `Array.length` and `Vector.length` are, so an operation on a region object retains nothing; the initial element of a new array is unmarked and its result global (rule 6). These marks are typing's fact, stated with the type of each primitive; the print reads them from there.
- **A10. A heap closure that captures only data.** `standalone` names "a `fn` with an empty environment" and `heap_alloc` a closure built in the heap. *Choice:* a heap `fn` that captures any leaf, data included, is `heap_alloc`; one that captures nothing is `standalone`. Both are global, so no verdict depends on it.
- **A11. A result leaf that nothing binds.** The schema gives such a leaf no `call_result` (`keep` in `accept_results_by_position`). The core program defines every result leaf of a call, so the compiler's print has a value and a `call_result` for it. No verdict depends on it: the value is used nowhere. *Choice:* to be settled by reading every borrowing result leaf as a value.

Nothing in D5 was beyond Strata.
