(** Write_back: the evaluator's values written back into the typed tree
    (design 8, "Top-level values"), the tree monomorphization settles
    and lowering reads.

    Each use of a top-level binder whose value the evaluator computed as a
    primitive becomes that primitive ([Typed_tree.Operation]) at the type
    and span of the use, so [U8.toInt x] is the primitive applied
    (design 8, "How the Basis names a primitive").  Each use of a
    top-level binder whose value is a top-level [fun] other than its own,
    such as [not] of [val not = Bool.not], becomes a use of that function
    at the type of the use, so [not b] is a direct call of [Bool.not] and
    [not] as a value is the function value [Bool.not] is (design 8, "From
    value to constant").  Every other value
    stays a use of its binder, which lowering reads as the evaluator's
    constants (tracker [lowering_value_constants_stopgap]). *)

(** A program the evaluator ran to its end, with its values written back:
    the one way into monomorphization and lowering ([Mono.program]).  A
    tree reaches them only with the values evaluated from it and the
    environment its elaboration left, so no stage sees a tree whose
    primitives were not written back, values of another tree, or an entry
    looked up in another elaboration. *)
type t

(** [program checked] runs the evaluator over the tree of the closed
    program the match check accepted, and writes back the values it
    answers; or the evaluator's first stop, which stops the build (design
    8, "Top-level values"). *)
val program : Match_check.checked -> (t, Eval.stopped) result

(** The tree with the values written back. *)
val typed : t -> Typed_tree.program

(** The environment the program leaves, in which its entries are looked
    up ([Mono.program]). *)
val environment : t -> Env.t

(** The Basis's items as typing gave them, before any value was written
    back: where a builder's body is looked up (Basis_bodies), so that a
    function of the program is never taken for one. *)
val basis : t -> Typed_tree.program

(** The evaluator's values of the tree's top-level binders, in order. *)
val bindings : t -> Eval.binding list
