(** Source spans: where, in which source file, a construct stands. *)

(** A line and a column, both from 1; a column counts bytes. *)
type position = { line : int; column : int }

(** From the first byte of a construct to the position just after its last
    byte, on the same or a later line, in the source file [file].  Every
    span of one file shares that file's one [path] value. *)
type t = { file : Source_text.path; start : position; stop : position }

(** [of_lexing (start, stop)] is the span between two positions that the
    lexer recorded, in the file the lexer's [pos_fname] names. *)
val of_lexing : Lexing.position * Lexing.position -> t

(** [equal a b] is true when [a] and [b] are the same place: the same
    file, start and stop. *)
val equal : t -> t -> bool

(** A total order of spans, by file, then start, then stop. *)
val compare : t -> t -> int

(** [contains outer inner] is true when [inner] lies within [outer], in
    the same file. *)
val contains : t -> t -> bool

(** [describe span] names where the span starts, as "FILE:L:C", the file's
    name escaped (Source_text.escaped_path). *)
val describe : t -> string

(** [describe_from ~here there] is [there] said from a report at [here]:
    its line and column, as [4:3], where it is in [here]'s file, else the
    whole of [describe there]. *)
val describe_from : here:t -> t -> string
