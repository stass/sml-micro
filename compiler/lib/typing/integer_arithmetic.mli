(** Integer_arithmetic: the integer operations of SMLMicro at
    one integer type, the one definition of them that the evaluator uses
    and constant folding is to share.

    Every operation computes its exact result first (Exact) and then
    applies the type's width: a signed type faults with [Overflow] when the
    result leaves its range, and an unsigned type keeps the result modulo
    [2^width], as its arithmetic is modular.  [div] and [mod] floor, and a
    zero divisor faults with [Divide_by_zero] at every type.  So the signed
    minimum divided by [~1] overflows, and the signed minimum modulo [~1]
    is [0].  The width of each type, and whether it is signed, come from
    [Types.integer_form] alone. *)

(** The language faults of SMLMicro that integer arithmetic raises. *)
type fault = Overflow | Divide_by_zero

(** [fits integer n] says whether [n] is a value of [integer]. *)
val fits : Types.integer -> Exact.t -> bool

(** [form_holds ~source ~target] says whether every value of [source] is a
    value of [target]. *)
val form_holds : source:Types.integer_form -> target:Types.integer_form -> bool

(** [form_fits form n] says whether [n] is a value of [form]. *)
val form_fits : Types.integer_form -> Exact.t -> bool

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

(** [negate integer a] is [0 - a]: [Overflow] at the signed minimum,
    two's complement at an unsigned type ([~]). *)
val negate : Types.integer -> Exact.t -> (Exact.t, fault) result

(** [absolute integer a] is [a] when it is nonnegative, else [negate]
    ([abs]). *)
val absolute : Types.integer -> Exact.t -> (Exact.t, fault) result

(** [quotient integer a b] and [remainder integer a b] are [quot] and
    [rem]: the quotient truncated toward zero and the remainder with the
    sign of [a].  A zero divisor faults with [Divide_by_zero]; the signed
    minimum by [~1] faults with [Overflow] under [quotient], and its
    remainder is [0]. *)
val quotient : Types.integer -> Exact.t -> Exact.t -> (Exact.t, fault) result

val remainder : Types.integer -> Exact.t -> Exact.t -> (Exact.t, fault) result

(** The bit operations act on the two's-complement pattern of a value at
    its type's width, and read the result pattern back as a value of the
    type; they never fault. *)
val bitwise :
  Types.integer -> Primitive.bitwise -> Exact.t -> Exact.t -> Exact.t

val complement : Types.integer -> Exact.t -> Exact.t

(** [truncate integer a] is the value of [integer] whose pattern is the
    low bits of [a]'s, SMLMicro's [truncate]: [a] may be of any integer
    type, and the result never faults. *)
val truncate : Types.integer -> Exact.t -> Exact.t

(** [shift integer direction a count] shifts the pattern of [a] by
    [count], a nonnegative number.  Shifts are total: a count at or past the
    width gives 0, or for [Right_arithmetic] the sign bit in every place. *)
val shift : Types.integer -> Primitive.shift -> Exact.t -> Exact.t -> Exact.t
