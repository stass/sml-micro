(** Merging: the classes of a program's functions whose keys are equal, and
    the function kept for each.

    Functions are numbered by their place in the program, from 0.  A key
    names each callee of its function by [callee]: the function itself as
    [Self], a callee in the same cycle of calls as [Member] of its own
    number, so two equal groups of mutually recursive functions stay two,
    and any other callee as [Class] of the class it was put in, which is
    decided first: functions are keyed callees first.  Each key is looked
    up once in a table of the keys seen, so equality is decided by one
    lookup for each function.  The classes do not depend on whether the
    caller then emits one function of each or every function. *)

(** How a key names a callee of its function. *)
type callee = Self | Member of int | Class of int

(** [kept ~count ~callees ~key] is, for each function from 0 to
    [count - 1], the lowest number of a function in its class: itself when
    it is kept.  [callees f] is every function [f] calls by name, each
    below [count]; [key f name] is [f]'s key, naming each callee [c] of
    [f] as [name c].  A callee outside the program stops as an internal
    error. *)
val kept :
  count:int -> callees:(int -> int list) -> key:(int -> (int -> callee) -> string) -> int array
