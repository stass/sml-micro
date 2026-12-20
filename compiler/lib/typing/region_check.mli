(** Region_check: the rules of the type checker on regions, checked on a
    top-level declaration once its types are known.

    A region is a compile-time name, never a value.  Its type, [region],
    stands only as the type of a region name and, in a function type, as
    the argument or one component of the argument tuple; no other type
    holds it, and no type variable is instantiated with it.  A region name
    stands only after [at] and as an argument of a call, and only in the
    function body that binds it, a [fn] or [fun] written there being a
    function body of its own.  The region named there is the innermost one
    open: the nearest enclosing [region] block of the same function body,
    or else the function's one region parameter.  A known function whose
    region parameter is not its last, used with fewer arguments than it
    declares, stands for a [fn] that could return a closure over the
    region, so it is refused too.  Together these keep a region name
    from being stored, returned or captured.

    A check of a type past the typing budget, or deeper than
    [Types.max_depth], refuses the declaration with that bound's
    diagnostic; [dec] and [instance] spend the budget of [cx].

    Entry points: [known], [dec], [instance], [unwritten_limit],
    [first_use].  Callers: Infer, Driver. *)

(** The known functions ([fun]) declared so far whose region parameter is
    not their last, with the number of parameters each declares.  One per
    program, shared by its declarations. *)
type known

val known : unit -> known

(** [dec cx known d] checks the decided top-level declaration [d], whose
    types are final, and records its known functions in [known]. *)
val dec : Types.cx -> known -> Typed_tree.dec -> (unit, Type_error.t) result

(** [instance cx span args] checks the types that one use of a polymorphic
    name at [span] instantiates its type variables with. *)
val instance :
  Types.cx -> Span.t -> Types.t list -> (unit, Type_error.t) result

(** [first_use program]: the span of the first region block, [at] or
    type that mentions [region] in [program], if any; for the stages that
    do not compile regions, which refuse such a program whole. *)
val first_use : Typed_tree.program -> (Span.t option, Type_error.t) result

(** [unwritten_limit program]: the span of the first region limit in
    [program] that is still a name once top-level values are written
    back, so that no top-level value that is a count of bytes stands
    behind it; the build refuses it. *)
val unwritten_limit : Typed_tree.program -> Span.t option
