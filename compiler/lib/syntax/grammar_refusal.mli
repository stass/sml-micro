(** The forms the grammar reads only to refuse them: core forms of Standard ML
    that SMLMicro leaves out, and a [val*] outside the declarations of a
    [let].  Each refusal's diagnostic (Parse.describe) names what to write
    instead. *)

type t =
  | Rebound_infix of Infix.t
      (** a binding of an infix identifier: [fun op + ...],
          [val op + = ...], a pattern that binds [op ::], or a constructor
          spelled as one *)
  | Infix_clause of Infix.t
      (** a [fun] clause in infix form, such as [fun x + y = ...] *)
  | Constructor_op  (** [op] before a constructor in a [datatype] *)
  | Replication_parameters
      (** type parameters in a datatype replication:
          [datatype 'a t = datatype u] *)
  | Val_and_rec  (** [rec] after [and] in a [val] *)
  | Top_level_expression
      (** an expression where a top-level declaration may start *)
  | Val_star_outside_let
      (** [val*] at the top level, in a structure or in either part of a
          [local]: it stands only among the declarations of a [let] *)
  | Val_star_and  (** [and] after the binding of a [val*] *)
  | Val_star_rec  (** [rec] after [val*] *)
  | Region_limit_word of string
      (** a word other than [limit] after the name of a [region] block:
          [region r size 64 in ... end] *)
  | Guard_equality
      (** a [fun] clause whose guard ends at an [=] outside parentheses
          that is followed by another: [fun f x if x = 0 = ...] *)
  | Bit_format_unknown of string  (** [f32], [u8x] *)
  | Bit_format_sized of string  (** [u8(2)]: a width is in the name *)
  | Bit_pad_unsized  (** [pad] with no size *)
  | Bit_max_word of { run : string; word : string }
      (** [bytes(n limit 4)]: [run] the format written, [word] the word in
          place of [max] *)
  | Bit_size_operator of Infix.t  (** [bytes(n / 2)] *)
  | Bit_size_literal  (** [bytes(0w2)] *)
  | Bit_pin_operator of Infix.t  (** [+x:u8] *)
  | Parse_arm_word of string
      (** an arm of [parse] that opens with none of its three words:
          [Fail e => ...] *)
  | Parse_arm_shape of parse_arm
      (** an arm of [parse] whose binders have the other arms' shape:
          [Bad r => ...], [Done (n, i) => ...] *)
  | Parse_arm_repeated of { arm : parse_arm; first : Span.t }
      (** an arm of [parse] written a second time, refused at the second;
          [first] is the span of the first *)
  | Parse_arm_missing of parse_arm
      (** a [parse] without one of its arms *)
  | Parse_arm_after_all
      (** an arm after a [parse] has all three: a rule of an enclosing
          [case], [fn] or [parse] that the form took *)

(** The arms of [parse], in the order the form is printed. *)
and parse_arm = Done_arm | Need_arm | Bad_arm


(** Raised by a semantic action of the grammar at the span of the form;
    Parse turns it into its error. *)
exception Refused of Span.t * t

(** The word that opens an arm of [parse]: [Done], [Need] or [Bad]. *)
val arm_word : parse_arm -> string

(** The arm a word opens, if it is one of the three. *)
val arm_of_word : string -> parse_arm option
