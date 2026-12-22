(** Build_programs: programs that build byte and bit strings of integer
    fields of constant width, for the differential test, which runs each
    on the evaluator and, compiled, on the runtime and compares what
    [main] gives: an [int] that digests every bit built, or a fault. *)

(** What the evaluator gives of a program, as its writer states it, so a
    program that stops exercising its fault or its value shows. *)
type outcome = Value | Fault

type program = { name : string; text : string; outcome : outcome }

(** Builds written by hand: into the heap and a region, literals, both
    byte orders at every whole width, the order of operands, checks and
    their faults, and builds in a loop, in a given [fn] and in a function
    that is copied. *)
val written_programs : program list

(** Builds whose field is out of its range and whose region has no room,
    each by its name: the run faults with Overflow, never RegionLimit. *)
val checked_before_room : (string * string) list

(** The first of those with its field in range: RegionLimit. *)
val past_its_region : string

(** [spec_programs text]: the builds of the bit-syntax specification's
    cases, the records of [text] (bit_vectors.txt), whose fields are all
    integers and whose destination is a region or the heap. *)
val spec_programs : string -> program list

(** Builds drawn from fixed seeds: one to five fields of any width,
    signedness and byte order, their operands at the edges of their
    ranges, one past them or anywhere between. *)
val generated_programs : program list
