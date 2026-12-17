(** The infix operators of SMLMicro.

    The language has no fixity declarations (design 4), so the infix
    identifiers are the fixed set of SML's initial basis, with SML's
    precedences (those live in the grammar, parser.mly). *)

type t =
  | Times  (** [*], precedence 7 *)
  | Divide  (** [/], 7 *)
  | Div  (** [div], 7 *)
  | Mod  (** [mod], 7 *)
  | Plus  (** [+], 6 *)
  | Minus  (** [-], 6 *)
  | Concat  (** [^], 6 *)
  | Cons  (** [::], 5, right *)
  | Append  (** [@], 5, right *)
  | Equal  (** [=], 4 *)
  | Not_equal  (** [<>], 4 *)
  | Less  (** [<], 4 *)
  | Greater  (** [>], 4 *)
  | Less_equal  (** [<=], 4 *)
  | Greater_equal  (** [>=], 4 *)
  | Assign  (** [:=], 3 *)
  | Compose  (** [o], 3 *)
  | Before  (** [before], 0 *)

(** [=] and [<>]. *)
type equality = Equal_to | Not_equal_to

(** [+], [-], [*], [/] (floats only), [div] and [mod] (both floor). *)
type arithmetic =
  | Add
  | Subtract
  | Multiply
  | Float_divide
  | Floor_divide
  | Floor_modulo

(** [<], [>], [<=], [>=]. *)
type ordering = Less_than | Greater_than | Less_or_equal | Greater_or_equal

(** An operation the compiler types itself: equality by the scalar rule,
    arithmetic and ordering by overloading. *)
type operation =
  | Equality of equality
  | Arithmetic of arithmetic
  | Ordering of ordering

(** What an operator denotes, which the compiler fixes (design 4, "What
    each operator means"); [op] before an operator gives the same meaning
    as a value. *)
type meaning =
  | Constructor  (** [::], the constructor of the initial [list] datatype *)
  | Operation of operation  (** an operation typing resolves *)
  | Basis_function of { structure : string; name : string }
      (** a fixed name of a Basis function, which takes the pair of
          operands: [@] is [List.append].  It names the Basis's own
          declaration, whatever [List] means where [@] is written. *)

val meaning : t -> meaning

(** [spelling operator] is the identifier the operator is written as:
    [+] for [Plus]. *)
val spelling : t -> string

(** [of_spelling name] is the operator an unqualified identifier spelled
    [name] stands for, if it is one. *)
val of_spelling : string -> t option

(** Every operator, in the order of the type. *)
val all : t list
