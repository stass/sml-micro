(** Bit_pattern: a bit pattern as typing leaves it, in the typed tree and
    in the core program.  It names the source's variables and nothing else
    of the typed tree, so the core program can hold one without knowing
    the tree. *)

type size = Value_var.t Bit_size.t
(** A size's names are, in a pattern, binders of earlier fields and
    constants; in a build, variables in scope. *)

type format =
  | Bit_integer of { signed : bool; width : int; endian : Ast.endian }
  | Bit_run of { run : Ast.run; size : size option; max : int option }
      (** [size] is [None] for an unsized last field *)

type term =
  | Bit_bind of { var : Value_var.t; ty : Types.t }
      (** [ty] is the type the field binds: an integer type, [bytes] or
          [bits] *)
  | Bit_skip
  | Bit_literal of { negative : bool; magnitude : Int64.t }
      (** an integer or word literal, which the field must equal *)
  | Bit_pin of Value_var.t
      (** a variable or constant of the type the field binds *)

(** A bit pattern's field as typing leaves it, once the layout check has
    accepted it: every name resolved to its binder, a size's literal an
    [int] value and a [max] the value of its constant. *)
type field = {
  term : term;
  format : format;
  term_span : Span.t;
  format_span : Span.t;
}

(** A bit pattern: its fields in field order, and the schedule of their
    checks the layout check gave, which every reader of the pattern
    follows. *)
type t = {
  fields : field list;
  schedule : Bit_layout_check.schedule;
}
