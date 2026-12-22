(** Bit_programs: programs that match bit patterns with integer fields,
    for the differential test, which runs each on the evaluator and,
    compiled, on the runtime and compares what [main] gives.

    Each [main] gives an [int] that digests one result for each subject
    it matches: 0 where no clause but the last [_] matches, else a digest
    of the number of the clause and each value it binds, an integer by its
    bits and a view by a digest of its bits.  Every subject is a top-level
    value or a view a program cuts from one. *)

(** [byte_string name hex]: the source of a top-level [val name] of the
    bytes [hex] writes, two digits each. *)
val byte_string : string -> string -> string

(** The source of the functions that digest a [bytes] value
    ([digest_bytes (b, h)]), a [bits] value ([digest_bits (b, h)]) and a
    [u64] ([mix (h, v)]) into the [int] [h], and a list of results. *)
val digests : string

(** [segments layout]: the segments of the source text of a layout, its
    brackets included, each as written. *)
val segments : string -> string list

(** [spec_programs text]: the parse inputs of the bit-syntax
    specification's cases, the records of [text] (bit_vectors.txt), read
    as whole values: one program for each layout and the names in scope
    of its cases, which matches every input of that layout, each in an
    owner of its bytes, with the layout and a last [_].  Each program is
    named after its layout. *)
val spec_programs : string -> (string * string) list

(** [telemetry_program text]: the number of telemetry frames in [text]
    (spec/bytes/telemetry.txt), the number of subjects, every frame and
    every prefix of each, and one program that matches each of them in an
    owner of its own that ends where it ends, with the telemetry frame,
    its header with the rest of the subject, its first byte and version,
    and a last [_]. *)
val telemetry_program : string -> int * int * string

(** Matches written by hand, each over subjects of its own: windows,
    cuts of every signedness and byte order, pins inside and outside
    their field's range, joined runs, sizes read from the input,
    and a field whose presence a short subject does not establish.  Each
    is named. *)
val written_programs : (string * string) list

(** {2 Parse forms}

    Programs whose [main] parses each of their subjects with one layout
    and digests which arm ran, its count, the reason and every binder.
    Each subject's owner ends with the byte the subject ends in, so a read
    past the subject's last byte faults. *)

(** [spec_parses text]: for each layout of [spec_programs text], every
    prefix of each of its inputs, a [bytes] subject cut at every byte and,
    with the layout's [bytes] fields as [bits] fields, at every bit. *)
val spec_parses : string -> (string * string) list

(** [telemetry_parses text]: every prefix of the telemetry frames in
    [text], at every byte, and at every bit under the layout for [bits]. *)
val telemetry_parses : string -> (string * string) list

(** Layouts and inputs written by hand, over every prefix of each input:
    runs of literals and pins, several lengths before what they size, ends
    beyond [int], starts after computed widths, and layouts of no field or
    of a rest alone. *)
val written_parses : (string * string) list

(** Layouts and inputs drawn from a fixed seed, over every prefix of each
    input. *)
val random_parses : (string * string) list

(** Parse forms where a program puts them: copied, given, in loops, in
    regions, nested, and with the reason kept as a value.  [main] gives an
    [int]. *)
val parse_form_programs : (string * string) list
