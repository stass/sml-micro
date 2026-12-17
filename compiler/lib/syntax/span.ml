(* Span: source positions as lines and byte columns.

   The lexer counts lines (Lexing.new_line at every newline it reads) and
   bytes; a position here is the line and the byte column, both from 1, so
   a diagnostic points where an editor counting bytes does.

   Entry points: [of_lexing], [describe].  Callers: Parser's semantic
   actions, Parse, every later stage that reports a place in the source. *)

type position = { line : int; column : int }

type t = { start : position; stop : position }

let position_of_lexing (lexing : Lexing.position) =
  { line = lexing.pos_lnum; column = lexing.pos_cnum - lexing.pos_bol + 1 }

let of_lexing (start, stop) =
  { start = position_of_lexing start; stop = position_of_lexing stop }

let describe span =
  Printf.sprintf "line %d, column %d" span.start.line span.start.column
