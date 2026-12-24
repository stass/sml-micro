(** Random declarations of kinds of device (Kind), for the fuzz target of the
    reader and the writer and for the samples whose C is compiled. *)

(** A structure within the format's bounds but for [fits], its identifications
    empty. *)
val structure_gen : Kind.structure QCheck2.Gen.t

(** The text of a structure in a random order, with comments. *)
val structure_text : Kind.structure -> string QCheck2.Gen.t

(** A structure and two such texts of it. *)
val declared_gen : (Kind.structure * string * string) QCheck2.Gen.t

(** Whether an operation's words fit the registers of a call. *)
val fits : Kind.operation -> bool
