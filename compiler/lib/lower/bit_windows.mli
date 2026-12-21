(** Bit_windows: the windows a bit pattern's integer fields are read
    through.

    A field has a value when it is an integer field whose term is a
    literal, a pin or a binder that is read.  A window is a run of at most
    [Isa.window_bits_max] consecutive bits of the subject that begins with
    the first bit of such a field and ends with the last bit of one, every
    field inside it of a width known before the match runs, so each lies
    at a constant distance from the window's start.  A field inside a
    window that has no value is spanned and gets no load of its own.

    [divide] takes the fields in order and extends the window it is
    forming to each next field with a value while the window stays within
    the largest width, which gives as few windows as any division of the
    fields with a value into such runs, since a part of a window is one
    too.  It is a function of the pattern and [has_value] alone. *)

(** A window: each field it holds that has a value, by its index in the
    pattern, with its distance in bits from the window's start, in field
    order; and the window's width in bits.  The first field's distance is
    0. *)
type t = private { fields : (int * int) list; width : int }

val divide : Typed_tree.bit_pattern -> has_value:(int -> bool) -> t list

(** The index of the window's last field. *)
val last : t -> int
