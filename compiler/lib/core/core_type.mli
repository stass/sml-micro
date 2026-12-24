(** Core_type: the types of the core IR.  A value of
    the IR is a leaf, and its type is a leaf type: tuples, records and
    [unit] are sequences of leaves, never a leaf type, and no type
    variable is representable.  A ref, an array and a vector are leaves,
    each one reference to an object, and carry the leaves of the value
    they hold: a ref's contents, an array's or a vector's element.  A
    function type is a leaf too, one reference to a closure, and carries
    the leaves of its argument and of its result. *)

(** A datatype instance: one datatype at one sequence of argument leaves,
    declared once in the program (Core_ir.datatype_declaration).  Its
    identity is its own; its name is kept for listings. *)
type datatype

(** A source of datatype instances whose identities differ. *)
type supply

val supply : unit -> supply

(** [datatype supply name span ~enumeration] is a new instance named
    [name] in listings, of the datatype declared at [span]; [enumeration]
    says that every constructor of the datatype takes no argument, so a
    value of it holds no reference ([borrows]). *)
val datatype : supply -> string -> Span.t -> enumeration:bool -> datatype

(** [same_datatype a b]: [a] and [b] are one instance, made by one call of
    [datatype].  Two instances from different supplies can share a
    number, so identity is never the number. *)
val same_datatype : datatype -> datatype -> bool

(** Orders instances by number. *)
val compare_datatype : datatype -> datatype -> int

val datatype_span : datatype -> Span.t

(** The instance's source name alone, which other instances may share. *)
val datatype_name : datatype -> string

(** The instance's name in listings: its source name and its number. *)
val datatype_text : datatype -> string

(** A [local] mark on a parameter or result position, or its absence. *)
type mark = Types.mark = Local | Plain

(** The marks of a function's positions: one for each parameter leaf and
    one for each result leaf, in order. *)
type marks = { parameter_marks : mark list; result_marks : mark list }

type leaf =
  | Integer of Types.integer
  | Float of Types.float_format  (** [f32] or [real], held as its pattern *)
  | Bool
  | Char
  | Datatype of datatype
  | Ref of leaf list  (** a [ref] holding a value of these leaves *)
  | Array of leaf list  (** an [array] of elements of these leaves *)
  | Vector of leaf list  (** a [vector] of elements of these leaves *)
  | Owner
      (** the first leaf of a [bytes] or [bits] value, a view: one
          reference to the object its bits lie in, a byte or bit string
          or a loan descriptor.  The view's other two leaves are [int]s,
          its bit offset in that object and its bit length. *)
  | Writer
      (** a writer: the number its opening took, which names it only to the
          process that has it open.  It is no reference, and it borrows: it
          is lent for the length of one call. *)
  | Function of function_type
      (** a function value, one reference to a closure *)

(** A function type: a call through it passes a region where
    [passes_region], and the leaves [parameters], and gives the leaves
    [results], with a mark on each.  The region is no leaf: a function
    takes at most one, and a call names it apart from its arguments.  Made
    only by [function_type], so a leaf that does not borrow is always
    [Plain] and two function types are equal exactly when they agree on
    the region and their marks are equal at every leaf that borrows. *)
and function_type = private {
  passes_region : bool;
  parameters : leaf list;
  results : leaf list;
  marks : marks;
}

(** [borrows leaf]: a value of [leaf] can hold a reference or a writer,
    so the locality rules follow it: every leaf but a scalar and a
    datatype whose constructors take no argument.  The type checker
    compares marks at no fewer positions, so two function types it found
    equal are equal here. *)
val borrows : leaf -> bool

(** [function_type ~passes_region ~parameters ~results]: the function
    type of these marked leaves, passing a region where [passes_region], a
    mark on a leaf that does not borrow dropped. *)
val function_type :
  passes_region:bool ->
  parameters:(leaf * mark) list ->
  results:(leaf * mark) list ->
  function_type

(** [unmarked_function ~parameters ~results]: the function type with no
    position marked, passing no region. *)
val unmarked_function :
  parameters:leaf list -> results:leaf list -> function_type

(** [unmarked ~parameters ~results]: [Plain] for each element of the two
    lists. *)
val unmarked : parameters:'a list -> results:'b list -> marks

val equal : leaf -> leaf -> bool

(** [hash leaf]: equal leaves ([equal]) hash alike. *)
val hash : leaf -> int

(** A total order on leaf types that agrees with [equal]. *)
val compare : leaf -> leaf -> int

(** The leaf type in listings: [u8], [bool], [char], a datatype's
    text, [real array], [(real * u8) vector], [unit ref],
    [(int -> bool)], [((region * int) -> bool)]. *)
val text : leaf -> string
