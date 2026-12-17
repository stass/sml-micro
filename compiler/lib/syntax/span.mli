(** Source spans: where in a source text a construct stands. *)

(** A line and a column, both from 1; a column counts bytes. *)
type position = { line : int; column : int }

(** From the first byte of a construct to the position just after its last
    byte, on the same or a later line. *)
type t = { start : position; stop : position }

(** [of_lexing (start, stop)] is the span between two positions that the
    lexer recorded. *)
val of_lexing : Lexing.position * Lexing.position -> t

(** [describe span] names where the span starts, as "line L, column C". *)
val describe : t -> string
