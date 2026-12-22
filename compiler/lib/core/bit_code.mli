(** Bit_code: the code that reads a bit pattern's fields: window loads,
    fields cut out of a loaded window, and the comparison of a run of
    literal and pin fields.

    Each function appends its bindings to a block being built and gives
    the operand it computed.  A place or a window is computed only where
    the bits it reads are present, so its [int] arithmetic never faults. *)

(** A block being built. *)
type builder

(** [block build] is the block of the bindings [build] appends, resulting
    in what it gives. *)
val block : (builder -> Core_ir.operand list) -> Core_ir.block

val append : builder -> Core_ir.binding list -> unit

(** [map_bindings builder f]: each binding appended so far replaced by
    [f] of it. *)
val map_bindings : builder -> (Core_ir.binding -> Core_ir.binding) -> unit

(** What a block results in where a check fails: the types of its leaves,
    and the operands it gives there. *)
type failure = { leaves : Core_type.leaf list; failed : Core_ir.operand list }

(** [names] gives the new variables; [failure] is that of the block being
    built, none for one that makes no check. *)
type cx = { names : Core_name.supply; failure : failure option }

(** [check cx builder span condition k] is [k builder'], in a block of its
    own, where [condition] holds, and the failure where it does not, so
    nothing after a failed check runs. *)
val check :
  cx ->
  builder ->
  Span.t ->
  Core_ir.operand ->
  (builder -> Core_ir.operand list) ->
  Core_ir.operand list

(** {2 Computations} *)

val integer_constant : Types.integer -> Exact.t -> Core_ir.operand
val int_constant : Types.integer -> int -> Core_ir.operand

val arithmetic :
  cx -> builder -> Span.t -> Types.integer -> Infix.arithmetic -> Core_ir.operand ->
  Core_ir.operand -> Core_ir.operand

val ordering :
  cx -> builder -> Span.t -> Types.integer -> Infix.ordering -> Core_ir.operand ->
  Core_ir.operand -> Core_ir.operand

val equality :
  cx -> builder -> Span.t -> Types.integer -> Infix.equality -> Core_ir.operand ->
  Core_ir.operand -> Core_ir.operand

val bitwise :
  cx -> builder -> Span.t -> Types.integer -> Core_ir.integer_operation -> Core_ir.operand ->
  Core_ir.operand -> Core_ir.operand

(** [low_bits cx builder span ~from ~into operand]: [operand], of type
    [from], as an [into]: its low bits. *)
val low_bits :
  cx -> builder -> Span.t -> from:Types.integer -> into:Types.integer -> Core_ir.operand ->
  Core_ir.operand

(** [power_of_two n] and [low_ones n]: 2 to the [n], and the value whose
    low [n] bits are set. *)
val power_of_two : int -> Exact.t

val low_ones : int -> Exact.t

(** {2 Places and windows} *)

(** Where a field starts in its subject: [delta] bits after [anchor], an
    [i64] computed at run time from a width known only then, or after the
    subject's start where there is none. *)
type place = { anchor : Core_ir.operand option; delta : int }

(** [position cx builder span place]: [place] as an [i64]. *)
val position : cx -> builder -> Span.t -> place -> Core_ir.operand

(** [int_position cx builder span place]: [place] as an [int]. *)
val int_position : cx -> builder -> Span.t -> place -> Core_ir.operand

(** [owner_offset cx builder span ~offset place]: the bit offset of
    [place] in the owner of a subject that starts at [offset], an [int]:
    one checked addition, none at the subject's start. *)
val owner_offset :
  cx -> builder -> Span.t -> offset:Core_ir.operand -> place -> Core_ir.operand

(** [rest_length cx builder span ~length place]: how many bits of a
    subject [length] bits long, an [int], lie from [place] on, where
    [place] lies in it. *)
val rest_length :
  cx -> builder -> Span.t -> length:Core_ir.operand -> place -> Core_ir.operand

(** A window's value, the type it is loaded at and its width in bits. *)
type loaded = { value : Core_ir.operand; at : Types.integer; window_width : int }

(** [load_window cx builder span ~owner ~offset ~width start]: the window
    of [width] bits at [start] of the subject at [offset] in [owner]. *)
val load_window :
  cx -> builder -> Span.t -> owner:Core_ir.operand -> offset:Core_ir.operand -> width:int ->
  place -> loaded

(** {2 Fields} *)

(** A field as typing left it and as the core program names it. *)
type field = { written : Bit_pattern.field; named : Core_ir.bit_field }

(** [integer_format span field]: the signedness, width and byte order of
    an integer field. *)
val integer_format : Span.t -> field -> bool * int * Ast.endian

(** Whether a field holds a literal or a pin. *)
val is_content : field -> bool

(** [cut_field cx builder span loaded ~distance ~width ~signed ~endian]:
    the field of [width] bits at [distance] bits from the start of
    [loaded], as the integer it binds. *)
val cut_field :
  cx -> builder -> Span.t -> loaded -> distance:int -> width:int -> signed:bool ->
  endian:Ast.endian -> Core_ir.operand

(** [literal_value field]: the value a literal field must hold. *)
val literal_value : field -> Exact.t

(** {2 Runs} *)

(** Adjacent literal and pin fields of one window, at least one, each with
    its distance in bits from the window's start, in field order. *)
type run = (field * int) list

(** [compare_run cx builder loaded run k]: [k equal builder'] with whether
    [loaded] holds what the fields of [run] require: one comparison of the
    run's bits with the bits its literals and pins make, after a [check]
    that each pin fits its field, so that a pin outside its field's range
    matches nothing. *)
val compare_run :
  cx ->
  builder ->
  loaded ->
  run ->
  (Core_ir.operand -> builder -> Core_ir.operand list) ->
  Core_ir.operand list

(** [run_bits cx builder loaded run]: the bits [loaded] holds of [run], at
    the bottom of a value of the window's type. *)
val run_bits : cx -> builder -> loaded -> run -> Core_ir.operand

(** [literal_run run]: what [run_bits] is where every field of [run], a
    literal, holds its value. *)
val literal_run : run -> Exact.t
