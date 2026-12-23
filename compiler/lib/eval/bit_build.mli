(** Bit_build: a build's three phases, the evaluator's one reading of a
    builder.

    Evaluate.  The segments are taken in source order, each segment's term
    before its size: an operand is evaluated by the caller's function, a
    literal is its value, and a [pad] field's [_] writes zeros.  A size is
    computed in [int] as Bit_match computes it: a name whose value does not
    fit [int] or an operation that overflows faults with [Overflow], a zero
    divisor with [Divide_by_zero], and the build stops there, the later
    operands unevaluated.

    Check.  The fields are checked in source order, each for its size
    (from 0 to its [max], else [Bounds]), start (a little-endian integer
    or a [bytes] field on a byte boundary, else [Bounds]), end (within
    [int], else [Overflow]) and value (an integer within its field, else
    [Overflow]; an operand of a sized field as long as the size, else
    [Bounds]); then the value as a whole, which must end on a byte
    boundary unless any length is allowed, else [Bounds].  The first
    failure is the build's fault.

    Write.  The caller is asked for room for the value's length before any
    of it is made, so a build it cannot afford allocates nothing.  The
    value is then made whole in a new owner: an integer in two's complement, big
    endian from its first bit or little endian by bytes, an operand's bits
    copied, a [pad] field zero, and the bits after the value's end in its
    last byte zero.  The evaluator runs without resource limits, so only a
    writer refuses the room. *)

(** A build's fault and where it lies: the segment whose check or size
    failed, or [None] for the value as a whole. *)
type failure = { fault : Isa.fault; at : Span.t option }

(** What a build gave: its value, the refusal of the room it asked for, or
    its first failure. *)
type 'refusal outcome =
  | Built of Bit_string.t
  | Refused of 'refusal
  | Faulted of failure

(** [build ~operand ~scope ~whole_bytes ~reserve segments] runs the three
    phases: [operand] evaluates a segment's operand, [scope] gives the
    names its sizes read, [whole_bytes] requires the value to end on a
    byte boundary, and [reserve] is given the checked value's length in
    bits before the write; its error, or an exception it raises, ends the
    build. *)
val build :
  operand:('exp -> Value.t) ->
  scope:Value.env ->
  whole_bytes:bool ->
  reserve:(int -> (unit, 'refusal) result) ->
  'exp Typed_tree.build_segment list ->
  'refusal outcome
