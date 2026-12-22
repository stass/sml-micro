(* Span: source positions as a file, lines and byte columns.

   The lexer counts lines (Lexing.new_line at every newline it reads) and
   bytes; a position here is the line and the byte column, both from 1, so
   a diagnostic points where an editor counting bytes does.  The file is
   the name Parse gave the lexer (Lexing.set_filename), which every lexing
   position carries as the same string: a span holds that one shared
   value, never a copy.

   Entry points: [of_lexing], [equal], [describe].  Callers: Parser's semantic
   actions, Parse, every later stage that reports a place in the source. *)

type position = { line : int; column : int }

type t = { file : Source_text.path; start : position; stop : position }

let position_of_lexing (lexing : Lexing.position) =
  { line = lexing.pos_lnum; column = lexing.pos_cnum - lexing.pos_bol + 1 }

let of_lexing ((start : Lexing.position), stop) =
  { file = Source_text.path start.pos_fname;
    start = position_of_lexing start;
    stop = position_of_lexing stop }

let equal_position a b = Int.equal a.line b.line && Int.equal a.column b.column

let before_or_at a b =
  a.line < b.line || (Int.equal a.line b.line && a.column <= b.column)

let contains outer inner =
  Source_text.equal_path outer.file inner.file
  && before_or_at outer.start inner.start
  && before_or_at inner.stop outer.stop

let equal a b =
  Source_text.equal_path a.file b.file
  && equal_position a.start b.start
  && equal_position a.stop b.stop

let compare_position a b =
  match Int.compare a.line b.line with
  | 0 -> Int.compare a.column b.column
  | order -> order

let compare a b =
  match Source_text.compare_path a.file b.file with
  | 0 -> (
      match compare_position a.start b.start with
      | 0 -> compare_position a.stop b.stop
      | order -> order)
  | order -> order

let describe span =
  Printf.sprintf
    "%s:%d:%d"
    (Source_text.escaped_path span.file)
    span.start.line
    span.start.column

let describe_from ~here there =
  if Source_text.equal_path there.file here.file then
    Printf.sprintf "%d:%d" there.start.line there.start.column
  else describe there
