(** Integer_arithmetic: the integer operations of design 4 ("Numbers") at
    one integer type, the one definition of them that the evaluator uses
    and constant folding is to share (design 8, "Reference evaluator").

    Every operation computes its exact result first (Exact) and then
    applies the type's width: a signed type faults with [Overflow] when the
    result leaves its range, and an unsigned type keeps the result modulo
    [2^width], as its arithmetic is modular.  [div] and [mod] floor, and a
    zero divisor faults with [Divide_by_zero] at every type.  So the signed
    minimum divided by [~1] overflows, and the signed minimum modulo [~1]
    is [0].  The range of each type, and whether it is signed, come from
    [Types.integer_range] alone. *)

(** The language faults of design 4 that integer arithmetic raises. *)
type fault = Overflow | Divide_by_zero

(** [fits integer n] says whether [n] is a value of [integer]. *)
val fits : Types.integer -> Exact.t -> bool

(** [literal integer ~negative magnitude] is the integer literal with
    [magnitude] (unsigned, as Ast writes it) at [integer], or [None] when
    the type does not hold it. *)
val literal : Types.integer -> negative:bool -> Int64.t -> Exact.t option

(** [arithmetic integer operation a b] applies [operation] to two values of
    [integer].  [Float_divide] divides floats only, so it never reaches an
    integer type in a typed program. *)
val arithmetic :
  Types.integer ->
  Infix.arithmetic ->
  Exact.t ->
  Exact.t ->
  (Exact.t, fault) result
