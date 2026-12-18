(* Recursive datatypes, null constructors and nullable references (steps
   1, 5 and 6): the spec/layout cases end_next, u32_list, tree,
   recursive_option, presence, option_of_self, tagged_wrapper,
   wrapped_pair, mutual_recursion, option_in_cycle and zero_slot_payload,
   a reference stood for by [obj] as in boxed.sml. *)

datatype obj = Obj of u32 * u32 * u32 * u32
datatype c = End | Next of c
datatype tree = Leaf | Node of tree * u32 * tree
datatype node = NodeOf of u32 * node option
datatype presence = Absent | Present of node
datatype 'a maybe = MAbsent | MPresent of 'a
datatype mnode = MNode of u32 * mnode maybe
datatype tnode = TNode of u32 * tpresence
and tpresence = TAbsent | TPresent of tnode
datatype s = A | B of s option
datatype 'a tagged = Tagged of 'a option * u32
datatype item = Item of u32 * item tagged
datatype 'a w = W of 'a * u32 * u32
datatype t = T of (t w * u32) option
datatype a = Stop | Go of u32 * b
and b = Back of a
datatype queue = Queue of u32 * (queue * u32) option
datatype chunk = Chunk of (chunk * obj) option
datatype z = Z
datatype held = HEmpty of z | HPresent of obj
datatype heldR = PresentR of obj | EmptyR of z

fun any () = any ()
fun u1 (x : c) = 1
fun u2 (x : u32 list option) = 1
fun u3 (x : tree) = 1
fun u4 (x : presence) = 1
fun u5 (x : mnode) = 1
fun u6 (x : tnode) = 1
fun u7 (x : s option) = 1
fun u8 (x : item) = 1
fun u9 (x : t) = 1
fun u10 (x : a) = 1
fun u11 (x : queue) = 1
fun u12 (x : chunk) = 1
fun u13 (x : held) = 1
fun u14 (x : heldR) = 1

fun main () =
  u1 (any ()) + u2 (any ()) + u3 (any ()) + u4 (any ()) + u5 (any ())
  + u6 (any ()) + u7 (any ()) + u8 (any ()) + u9 (any ()) + u10 (any ())
  + u11 (any ()) + u12 (any ()) + u13 (any ()) + u14 (any ())
