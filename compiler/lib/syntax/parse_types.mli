(** The types of Parse's answers, declared once for parse.mli and
    parse.ml. *)

type problem =
  | Source_too_large  (** above Parse.max_source_bytes *)
  | Invalid_utf_8  (** the span is the first byte that is not *)
  | Lexical of Lexer.problem
  | Unexpected of Parser.token
      (** A syntax error at this token.  The token may carry text of the
          source, which a diagnostic never shows: Parse.describe names
          only its kind. *)
  | Misplaced_annotation of Annotation.t
      (** an annotation that does not stand before `fun` *)
  | Refused_form of Grammar_refusal.t
      (** an SML core form that design 4 leaves out *)
  | Too_deep  (** a node nested deeper than Parse.max_nesting *)

type error = { span : Span.t; problem : problem }
