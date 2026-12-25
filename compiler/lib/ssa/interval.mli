(** Interval: the integers a value can be, as its least and its greatest.

    The one place that knows what an integer operation can give from what
    its operands can be.  Its bounds are exact numbers, so no bound wraps:
    whether a result fits a type is asked of the exact result.  Every
    function is sound, never exact: the interval given holds every value
    the operation gives, and may hold more.  Pure. *)

type t = private { least : Exact.t; greatest : Exact.t }

(** The integer [n] alone. *)
val point : Exact.t -> t

(** Every value of a type of this form. *)
val of_form : Types.integer_form -> t

(** [0] to [2^bits - 1]. *)
val of_bits : int -> t

(** Whether every value of the first is one of the second. *)
val within : t -> t -> bool

val holds_zero : t -> bool

(** Whether no integer of the interval is below 0. *)
val never_negative : t -> bool

(** The values of both, where there are any. *)
val meet : t -> t -> t option

(** The values of the interval that are not negative, or [0] alone. *)
val not_negative : t -> t

(** The least interval that holds both. *)
val join : t -> t -> t

(** The exact results of an operation, before the width of any type, on
    each pair of operands for which it has one (a divisor of 0 has none);
    [None] where no bound is known. *)
val arithmetic : Infix.arithmetic -> t -> t -> t option

(** As [arithmetic], for an operation on the two's-complement patterns of
    a type of this form.  A left shift's results are those before bits are
    lost. *)
val bitwise : Core_ir.integer_operation -> Types.integer_form -> t -> t -> t option

(** What a comparison gives, where it gives the same for every pair. *)
val decided : Infix.operation -> t -> t -> bool option

(** [refined operation holds left right]: what the operands can still be
    where the comparison gave [holds]; [None] where it cannot have. *)
val refined : Infix.operation -> bool -> t -> t -> (t * t) option
