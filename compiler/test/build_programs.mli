(** Build_programs: programs that build byte and bit strings, for the differential test, which runs each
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

(** Builds with [bytes], [bits] and [pad] fields and computed sizes:
    copies at every byte phase and longer than a chunk, empty ones, sources
    in the heap and in regions, sizes of every kind, the telemetry frame
    through its match and its parse, each check that fails alone, and pairs
    of failing checks in both orders. *)
val run_programs : program list

(** Builds that pass their checks and find no room, each with its fault:
    the runtime's own stops, which the evaluator does not have. *)
val past_their_room : (Isa.fault * string * string) list

(** Builds that fail a check and whose destination has no room either, each
    with the check's fault: the run gives it, never the destination's. *)
val checked_before_room : (Isa.fault * string * string) list

(** The first of those with its field in range: RegionLimit. *)
val past_its_region : string

(** Concatenations: of no part, of empty ones, of parts shorter and longer
    than a chunk, cut from other values, shared, in a region and out of one,
    given as values, at build time, in a loop, of concatenations and as long
    as a byte string may be. *)
val concatenations : program list

(** Concatenations whose value is too long or finds no room, each with the
    fault the compiled program gives; the evaluator has no limits. *)
val refused_concatenations : (Isa.fault * (string * string)) list

(** Where a concatenation puts its value: [Bytes.concatHeap] or
    [Bytes.concatIn]. *)
type destination = In_heap | In_region

(** [concatenation destination ~times ~parts ~bytes]: a program that
    concatenates one list of [parts] values of [bytes] bytes each, [times]
    times. *)
val concatenation : destination -> times:int -> parts:int -> bytes:int -> string

(** [spec_programs text]: the builds of the bit-syntax specification's
    cases, the records of [text] (bit_vectors.txt), whose destination is a
    region or the heap. *)
val spec_programs : string -> program list

(** Builds drawn from fixed seeds: one to five fields of any width,
    signedness and byte order, their operands at the edges of their
    ranges, one past them or anywhere between. *)
val generated_programs : program list

(** Builds drawn from fixed seeds: one to six fields, of integers, copies
    of any bits of one source and zeros, their sizes computed; a size, a
    max, a start or the whole length is sometimes wrong. *)
val generated_run_programs : program list
