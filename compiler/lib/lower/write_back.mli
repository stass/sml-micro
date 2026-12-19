(** Write_back: the evaluator's values written back into the typed tree,
    the tree monomorphization settles and lowering reads.

    Each use of a top-level binder whose value the evaluator computed as a
    primitive becomes that primitive ([Typed_tree.Operation]) at the type
    and span of the use, so [U8.toInt x] is the primitive applied.  Each
    use of a primitive that lowering compiles as Basis code
    (Primitive_lowering.Body), written as the primitive or through such a
    binder, becomes instead a use of its body's binder (Basis_bodies) at
    the type of the use: applied, as a value or aliased, it is an ordinary
    known function, and no primitive with a body is left in the tree.
    Each use of a top-level binder whose value is a top-level [fun] other
    than its own, such as [not] of [val not = Bool.not], becomes a use of
    that function at the type of the use, so [not b] is a direct call of
    [Bool.not] and [not] as a value is the function value [Bool.not] is.
    Each use of a top-level binder whose value is a constructor becomes
    that constructor ([Typed_tree.Con]).  A top-level [val f = fn rules],
    its pattern a variable and its definition directly a [fn], is the
    function [f], a group of its own whose clauses are the rules, before
    the evaluator runs, so [f] and every alias of it are that known
    function.  Every other value stays a use of its binder, which lowering
    reads as the evaluator's constants. *)

(** A program the evaluator ran to its end, with its values written back:
    the one way into monomorphization and lowering ([Mono.program]).  A
    tree reaches them only with the values evaluated from it and the
    environment its elaboration left, so no stage sees a tree whose
    primitives were not written back, values of another tree, or an entry
    looked up in another elaboration. *)
type t

(** [program checked] runs the evaluator over the tree of the closed
    program the match check accepted, and writes back the values it
    answers; or the evaluator's first stop, which stops the build.
    Raises [Internal_error.Stop] when the Basis's bodies are not as
    lowering's facts name them: a body declared twice or at another type
    scheme, or a use, anywhere in the tree, of a primitive whose body the
    Basis does not declare.  Only a defective Basis gets there, never a
    program's source. *)
val program : Match_check.checked -> (t, Eval.stopped) result

(** The tree with the values written back. *)
val typed : t -> Typed_tree.program

(** The environment the program leaves, in which its entries are looked
    up ([Mono.program]). *)
val environment : t -> Env.t

(** The evaluator's values of the tree's top-level binders, in order, the
    hidden parts of [local]s included. *)
val bindings : t -> Eval.binding list
