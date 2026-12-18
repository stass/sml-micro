(** Core_type: the types of the core IR (design 8, "Core IR").  A value of
    the IR is a leaf, and its type is a leaf type: tuples, records and
    [unit] are sequences of leaves, never a leaf type, and no type
    variable is representable.  Function and object types join
    with the features that bring them. *)

(** A datatype instance: one datatype at one sequence of argument leaves,
    declared once in the program (Core_ir.datatype_declaration).  Its
    identity is its own; its name is kept for listings. *)
type datatype

(** A source of datatype instances whose identities differ. *)
type supply

val supply : unit -> supply

(** [datatype supply name span] is a new instance named [name] in
    listings, of the datatype declared at [span]. *)
val datatype : supply -> string -> Span.t -> datatype

(** [same_datatype a b]: [a] and [b] are one instance, made by one call of
    [datatype].  Two instances from different supplies can share a
    number, so identity is never the number. *)
val same_datatype : datatype -> datatype -> bool

(** Orders instances by number. *)
val compare_datatype : datatype -> datatype -> int

val datatype_span : datatype -> Span.t

(** The instance's name in listings: its source name and its number. *)
val datatype_text : datatype -> string

type leaf =
  | Integer of Types.integer
  | Float of Types.float_format  (** [f32] or [real], held as its pattern *)
  | Bool
  | Char
  | Datatype of datatype

val equal : leaf -> leaf -> bool

(** A total order on leaf types that agrees with [equal]. *)
val compare : leaf -> leaf -> int

(** The leaf type in listings: [u8], [bool], [char], a datatype's text. *)
val text : leaf -> string
