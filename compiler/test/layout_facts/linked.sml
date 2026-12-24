(* Datatypes that reach themselves through a ref (step 3): the
   spec/layout cases linked, linked_exempt and unlinked. *)

datatype node = End | Node of u32 * node ref
datatype disk = Disk of u32 * disk option ref
datatype page = Page of u32 * entry ref
and entry = Entry of page ref
datatype item = Item of u32 * (item * u32) option ref
datatype 'a cell = Cell of 'a * 'a cell ref
datatype chain = Stop | Next of chain ref
datatype step = Halt | Skip | Jump of step ref
datatype grid = Blank | Grid of u32 * grid array
datatype table = Table of u32 * table array ref
datatype gauge = Off | Gauge of u32 * chain ref

(* One payload word of one instance and two of another. *)
datatype 'a side = Left of 'a | Right of 'a side ref

(* A cycle of a direct step and one through a ref, one through no ref, and
   two nullary constructors. *)
datatype link = Link of hop * u32
and hop = Hop of u32 * link ref
datatype 'a entry = Entry of 'a * u32 option ref
datatype tree = Leaf | Tree of tree entry
datatype stage = Idle | Done | Stage of u32 * stage ref

fun any () = any ()
fun u1 (x : node) = 1
fun u2 (x : disk) = 1
fun u3 (x : page) = 1
fun u4 (x : item) = 1
fun u5 (x : u32 cell) = 1
fun u6 (x : unit cell) = 1
fun u7 (x : step) = 1
fun u8 (x : grid) = 1
fun u9 (x : table) = 1
fun u10 (x : gauge) = 1
fun u11 (x : u32 ref side) = 1
fun u12 (x : (u32 ref * u32) side) = 1
fun u13 (x : link) = 1
fun u14 (x : tree entry) = 1
fun u15 (x : stage) = 1
fun main () =
  u1 (any ()) + u2 (any ()) + u3 (any ()) + u4 (any ()) + u5 (any ())
  + u6 (any ()) + u7 (any ()) + u8 (any ()) + u9 (any ()) + u10 (any ())
  + u11 (any ()) + u12 (any ()) + u13 (any ()) + u14 (any ()) + u15 (any ())
