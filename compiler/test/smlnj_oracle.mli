(** Smlnj_oracle: the Basis compared with SML/NJ's, level 1.  The Basis's public
    bindings come from the front end; the classification pairs each with
    an adapted SML/NJ expression or excludes it with its reason; SML/NJ
    loads the shim (smlnj/shim.sml, the structure Primitive this module
    writes, smlnj/oracle.sml) and then the Basis as the compiler carries
    it, and runs a driver this module writes, which answers each case in
    a frame.  SML/NJ runs through Spawn, under a deadline and an output
    bound, and everything it writes is untrusted: the reader takes exactly
    one completed answer per case, in order, and shows any of its text
    only through [shown]. *)

(** {1 The Basis's public bindings} *)

(** A qualified binding visible outside the Basis ([List.nth]), with its
    type in SML syntax as the front end writes it. *)
type binding = { name : string; ty : string }

(** [public_bindings basis] is every value binding the declarations
    [basis] add to the compiler's initial environment, qualified by the
    structures that hold it, whatever pattern bound it, the hidden part of
    a [local] excluded, in order of name; constructors are values of
    their datatypes and not listed.  [Error] when [basis] does not
    elaborate. *)
val public_bindings : Ast.program -> (binding list, string) result

(** {1 The classification} *)

(** Why a binding is not compared. *)
type exclusion =
  | Added  (** SMLMicro adds it; SML has no counterpart *)
  | Differs  (** its meaning differs from SML's, the difference stated *)
  | Outside  (** its type lies outside the shared subset *)
  | Unspecified  (** a tie SML's Basis leaves unspecified *)
  | Smlnj_bug  (** SML/NJ's answer is wrong, the tracker item named *)

(** Which inputs a paired binding gets. *)
type inputs =
  | All
  | No_nan
      (** never a NaN: the binding reads the sign or the bits of a float *)
  | Small_ints
      (** ints of a few units only: an int is a count the call allocates *)
  | Crossed_counts
      (** chosen counts, refused ones among them, and every combination of
          the arguments: what a count does depends on the other argument *)

type verdict =
  | Pair of { expression : string; inputs : inputs }
      (** the adapted SML/NJ expression *)
  | Same of string
      (** the same binding as the one named, through a structure alias
          ([I32 = Int]), compared there *)
  | Excluded of exclusion * string  (** with the reason in words *)

type entry = { binding : string; verdict : verdict }

(** [read_classification text] is the entries of a classification file:
    one per line, [NAME VERDICT TEXT], VERDICT one of [pair],
    [pair_no_nan], [pair_small_ints], [pair_crossed_counts], [same], [added], [differs], [outside], [unspecified], [smlnj_bug], and blank
    lines and lines starting with [#] ignored.  [Error] lists each line
    that does not read, by number. *)
val read_classification : string -> (entry list, string list) result

(** [check basis entries] is each way [entries] fail to classify the
    Basis [basis] exactly: a binding without an entry, an entry naming no
    binding, a binding with two entries, a [same] entry whose binding
    is not that of the binding it names, and a [same] entry naming a
    binding that is neither paired nor excluded; empty when the classification
    is complete. *)
val check : Ast.program -> entry list -> string list

(** The Basis's public values, each with its type ([None] for an
    overloaded operator), and its constructors with theirs. *)
type typed = {
  values : (string * Types.t option) list;
  constructors : (string * Types.t) list;
}

val typed_bindings : Ast.program -> (typed, string) result

(** {1 Running SML/NJ} *)

(** Text SML/NJ wrote: shown only escaped, one line of printable ASCII. *)
type untrusted

val shown : untrusted -> string

(** An SML/NJ to run: the executable, never looked up in [PATH], the
    exact environment it runs in, and the wall-clock seconds one run of it
    may take before it is killed and reported [Timed_out]. *)
type installation = {
  program : string;
  environment : string list;
  seconds : float;
}

(** Why a run gives no verdict: each is a failure, never agreement. *)
type failure =
  | Cannot_start of string  (** the system's reason *)
  | Timed_out
  | Crashed of int  (** the signal that ended it *)
  | Output_past_bound
  | Exited of int * untrusted
      (** a status other than 0, with the end of its output *)
  | Below_floor of untrusted  (** the version it reported *)
  | No_version of untrusted  (** the start of its output *)
  | Missing_capability of string * untrusted
  | Not_loaded of string * untrusted
      (** the first file SML/NJ did not finish loading, with the end of
          the text outside the answers *)
  | Missing_answer of string * untrusted
      (** the case first left without a completed answer, with the end
          of the text outside the answers *)
  | Broken_answer of string * string
      (** the case, and what is wrong with the frame there *)
  | Extra_answer
  | Unmapped of string * untrusted
      (** the case, and the exception that no fault maps *)
  | No_cases  (** a comparison of no cases, which would show nothing *)

val describe_failure : failure -> string

(** An installation that passed [qualify]: the only kind a comparison
    runs on. *)
type qualified

(** [qualify installation] is [Ok] when the installation reports a
    release at or above the floor, 2026.3, and has each capability
    level 1 needs: [Int32], [Int64], [Word8], [Word32] and [Word64] of
    their widths, a default [int] of at least 32 bits, and [real] as
    binary64 with its bytes readable.  One bounded run, separate from the
    comparison. *)
val qualify : installation -> (qualified, failure) result

(** A case of a comparison: the binding applied, the SML text of the
    printer of its result (an expression of [Oracle]), and the SML text of
    its arguments, each applied in parentheses, as written, to the binding
    and to its pairing. *)
type case = { binding : string; printer : string; arguments : string list }

(** A case's outcome: the answers of the Basis and of SML/NJ. *)
type outcome = { case : case; basis : untrusted; smlnj : untrusted }

(** [same_answer a b]: the two answers are the same bytes. *)
val same_answer : untrusted -> untrusted -> bool

(** What a comparison loads: the texts of smlnj/shim.sml and
    smlnj/oracle.sml, and the Basis files (each path and text, as
    [Basis_text.files] holds them). *)
type sources = { shim : string; oracle : string; basis : (string * string) list }

(** [sources ~directory ~basis] reads the shim and the oracle from
    [directory]. *)
val sources : directory:string -> basis:(string * string) list -> sources

(** A part of a comparison's cases, compared by one run of SML/NJ: the
    [number]th, from 1, of [count]. *)
type part = { number : int; count : int; cases : case list }

(** The part as a report names it: its number, its size and the bindings
    of its first and last case. *)
val describe_part : part -> string

(** [compare_parts ~size ~at_once installation sources entries cases] is
    [cases], in order, in parts of [size] (the last may be shorter), each
    with its outcomes or the failure of its run.  Each part is one run of
    SML/NJ under the installation's deadline, at most [at_once] of them at
    the same time, and a part that fails stops no other.  A run loads the
    shim, SML/NJ's own value of every unqualified name [entries] classify
    shadowed so that only the Basis can define it, the Basis files, every
    pairing of [entries] checked against the type of its binding, and the
    part's cases, each answered on both sides.  A file that does not load
    fails the part as [Not_loaded], so none of SML/NJ's own structures
    answers for one of ours; no cases are one part, failed as [No_cases].
    Each case's binding must be paired in [entries]; [size] and [at_once]
    are at least 1. *)
val compare_parts :
  size:int ->
  at_once:int ->
  qualified ->
  sources ->
  entry list ->
  case list ->
  (part * (outcome list, failure) result) list

(** {1 Pieces the tests reach} *)

(** [primitive_structure ()] is the SML text of the structure Primitive,
    written from the one the compiler binds for the Basis: each named
    primitive as its value, and each substructure with the datatypes and
    types the compiler makes in it; build functions are left out. *)
val primitive_structure : unit -> string

(** [sml_string text] is [text] as an SML string literal. *)
val sml_string : string -> string

(** [frame_structure] is the SML text of the structure Frame, which
    writes one answer in the frame [read_answers] reads. *)
val frame_structure : string

(** [frame label status answer] is the answer as Frame.write writes it:
    what smlnj_stub writes in SML/NJ's place. *)
val frame : string -> string -> string -> string

(** [find_from text pattern from] is the first position at or after
    [from] where [pattern] occurs in [text]. *)
val find_from : string -> string -> int -> int option

(** An answer a run must hold: the mark that a file loaded, or a case's
    answer under its label. *)
type expected = Load_mark of string | Case_answer of string

(** [read_answers ~expected output] is the answers in [output] of the
    cases in [expected], in order, as (label, answer), once [output]
    holds exactly one completed answer for each of [expected] and nothing
    after; every other text is ignored.  A missing load mark is
    [Not_loaded], a missing case answer [Missing_answer]. *)
val read_answers :
  expected:expected list ->
  string ->
  ((string * untrusted) list, failure) result
