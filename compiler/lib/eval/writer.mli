(** Writer: one output block of a fixed number of bytes and the count of
    the bytes written to it, which only an append raises.  Whoever makes one
    lends it to a program and reads what the program wrote.  The value of an
    append is made whole before it is added, so there is no append half
    done, and nothing lies beyond the count. *)

type t

(** Why an append is refused: a value longer than the block, or one that
    does not fit the room left. *)
type refusal = Too_large | Full

(** [make ~capacity] is an empty block of [capacity] bytes.
    [Invalid_argument] when that is negative. *)
val make : capacity:int -> t

(** [room writer ~bytes]: whether a value of [bytes] bytes fits now, a
    block that can never hold it named before one that is full. *)
val room : t -> bytes:int -> (unit, refusal) result

(** [append writer value] adds the bytes of [value] behind those counted.
    [Invalid_argument] when [value] is not whole bytes or has no room. *)
val append : t -> Bit_string.t -> unit

(** The bytes counted, in the order they were appended. *)
val contents : t -> string
