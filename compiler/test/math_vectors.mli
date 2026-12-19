(** Math_vectors: the reference vectors of float_reference/math.txt for
    one float type, read as SMLMicro calls of the Basis's [Math] or
    [F32.Math], the bound each result must meet, and the evaluator's
    results.  test_math checks the evaluator's results against the
    bounds; the differential test compares the compiled build's and the
    VM's with the evaluator's, bit for bit. *)

(** What differs between the [real] and the [f32] vectors. *)
type format = {
  type_name : string;  (** the type's name in math.txt and in SMLMicro *)
  math : string;  (** the structure that holds its Math *)
  bits_structure : string;  (** the structure that makes its values from bits *)
  pattern_format : Float_pattern.format;
  sign : int64;  (** its sign bit *)
}

val real : format
val f32 : format

(** One line of math.txt: the call of [name] at [arguments], one or two
    bit patterns, whose result must lie between [low] and [high]. *)
type vector = {
  line : string;
  name : string;
  arguments : int64 list;
  low : int64;
  high : int64;
}

(** [vectors format text]: the vectors of [format]'s type in [text], the
    contents of math.txt, in order.  A line it cannot read fails with
    [Failure]. *)
val vectors : format -> string -> vector list

(** [operand format bits]: the SMLMicro expression of the float of
    [format] whose pattern is [bits]. *)
val operand : format -> int64 -> string

(** [call format vector]: the SMLMicro expression of the vector's call. *)
val call : format -> vector -> string

(** [accepted format vector got]: [got] has the sign bit of the vector's
    [low] and [high] and its magnitude bits lie between theirs, which for
    an exact result means its bits. *)
val accepted : format -> vector -> int64 -> bool

(** [evaluate format vectors]: each vector's result as its bits, in order,
    computed by the reference evaluator over the Basis as one program of
    top-level values.  A program the front end refuses, an evaluation that
    stops or a result of another type fails with [Failure]. *)
val evaluate : format -> vector list -> int64 list
