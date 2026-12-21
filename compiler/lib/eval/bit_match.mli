(** Bit_match: a bit pattern's layout checked against a [bytes] or [bits]
    value by the order rule, the evaluator's one reading of a layout.

    A field is the run of the value's bits one segment covers, and it has
    up to five checks.  Size, for a sized [bytes], [bits] or [pad] field:
    the size is computed in [int] (each name's value fits [int], no
    operation overflows or divides by zero, [div] and [mod] floor) and
    lies from 0 to its [max].  Start, for a little-endian integer field or
    a [bytes] field: the field starts on a byte boundary.  End, for every
    field but a final unsized one: the field's end fits [int].  Presence:
    the value reaches the field's end; a final unsized field takes the rest
    and is always present.  Content, for a literal or a pin: the field's
    value, read with its width, byte order and signedness, equals the
    whole value of the literal or the pinned name.

    The order rule.  A size, start or end check reads the binders its sizes
    name, and its due field is the last field it reads; a check that reads
    none is static, and typing has made it.  The fields are taken in order:
    presence ([Need] when the value is short), then content, then the
    binding; then every check due at that field, in the order of the fields
    they belong to and, for one field, size, start, end.  The first check
    that fails is the result, and a [Bad]'s offset is the start of the last
    field the check reads, which has been taken.  So no check reads a
    binder before it has a value, and a bad length is found before the
    fields between it and the payload it sizes are awaited.

    A field is placed once its end check has passed (or is static), and
    the known extent is the end of the last placed field: [Need k] is the
    known extent, when the first missing field is met, less the value's
    length.

    Matching a whole value is the same reading: the pattern matches when
    the layout is [Done] with every bit of the value used.  Every failure
    rejects the clause, so for a match the order decides nothing. *)

(** Why no value that extends the one read can match. *)
type reason = Types.parse_reason =
  | Literal  (** a literal or pin that its field does not equal *)
  | Length  (** a size that is not valid, or an end beyond [int] *)
  | Alignment  (** a field that must start on a byte boundary does not *)

type outcome =
  | Done of { used : int; scope : Value.env }
      (** every check passed: [used] bits, the end of the last field, or
          the whole value after a final unsized field; [scope] is the
          scope given with the layout's binders added *)
  | Need of int  (** at least that many more bits are needed *)
  | Bad of { reason : reason; offset : int }
      (** the first failed check, at the start of the last field it
          reads, in bits *)

(** [parse scope fields ~home value] reads [value] with the layout
    [fields], whose pins and constants [scope] gives values; [home] is the
    youngest region [value] reaches, which every view bound from it
    reaches too. *)
val parse :
  Value.env ->
  Typed_tree.bit_field list ->
  home:Value.origin ->
  Bit_string.t ->
  outcome

(** [matches scope fields ~home value] is [scope] with the layout's
    binders added when the layout reads all of [value], and [None] when it
    does not match; [home] is as for [parse]. *)
val matches :
  Value.env ->
  Typed_tree.bit_field list ->
  home:Value.origin ->
  Bit_string.t ->
  Value.env option

(** [size scope ~at size] computes [size] in [int], with the names
    [scope] gives: [Overflow] when a name's value does not fit [int] or an
    operation overflows, [Divide_by_zero] for a zero divisor, the left
    operand's failure first.  [at] is the size's place, for an internal
    error. *)
val size :
  Value.env ->
  at:Span.t ->
  Typed_tree.bit_size ->
  (int, Integer_arithmetic.fault) result
