(** Sendable: which types a message can have, and what a message of such a
    type takes.  A message is copied from one process to another, so its
    type holds no function, no mutable object and nothing that only its own
    process can use, at any depth; and every step that writes or reads one is
    bounded by the figures of its type.  The leaves of a message, their bytes
    and the bounds are [spec/codec]'s (Codec). *)

type step = Sendable_types.step
type part = Sendable_types.part
type refusal = Sendable_types.refusal
type figures = Sendable_types.figures

(** [check t place span ty ~limit]: the figures of a message of type [ty]
    under a message limit of [limit] bytes, or the first reason no message
    has that type: a part it cannot hold, the first in the order the type is
    written, a record's fields in label order; else a figure past its bound,
    in the order of the fields of [figures].  [ty] is the type of the
    construct [span] at [place] in the program [t], with no type variable. *)
val check :
  Mono.t ->
  Mono.place ->
  Span.t ->
  Types.t ->
  limit:int ->
  (figures, refusal) result

(** [describe ty refusal] is the refusal of [ty] as one line: the type, the
    reason with its bound, and the place inside the type or the constructors
    that reach the figure. *)
val describe : Types.t -> refusal -> string
