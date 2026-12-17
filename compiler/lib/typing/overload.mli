(** Overload: the primitives typing resolves by overloading (design 4,
    "What each operator means"), each use to one type: the operation an
    operator denotes, and the initial names [~] and [abs].  They are the
    overloaded part of the one closed set of primitives (Primitive); a use
    records which one it is (Types.site), so a type the use does not admit
    is refused with the primitive named. *)

type t =
  | Operator of Infix.operation
      (** [=], [+], [<] and the rest: a function of a pair of one type *)
  | Negate
      (** [~]: [0 - x] at [x]'s own type, over every integer and float
          type *)
  | Absolute
      (** [abs]: over the signed integer types and the floats only *)

(** [spelling overload] is the name a program writes it with: [+] for
    [Operator (Arithmetic Add)], [~] for [Negate]. *)
val spelling : t -> string

(** The overloads a program names as initial values, by name: [~] and
    [abs].  The operators' operations are reached through their operator
    (Infix.meaning), never by name. *)
val named : t list
