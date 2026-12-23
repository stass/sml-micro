(** String_programs: programs over [string] values, for the differential
    test.  Each [main] gives an [int] digest of the texts, characters and
    comparisons it computed, or faults. *)

(** What the evaluator gives of a program, which the program's writer
    states too: a value, or the fault [Bounds]. *)
type outcome = Value | Bounds

type program = { name : string; text : string; outcome : outcome }

(** The functions these programs share, each over [Bit_programs.digests]:
    [digest], [digest_all], [combine] and the rest. *)
val digests : string

val written_programs : program list

(** Programs, by name, that join texts of more bytes together than the limit
    of a byte string, by [^] and from a list: the compiled program
    faults with ObjectTooLarge, and the evaluator, which has no limits, does
    not. *)
val past_the_limit : (string * string) list

(** [compared a b]: a program whose [main] compares and joins two texts made from
    [a] and [b], one a view cut from the middle of another, so a
    comparison of owners or of offsets differs from one of bytes. *)
val compared : string -> string -> string

(** [matched ~literals subject]: a program that matches [subject] with a
    rule for each of [literals] and a last [_], and gives the number of
    the rule that ran, from 1, or 0. *)
val matched : literals:string list -> string -> string

(** Texts drawn from a fixed seed: every pair compared, and each matched
    with literals near it. *)
val generated_programs : program list
