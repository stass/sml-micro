(* Corpus: SMLMicro programs of the core language as a programmer writes
   them, the inputs of the round-trip test and the seeds of the parser's
   fuzz target.  They use every construct of the grammar at least once;
   they need not type-check.

   Entry point: [programs].  Callers: test_syntax, fuzz_syntax. *)

let counter =
  {|(* The counter of design 4, without its structure. *)
type t = u32 ref
fun create () = ref 0w0
fun record c n = c := U32.addWrap (!c, n)
fun value c = !c
|}

let lists =
  {|fun map f [] = []
  | map f (x :: xs) = f x :: map f xs

fun foldl f acc nil = acc
  | foldl f acc (x :: xs) = foldl f (f (x, acc)) xs

val 'a rec length : 'a list -> int =
  fn [] => 0 | _ :: rest => 1 + length rest

fun ('a, 'b) zip (x :: xs, y :: ys) : ('a * 'b) list = (x, y) :: zip (xs, ys)
  | zip _ = []
and unzip pairs = (map #1 pairs, map #2 pairs)
|}

let datatypes =
  {|datatype 'a tree = Leaf | Node of 'a tree * 'a * 'a tree
datatype msg = FrameReady | Stop
and status = Accepted | Dropped | Invalid
datatype ('ok, 'err) outcome = Done of 'ok | Failed of 'err
withtype point = {x : i16, y : i16}
type report = {flags : u8, t : i16, peak : u32}

fun depth Leaf = 0
  | depth (Node (l, _, r)) =
      let val dl = depth l and dr = depth r
      in if dl > dr then dl + 1 else dr + 1 end
|}

let expressions =
  {|val x = 1 + 2 * 3 - ~4 div 5 mod 6
val s = "line\n\ttab \"quoted\" \\ \^A \065 \u00e9 caf\195\169 \
        \continued" ^ "x"
val c = #"a"
val w = 0w255 + 0wxFF
val h = ~0x7FFFFFFF
val r = (1.5, ~2.0, 6.02E23, 1E~9)
val b = a andalso b orelse not c andalso d
val k = (print "a"; print "b"; ())
val u = {a = 1, b = "two", 1 = 3}
val p = #flags report
val q = f o g o h
val z = x before y
val e = if a < b then a else if a = b then 0 else b : int
val loop = while !i < 10 do i := !i + 1
val m = case c of SOME (x as {a, b = _, ...}) => a
          | SOME _ => 0
          | NONE => case d of [] => 1 | [_] => 2 | _ => 3
val l = List.map (fn x => x * x) [1, 2, 3] @ []
val v = vector [1, 2, 3]
val op ++ = fn (a, b) => a @ b
val n = op + (1, 2)
|}

let declarations =
  {|local
  val hidden = 1
  fun helper x = x + hidden
in
  val visible = helper 2;
  val (a, b) : int * int = (visible, hidden)
end;
fun filter (sample : u16, previous : u16) : u16 =
  U16.fromAverage4 (sample, previous, previous, previous)
fun main ((), self) =
  let
    val rx = Board.sensorRx
    val _ = Rx.notify (rx, self, FrameReady)
  in
    log "start";
    loop (self, rx, Routes.samples, Counter.create ())
  end
val {x = px, y : i16 as py} = point
val f : (int -> int) -> int list -> {a : int, b : 'a} = g
|}

let annotations =
  {|(* Character literals, and effect annotations before a `fun`. *)
@noheap @nosuspend
fun isSeparator c = c = #" " orelse c = #"\t" orelse c = #"\044"

@noalloc fun digits (c :: cs) =
      if Char.isDigit c then Char.ord c - Char.ord #"0" :: digits cs else []
  | digits [] = []
and count xs = List.length (xs @ys)
|}

let structures =
  {|(* Structures, qualified names and `open`. *)
structure Queue = struct
  datatype 'a t = Queue of 'a list * 'a list
  val empty = Queue ([], []);
  structure Inner = struct val depth = 1 end
end
and Alias = List
structure Q = Queue
open Queue Q.Inner
val q : int Queue.t = Q.empty
val n = let open Q in Inner.depth end
|}

let errors =
  {|(* `val*` among the declarations of a `let`, and `val*?`, which is
   `val` before the identifier `*?`. *)
fun pair (a, b) =
  let
    val* x = a
    val y = x + 1
    val* (z, _) = Result.fromOption 0 b
  in
    Ok (y, z)
  end
val r = let val* v = pair (Ok 1, SOME (2, 3)) in Ok v end
val s = let val*? = Err 1 in Ok 0 end
|}

let signatures =
  {|(* Signatures: named and written in place, each form of specification,
   and both ascriptions, of a structure and of an alias. *)
signature COUNTER =
sig
  type t
  val create : unit -> t
  val record : t -> u32 -> unit; val value : t -> u32
end
and EMPTY = sig end
structure Counter :> COUNTER =
struct
  type t = u32 ref
  fun create () = ref 0w0
  fun record c n = c := U32.addWrap (!c, n)
  fun value c = !c
end
structure Pairs :> sig type ('a, 'b) p = 'a * 'b and u = int
  val swap : ('a, 'b) p -> ('b, 'a) p and k : u end = struct end
structure E :> EMPTY = Pairs
signature ERROR = sig datatype error = Short | Bad of int * string
  and 'a answer = Done of 'a | Failed of error end
signature CODEC =
sig
  include ERROR
  include COUNTER EMPTY
  structure Inner : sig structure Deep : ERROR eqtype id end
    and Plain : EMPTY
  include sig val decode : int -> int answer end
end
structure Codec : CODEC =
struct
  structure Inner = struct structure Deep :> ERROR = Errors type id = int end
  structure Plain : EMPTY = struct end
  open Errors Counter
  fun decode n = if n < 0 then Failed (Bad (n, "low")) else Done n
end
fun shown e = case e of Codec.Inner.Deep.Short => 0
  | Codec.Inner.Deep.Bad (n, _) => n
structure Reader :> sig datatype error = datatype Codec.Inner.Deep.error
  datatype choice = datatype option end =
struct
  datatype error = datatype Codec.Inner.Deep.error
  datatype choice = datatype option
end
|}

(* Bit syntax: patterns with binders, pins, literals, sizes and a
   remainder, and builders with expression terms and padding. *)
let bit_syntax =
  {|
fun frame b = case b of
    <<0xA7:u8, version:u3, flags:u5, len:u16, t:i16le,
      payload:bytes(len max 512), rest:bytes>> => payload
  | <<^magic:u8, n:u8, _:pad(4), x:bits((n * 8) div 2 + 1 mod 3), r:bits>> => r
  | <<>> => b
val out = <<(n + 1):u8, 0:u4, _:pad(4), p:bytes, ~1:i8, ("ab"):bytes(2)>>
|}

let programs =
  [ counter; lists; datatypes; expressions; declarations; annotations;
    structures; errors; signatures; bit_syntax ]
