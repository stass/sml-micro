(** Sendable: which types a message can have, and the codec table and figures
    of a message of such a type.  A message is copied from one process to
    another, so its type holds no function, no mutable object and nothing that
    only its own process can use, at any depth; and every step that writes or
    reads one is bounded by the figures of its type.  The leaves of a message,
    their bytes and the bounds are [spec/codec]'s (Codec). *)

type step = Sendable_types.step
type part = Sendable_types.part
type refusal = Sendable_types.refusal
type error = Sendable_types.error
type figures = Sendable_types.figures

(** A type the check accepted, for a message at [span] of [program] under a
    message limit of [limit] bytes.  [ty] is the type as the source has it,
    its seals and labels included, which the table does not show. *)
type t = private {
  program : Mono.t;
  ty : Types.t;
  span : Span.t;
  limit : int;
  table : Codec_table.t;
  figures : figures;
}

(** [check t place span ty ~limit]: the codec table of a message of type [ty]
    and its figures under a message limit of [limit] bytes, or the first
    reason no message has that type (a limit below one or past an [int]
    stops as an internal error): a part it cannot hold, the first in the
    order the type is written, a record's fields in label order; else a
    figure past its bound, in the order of the fields of [figures].  [ty] is
    the type of the construct [span] at [place] in the program [t], with no
    type variable. *)
val check :
  Mono.t -> Mono.place -> Span.t -> Types.t -> limit:int -> (t, error) result

(** [describe error] is the refusal as one line, without its span: the type,
    the reason with its bound, the place inside the type or the constructors
    that reach the figure, and what to send instead, where one answer serves
    every program. *)
val describe : error -> string

(** [place_text place] is [", at "] and the steps of [place], or nothing for
    the type itself. *)
val place_text : step list -> string
