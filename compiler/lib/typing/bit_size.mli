(** Bit_size: the size of a run in a bit layout, and its one evaluator.

    A size is an integer literal, a name, or an operation on two sizes.
    Its value is computed in [int] by the arithmetic of a run: a name's
    value fits [int], no operation overflows or divides by zero, and [div]
    and [mod] floor; the left operand is computed first, and its failure
    is the size's.  A literal outside [int] has no value, which typing
    refuses at the literal.  Typing computes a static size with the values
    of the constants it names, and the evaluator a size with the values in
    its scope; both through [value], so the two never differ. *)

type 'name t = private
  | Literal of Exact.t  (** as written, which may lie outside [int] *)
  | Name of 'name
  | Operation of {
      operator : Ast.size_operator;
      left : 'name t;
      right : 'name t;
    }

(** [of_ast size] is [size] as written, its names as strings. *)
val of_ast : Ast.size -> string t

val map : ('a -> 'b) -> 'a t -> 'b t

(** The names a size reads, in the order they are written. *)
val names : 'name t -> 'name list

(** Why a size has no value: a fault of the arithmetic of a run, or a
    literal outside [int] reached before any fault. *)
type failure = Fault of Integer_arithmetic.fault | Literal_beyond_int

(** [value name size] is [size]'s value with [name] giving each name's
    value: [Overflow] when a name's value does not fit [int] or an
    operation overflows, [Divide_by_zero] for a zero divisor. *)
val value : ('name -> Exact.t) -> 'name t -> (Exact.t, failure) result
