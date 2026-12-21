(** Bit_layout_check: the verdicts on a bit pattern or a builder that are
    made before anything runs.

    A layout is checked as written, together with its form, a pattern's
    subject type and the types of the names in scope around it: which
    pairings of a term and a format the form accepts, the widths and
    places of formats, a literal outside its field, a [bytes] field over a
    [bits] subject, the rules on binders, pins and the names a size reads,
    and the static checks, those whose inputs are all constant by syntax,
    made with the arithmetic of a run.  [check] is a function of these
    inputs alone and returns every finding, in field order; the caller
    decides how to report them.

    An accepted layout gets its schedule, which typing carries in the
    pattern and the evaluator follows.

    Callers: typing, and the test that compares the findings and the
    schedules with those of the specification of bit syntax on every
    layout of its cases. *)

(** The type of a name in scope, as far as a rule reads it.  [int] is the
    integer type [I32]. *)
type name_type =
  | Integer of Types.integer
  | Byte_string  (** [bytes] *)
  | Bit_string  (** [bits] *)
  | Other  (** any other type *)

(** A name in scope.  [constant] is the value of a top-level [val] of an
    integer type, and [None] for every other name; a value that does not
    fit [int] may be given as any value outside [int]'s range. *)
type scope_name = { name_type : name_type; constant : int option }

type subject = Subject_bytes | Subject_bits

type form =
  | Pattern of { subject : subject option }
      (** [None]: a subject whose type is not known *)
  | Builder of { whole_bytes : bool }
      (** [whole_bytes]: the destination takes whole bytes only, as every
          one but [Bits.buildIn] does *)

(** The verdicts on a pairing outside the legal ones, each naming the form
    to write instead. *)
type refusal =
  | Expression_in_pattern
  | Byte_string_literal
  | Literal_on_bytes_field
  | Pin_on_bytes_field
  | Pin_on_pad
  | Pad_takes_skip
  | Pin_in_builder
  | Skip_in_builder
  | Word_literal_on_signed_field
  | Real_literal_term
  | Char_literal_term

type rule =
  | Width_out_of_range
  | Little_endian_width
  | Unsized_not_last
  | Segment_refused of refusal
  | Literal_out_of_field
  | Bytes_field_over_bits_subject
  | Binder_repeated
  | Pin_names_own_binder
  | Pin_not_in_scope
  | Pin_type_differs
  | Binder_shadows_integer_variable
  | Binder_reuses_other_integer_type
  | Size_forward_reference
  | Size_names_enclosing_variable
  | Size_names_non_integer
  | Term_type_differs
  | Static_size_invalid
  | Static_misaligned
  | Static_end_beyond_int
  | Static_not_whole
  | Max_not_constant  (** a [max] that is not a constant *)
  | Size_literal_out_of_int
      (** a literal in a size or a [max] outside [int], static or not *)

(** A finding: the rule, the segment it is about (counted from 0; [None]
    for the layout as a whole), the name it is about ([None] where none),
    and where to point. *)
type finding = {
  rule : rule;
  field : int option;
  name : string option;
  span : Span.t;
}

(** [field_type segment] is the type a field of a pattern binds, which a
    builder's term of that field has: an integer field the smallest of 8,
    16, 32 and 64 bits that holds its width, with its signedness, so a
    signed field of 17 to 32 bits binds [int]; [bytes] and [bits] fields
    their own type; [None] for [pad] and for a width outside 1 to 64. *)
val field_type : _ Ast.segment -> Types.t option

(** [field_integer ~signed ~width] is the integer type an integer field
    of [width] bits (1 to 64) binds, as [field_type] reads it. *)
val field_integer : signed:bool -> width:int -> Types.integer

(** The schedule of an accepted layout's checks, the one statement of
    which checks each field has and when each is made, which typing
    carries in a bit pattern and every later reader of the pattern
    follows.

    A pattern's field has up to five checks.  Presence: the value reaches
    the field's end.  Content, for a literal or a pin: the field holds its
    value.  Size, for a sized run: its size is valid.  Start, for a
    little-endian integer field or a [bytes] field: it starts on a byte
    boundary.  End, for every field but a pattern's final unsized one: its
    end fits [int].  A builder's fields have the last three.

    A check is static when every width it reads is static: an integer
    field's, or a run's whose size names only constants; typing has made
    it, with the run-time arithmetic.  Every other check falls due at a
    field: presence and content at their own; a size, start or end at the
    last field whose binder the sizes it reads name.  So a pattern's
    check never reads a binder before it has a value.  A builder's
    widths that are not static (a size naming a variable, an unsized
    operand) are known at their own field, and its checks fall due by
    the same rule; a build has every value before it starts and makes
    its checks in field order, so it does not read its schedule. *)
type schedule

type check = Presence | Content | Size | Start | End
type due = Static | Due_at of int

(** [check form ~lookup ~span segments]: every finding on the layout
    [segments], whose whole text is at [span], in field order, or the
    layout's schedule when there is none.  [lookup] gives the names in
    scope around the layout. *)
val check :
  form ->
  lookup:(string -> scope_name option) ->
  span:Span.t ->
  _ Ast.segment list ->
  (schedule, finding list) result

(** [checks schedule j] is field [j]'s checks with their dues, in the
    order presence, content, size, start, end. *)
val checks : schedule -> int -> (check * due) list

(** [due_at schedule d] is every check that falls due at field [d], each
    with its field, in the order they are made: by field, and for one
    field in the order of [checks]. *)
val due_at : schedule -> int -> (int * check) list

(** [static_width schedule j] is field [j]'s width in bits when it is
    static, and [None] when it is known only at its due field. *)
val static_width : schedule -> int -> int option

(** The name of a rule in the specification of bit syntax; for a refused
    pairing, the name of its diagnostic. *)
val rule_name : rule -> string

(** The diagnostic of a finding, which says what to write instead. *)
val text : finding -> string

(** The pairings, for the test that compares them with the
    specification's table. *)

type form_kind = Pattern_form | Builder_form
type segment_kind = Uint | Sint | Bytes | Bits | Pad
(** [Literal] is an integer literal; [Word], [Real] and [Char] the other
    literal terms. *)
type term_kind =
  | Name
  | Skip
  | Literal
  | Word
  | Real
  | Char
  | Pin
  | Expression
  | String

(** [None] for a legal pairing. *)
val pair_verdict : form_kind -> segment_kind -> term_kind -> refusal option
