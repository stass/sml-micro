(** The core forms of Standard ML that the grammar reads only to refuse
    them (design 4, "Fixed operators and the core forms left out").  Each
    refusal's diagnostic (Parse.describe) names what to write instead. *)

type t =
  | Rebound_infix of Infix.t
      (** a binding of an infix identifier: [fun op + ...],
          [val op + = ...], a pattern that binds [op ::], or a constructor
          spelled as one *)
  | Infix_clause of Infix.t
      (** a [fun] clause in infix form, such as [fun x + y = ...] *)
  | Constructor_op  (** [op] before a constructor in a [datatype] *)
  | Val_and_rec  (** [rec] after [and] in a [val] *)
  | Top_level_expression
      (** an expression where a top-level declaration may start *)

(** Raised by a semantic action of the grammar at the span of the form;
    Parse turns it into its error. *)
exception Refused of Span.t * t
