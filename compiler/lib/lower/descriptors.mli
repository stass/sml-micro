(** Descriptors: the message descriptors of one app.  A descriptor is a codec
    table with its figures under the app's message limit, and message types
    of one table share one: [int] and [{a : int}] do, [bytes] and [string] do
    not. *)

(** [types] are the message types of the table, one or more, in the order
    given; the names of constructors in [table] are those of the first, and
    [span] is where it is a message's.
    Whether a type may leave the app is a question about the type and not
    about its descriptor. *)
type descriptor = {
  table : Codec_table.t;
  figures : Sendable_types.figures;
  types : Types.t list;
  span : Span.t;
}

type t

(** [number ~limit messages] numbers the tables of an app's message types, from
    zero.  The numbers follow from the content of the tables, so neither the
    order of [messages] nor that of the program's declarations changes them,
    but for tables alike in all but which of two datatypes of one name they
    build, whose order the program fixes.  [limit] is the app's message
    limit: a message checked under another, or messages of two programs, stop
    as an internal error. *)
val number : limit:int -> Sendable.t list -> t

(** The descriptors, in the order of their numbers. *)
val descriptors : t -> descriptor list

(** The number of the descriptor of a message type, one of those numbered;
    any other stops as an internal error. *)
val number_of : t -> Sendable.t -> int
