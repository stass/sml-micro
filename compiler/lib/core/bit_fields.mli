(** Bit_fields: the parts every walk of a bit pattern's fields is made of,
    whether the walk makes them code of a rule (Bit_rule) or of a parse
    form (Bit_parse): the sizes read from the input, the places that follow
    from them, the values cut out of a window, and the views.

    A walk takes the fields in field order, in continuation-passing style.
    Each function that can fail goes on with its last function argument
    where its checks pass, and gives the failure of its [cx] where one does
    not (Bit_code.check).  The walk decides which check comes when, and
    loads a window only where every bit of it is present. *)

module Core_map : Map.S with type key = Core_name.var
module Source_map : Map.S with type key = Value_var.t

(** A field's width in bits: known before the program runs, an [i64]
    computed at run time, or the rest of the subject. *)
type width = Static_width of int | Computed_width of Core_ir.operand | Rest

(** A pattern as its walk reads it: the walk takes the fields from [first],
    which starts at the constant position [start], on; [known] holds the
    values that sizes read of the fields before it; [windows] divide the
    fields that have a value; [length64] is the subject's length as an
    [i64], where some place is computed at run time. *)
type subject = private {
  pattern : Core_ir.bit_pattern;
  fields : Bit_code.field array;
  first : int;
  start : int;
  known : Core_ir.operand Source_map.t;
  windows : Bit_windows.t list;
  length64 : Core_ir.operand option;
}

(** A view to make once every field is present. *)
type view

(** What the fields taken so far gave: [bound], the value of each variable
    the core program's patterns bind; [values], those of this pattern's
    integer fields by the source's binder, as its sizes read them; [sizes],
    the value of each operation that a size computed so far is or holds, so
    that two sizes of one pattern compute it once; and the views to make,
    the last first. *)
type walk = {
  bound : Core_ir.operand Core_map.t;
  values : Core_ir.operand Source_map.t;
  sizes : (Bit_pattern.size * Core_ir.operand) list;
  views : view list;
}

(** [subject_of cx builder ~late p]: [p] to be walked from its first field,
    or, where [late], from the first after its static ones. *)
val subject_of : _ Bit_code.cx -> Bit_code.builder -> late:bool -> Core_ir.bit_pattern -> subject

val size_names : Bit_pattern.field -> Value_var.t list

(** [read_by_size layout var]: the size of some field reads [var]. *)
val read_by_size : Bit_pattern.t -> Value_var.t -> bool

(** [computed_width cx subject walk j k builder]: the size check of field
    [j], whose size is not static, then [k] with the walk that holds what
    it computed and the field's width in bits. *)
val computed_width :
  'r Bit_code.cx ->
  subject ->
  walk ->
  int ->
  (walk -> Core_ir.operand -> Bit_code.builder -> 'r) ->
  Bit_code.builder ->
  'r

(** [after cx builder subject place width]: the place [width] bits after
    [place]. *)
val after : _ Bit_code.cx -> Bit_code.builder -> subject -> Bit_code.place -> width -> Bit_code.place

(** [aligned cx subject place k builder]: [k] where [place] is a whole
    number of bytes from the subject's start. *)
val aligned :
  'r Bit_code.cx ->
  subject ->
  Bit_code.place ->
  (Bit_code.builder -> 'r) ->
  Bit_code.builder ->
  'r

(** [load cx subject builder window start]: [window] loaded, in one step,
    from [start]. *)
val load :
  _ Bit_code.cx -> subject -> Bit_code.builder -> Bit_windows.t -> Bit_code.place -> Bit_code.loaded

(** [bind cx subject builder loaded ~distance j walk]: [walk] with the value
    of field [j], a binder [distance] bits from the start of [loaded]. *)
val bind :
  _ Bit_code.cx -> subject -> Bit_code.builder -> Bit_code.loaded -> distance:int -> int -> walk -> walk

(** [viewed subject j place width walk]: [walk] with the view field [j]
    binds, if it binds one, at [place] and of [width]. *)
val viewed : subject -> int -> Bit_code.place -> width -> walk -> walk

(** [with_views cx builder subject walk]: what [walk] bound, its views made;
    every field is present. *)
val with_views :
  _ Bit_code.cx -> Bit_code.builder -> subject -> walk -> Core_ir.operand Core_map.t

(** [run_after subject j members]: of a window's [members], those that
    follow field [j] with no other field between them and hold a literal or
    a pin, and the members after them. *)
val run_after : subject -> int -> (int * int) list -> (int * int) list * (int * int) list

(** [read_by body patterns]: the variables [patterns] bind that [body]
    reads, in field order, a view's offset before its length. *)
val read_by : Core_ir.block -> Core_ir.bit_pattern list -> Core_name.var list

(** [value_of bound var] is the value a walk bound to [var]. *)
val value_of : Core_ir.operand Core_map.t -> Core_name.var -> Core_ir.operand
