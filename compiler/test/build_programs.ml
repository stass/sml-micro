(* Build_programs: programs that build byte and bit strings, for the
   differential test.  Each program's [main] gives an
   [int] digest of the bits it built (Bit_programs.digests) or faults, so
   a field at another place, of another value or in another byte order, a
   check left out and a fault of another operand all show. *)

(* What the evaluator gives of a program, which the program's writer
   states too: a value, or a fault. *)
type outcome = Value | Fault

type program = { name : string; text : string; outcome : outcome }

let program ?(outcome = Value) name body = { name; text = Bit_programs.digests ^ body; outcome }

let written_programs =
  [
    program "a build of one field in the heap"
      "fun f (x : u8) = Bytes.buildHeap <<x:u8>>\nfun main () = digest_bytes (f 0wxA5, 7)\n";
    program "a build of no field" "fun main () = digest_bytes (Bytes.buildHeap <<>>, 7)\n";
    program "a build of literals"
      "fun main () = digest_bytes (Bytes.buildHeap <<0xCAFE:u16le, ~3:i5, 5:u3, \
       ~2:i64, 0wxFFFFFFFFFFFFFFFF:u64le>>, 7)\n";
    program "a build of more constant fields than a frame has slots"
      (Printf.sprintf "fun f (x : u8) = Bytes.buildHeap <<x:u8, %s>>\nfun main () = digest_bytes (f 0w9, 7)\n"
         (String.concat ", " (List.init 300 (fun i -> Printf.sprintf "%d:u8" (i mod 3)))));
    program "little-endian fields of every whole width"
      "fun f (a : u16, b : u32, c : int, d : u64, e : i64) = Bytes.buildHeap <<a:u16le, b:u24le, \
       c:i32le, d:u40le, d:u48le, d:u56le, e:i64le>>\n\
       fun main () = digest_bytes (f (0wx1234, 0wxABCDEF, ~2, 0wx12345678, ~77), 7)\n";
    program "the operands of a build in order"
      "fun f (trace : int ref, x : u8, n : int) = (trace := !trace * 10 + n; x)\n\
       fun main () =\n\
      \  let val t = ref 0\n\
      \      val b = Bytes.buildHeap <<(f (t, 0w1, 1)):u4, (f (t, 0w2, 2)):u4, (f (t, 0w3, 3)):u8>>\n\
      \  in digest_bytes (b, !t) end\n";
    program "a build kept from a region it does not lie in"
      "fun f (x : u16) = region r limit 64 in\n\
      \  let val c = ref x at r in Bytes.buildHeap <<(!c):u16, x:u16le>> end end\n\
       fun main () = digest_bytes (f 0w515, 7)\n";
    program "a build in a region, read there"
      "fun f (x : u16, y : i16) = region r limit 64 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<x:u13, y:i11>>), 7) end\n\
       fun main () = f (0w4095, ~1024)\n";
    program "a bits value of a length that is no whole byte"
      "fun f (x : u16, y : i8) = region r limit 64 in\n\
      \  digest_bits (Bits.buildIn (r, <<x:u13, y:i6, 1:u1>>), 7) end\n\
       fun main () = f (0w4095, ~32)\n";
    program "two values built and a cons between them"
      "fun f (x : u8, l : bytes list) = Bytes.buildHeap <<x:u8, x:u8>> :: l\n\
       fun sum (l : bytes list, h : int) = case l of [] => h | b :: r => sum (r, digest_bytes (b, h))\n\
       fun main () = sum (f (0w3, f (0w4, [])), 7)\n";
    program "a build in a loop whose values stay live"
      "fun go (n : int, l : bytes list) = if n = 0 then l\n\
      \  else go (n - 1, Bytes.buildHeap <<n:i32le, (n * n):i24, 1:u8>> :: l)\n\
       fun sum (l : bytes list, h : int) = case l of [] => h | b :: r => sum (r, digest_bytes (b, h))\n\
       fun main () = sum (go (20, []), 7)\n";
    program "a build inside a while loop"
      "fun f (n : int) = let val i = ref 0 val h = ref 7 in\n\
      \  while !i < n do (h := digest_bytes (Bytes.buildHeap <<(!i):i24, (!h):i32>>, !h); i := !i + 1);\n\
      \  !h end\n\
       fun main () = f 9\n";
    program "a build inside a given fn"
      "fun apply (f, 0, h) = h | apply (f, n : int, h : int) = apply (f, n - 1, digest_bytes (f n, h))\n\
       fun main () = apply (fn (n : int) => Bytes.buildHeap <<n:i24, (n + 1):i24le>>, 5, 7)\n";
    program "a build inside a given fn that captures"
      "fun apply (f, 0, h) = h | apply (f, n : int, h : int) = apply (f, n - 1, digest_bytes (f n, h))\n\
       fun g (k : u16) = apply (fn (n : int) => Bytes.buildHeap <<k:u16le, n:i24>>, 3, 7)\n\
       fun main () = g 0w1027 + g 0w77\n";
    program "a build whose function is copied into two callers"
      "fun put (x : u8, y : u16) = Bytes.buildHeap <<x:u4, y:u12>>\n\
       fun f (x : u8) = digest_bytes (put (x, 0w9), 7)\n\
       fun g (y : u16) = digest_bytes (put (0w15, y), 11)\n\
       fun main () = f 0w3 + g 0w4095\n";
    program "a value both built and used after"
      "fun f (x : u32, y : u64) = (Bytes.buildHeap <<x:u32le, y:u64le, x:u32, y:u64>>, x, y)\n\
       fun main () = case f (0wx01020304, 0wx1122334455667788) of\n\
      \  (b, x, y) => mix (mix (digest_bytes (b, 7), y), U64.fromInt (U32.toInt x))\n";
    program "a build matched as it is built"
      "fun f (x : u8, y : i32) = case Bytes.buildHeap <<x:u8, y:i32le>> of\n\
      \  <<a:u8, b:i32le>> => (if a = x andalso b = y then 1 else 2) | _ => 3\n\
       fun main () = f (0w200, ~123456)\n";
    program ~outcome:Fault "an unsigned field one above its range"
      "fun f (x : u8) = Bytes.buildHeap <<x:u4, 0:u4>>\nfun main () = digest_bytes (f 0w16, 7)\n";
    program ~outcome:Fault "a signed field one below its range"
      "fun f (x : i16) = Bytes.buildHeap <<x:i13, 0:u3>>\nfun main () = digest_bytes (f ~4097, 7)\n";
    program ~outcome:Fault "a wide signed field one above its range"
      "fun f (x : i64) = Bytes.buildHeap <<x:i40>>\n\
       fun main () = digest_bytes (f 549755813888, 7)\n";
    program ~outcome:Fault "a wide little-endian field out of its range"
      "fun f (x : u64) = Bytes.buildHeap <<x:u40le>>\n\
       fun main () = digest_bytes (f 0wx10000000000, 7)\n";
    program ~outcome:Fault "an operand's fault before an earlier field's check"
      "fun f (x : u8, z : u8) = Bytes.buildHeap <<x:u4, (0w1 div z):u4>>\n\
       fun main () = digest_bytes (f (0w16, 0w0), 7)\n";
    program ~outcome:Fault "a constant outside its field"
      "val version : u8 = 0w16\n\
       fun main () = digest_bytes (Bytes.buildHeap <<version:u4, 0:u4>>, 7)\n";
  ]

(* Bytes a program computes, so that no build of them is a constant. *)
let source_of_bytes =
  "fun fail (n : int) = 1 div (n - n)\n\
   fun source (x : u8) = Bytes.buildHeap <<x:u8, 0wx12:u8, 0wx34:u8, 0wx56:u8, 0wx78:u8>>\n\
   fun tail (b : bytes) : bytes = case b of <<_:u8, r:bytes>> => r | r => r\n\
   fun from3 (b : bytes) : bits = case b of <<_:u3, r:bits>> => r | <<r:bits>> => r\n\
   fun long (x : u8, 0 : int, b : bytes) = b\n\
  \  | long (x, n, b) = long (x, n - 1, Bytes.buildHeap <<b:bytes, x:u8, b:bytes>>)\n\
   fun digest_long (b : bits, h : int) =\n\
  \  case b of <<x:u16, r:bits>> => digest_long (r, (h * 11 + U16.toInt x) mod 1000003)\n\
  \  | _ => digest_bits (b, h)\n"

(* Builds with [bytes], [bits] and [pad] fields and computed sizes. *)
let run_programs =
  let program ?outcome name body = program ?outcome name (source_of_bytes ^ body) in
  let bytes_of ?outcome name parameters layout arguments =
    program ?outcome name
      (Printf.sprintf "fun f (%s) = Bytes.buildHeap %s\nfun main () = digest_bytes (f (%s), 7)\n"
         parameters layout arguments)
  in
  [
    bytes_of "a copy between integers" "x : u8, d : bytes" "<<x:u8, d:bytes, 9:u16>>"
      "0w7, source 0w1";
    bytes_of "a source made just before the build that copies it" "x : u8"
      "<<(source x):bytes, (tail (source x)):bytes>>" "0w7";
    program "a source used after the build, and one copied twice"
      "fun f (x : u8, a : bytes, b : bytes) =\n\
      \  let val c = Bytes.buildHeap <<b:bytes, a:bytes, x:u8, b:bytes>>\n\
      \  in digest_bytes (a, digest_bytes (c, digest_bytes (tail c, 7))) end\n\
       fun main () = f (0w3, source 0w8, tail (source 0w9))\n";
    bytes_of "sized copies at every byte phase" "b : bytes, n : int"
      "<<1:u3, (from3 b):bits(8 * n - 3), 0:u5, (from3 b):bits, 1:u6, b:bytes(n)>>"
      "source 0w200, 5";
    bytes_of "copies and zeros longer than a chunk" "b : bytes, n : int"
      "<<b:bytes, _:pad(3), (from3 b):bits, _:pad(n), 1:u7, _:pad(520), b:bytes, 1:u7, _:pad(n)>>"
      "long (0w5, 3, source 0w77), 289";
    bytes_of "operands and sizes of no bits" "b : bytes, n : int"
      "<<b:bytes, b:bytes(n), _:pad(n), 1:u8, _:pad(0), b:bytes(0)>>"
      "tail (tail (tail (tail (tail (source 0w1))))), 0";
    bytes_of "one empty operand" "b : bytes" "<<b:bytes>>"
      "tail (tail (tail (tail (tail (source 0w1)))))";
    bytes_of "sizes computed from names of several types"
      "b : bytes, i : i8, w : u16, l : i64, u : u64"
      "<<b:bytes(i - 1), b:bytes((w * 2 + 1) div 1), b:bytes(l mod 7), _:pad(8 * (~3 div 2) + u)>>"
      "source 0w3, 6, 0w2, ~2, 0w40";
    bytes_of "a size at its max" "b : bytes, n : u16" "<<n:u16, b:bytes(n max 5), _:pad(n + 3 max 8)>>"
      "source 0w3, 0w5";
    program "sizes that name constants"
      "val five : u8 = 0w5\n\
       fun f (b : bytes, n : int) =\n\
      \  Bytes.buildHeap <<b:bytes(five), _:pad(five + 3), b:bytes(five + n)>>\n\
       fun main () = digest_bytes (f (source 0w3, 0), 7)\n";
    program ~outcome:Fault "a constant beyond int in a computed size"
      "val big : u32 = 0w4000000000\n\
       fun f (n : int) = Bytes.buildHeap <<_:pad(big - big + n)>>\n\
       fun main () = digest_bytes (f 8, 7)\n";
    program "sizes that are constants only once evaluated"
      "fun g (x : int) = x + 1\nval n = g 4\n\
       fun f (x : u8, m : int) = let val three = 3 in\n\
      \  Bytes.buildHeap <<x:u8, _:pad(n), 5:u3, _:pad(m), _:pad(three), _:pad(three + 2)>> end\n\
       fun main () = digest_bytes (f (0w9, 8), 7)\n";
    program ~outcome:Fault "no whole bytes by a size that is a constant once bound"
      "fun f (x : u8) = let val n = 3 in Bytes.buildHeap <<x:u8, _:pad(n)>> end\n\
       fun main () = digest_bytes (f 0w1, 7)\n";
    program "a build of no whole bytes that never runs"
      "fun f (x : u8, b : bool) =\n\
      \  if b then (let val n = 7 in Bytes.buildHeap <<x:u8, _:pad(n)>> end)\n\
      \  else Bytes.buildHeap <<x:u8>>\n\
       fun main () = digest_bytes (f (0w1, false), 7)\n";
    program ~outcome:Fault "no whole bytes by sizes that are evaluated constants"
      "fun g (x : int) = x + 1\nval n = g 4\n\
       fun f (x : u8) = Bytes.buildHeap <<x:u4, _:pad(n), x:u4, _:pad(n + 1)>>\n\
       fun main () = digest_bytes (f 0w1, 7)\n";
    program ~outcome:Fault "an evaluated constant above its max, too long for a string"
      "fun g (x : int) = x + 1\nval n = g 600000000\n\
       fun f (b : bytes) = Bytes.buildHeap <<b:bytes(n max 5)>>\n\
       fun main () = digest_bytes (f (source 0w1), 7)\n";
    program "constant operands"
      (Bit_programs.byte_string "text" "636F6E7374616E74"
      ^ "fun f (x : u8, n : int) = Bytes.buildHeap <<x:u8, text:bytes, text:bytes(n), text:bytes(8)>>\n\
       fun main () = digest_bytes (f (0w1, 8), digest_bytes (Bytes.buildHeap <<text:bytes>>, 7))\n");
    program "operands and result in one region, and in two"
      "fun f (x : u8, n : int) = region r limit 256 in\n\
      \  let val a = Bytes.buildIn (r, <<x:u8, 1:u8, 2:u8>>)\n\
      \      val b = Bytes.buildIn (r, <<a:bytes, _:pad(8 * n), a:bytes(n)>>)\n\
      \      val h = region s limit 256 in\n\
      \        digest_bytes (Bytes.buildIn (s, <<b:bytes, a:bytes>>), 7) end\n\
      \  in digest_bytes (Bytes.buildHeap <<b:bytes, (tail a):bytes>>, h) end end\n\
       fun main () = f (0w3, 3)\n";
    program "a bits value of copied bits"
      "fun f (b : bytes, n : int) = region r limit 256 in\n\
      \  digest_bits (Bits.buildIn (r, <<(from3 b):bits(n), 1:u1, (from3 b):bits>>), 7) end\n\
       fun main () = f (source 0w99, 37)\n";
    program "a size captured by a given fn"
      "fun apply (g, 0, h) = h | apply (g, n : int, h : int) = apply (g, n - 1, digest_bytes (g n, h))\n\
       fun f (b : bytes, k : int) = apply (fn n => Bytes.buildHeap <<n:i32, _:pad(k * 8), b:bytes(k)>>, 3, 7)\n\
       fun main () = f (source 0w1, 5)\n";
    program "the effects of the operands of runs in order"
      "fun p (t : int ref, b : bytes, n : int) = (t := !t * 10 + n; b)\n\
       fun f (b : bytes, n : int) = let val t = ref 0\n\
      \  val c = Bytes.buildHeap <<(p (t, b, 1)):bytes, (p (t, b, 2)):bytes(n), (p (t, b, 3)):bytes>>\n\
      \  in digest_bytes (c, !t) end\n\
       fun main () = f (source 0w1, 5)\n";
    program "values joined in a loop"
      "fun go (0 : int, b : bytes) = b\n\
      \  | go (n, b) = go (n - 1, Bytes.buildHeap <<n:i32, b:bytes, _:pad(8 * (n mod 3))>>)\n\
       fun main () = digest_bytes (go (12, source 0w1), 7)\n";
    program "the telemetry frame through a match and a parse"
      "fun frame (flags : u8, n : u16, t : i16, body : bytes) =\n\
      \  Bytes.buildHeap <<0wxA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>>\n\
       fun matched (b : bytes) = case b of\n\
      \    <<0wxA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>> =>\n\
      \      digest_bytes (frame (flags, n, t, body), digest_bytes (body, U8.toInt flags))\n\
      \  | _ => ~1\n\
       fun parsed (b : bytes) = parse b with\n\
      \    <<0wxA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>>\n\
      \  of Done used => digest_bytes (frame (flags, n, t, body), digest_bytes (body, used))\n\
      \   | Need k => ~2 | Bad (reason, place) => ~3\n\
       fun main () = let val b = frame (0w21, 0w39, ~2, long (0w5, 3, tail (source 0w9)))\n\
      \  in if matched b < 0 orelse parsed b < 0 then fail 0\n\
      \     else matched b + parsed b end\n";
  ]
  @ List.map
      (fun (name, parameters, layout, arguments) ->
        bytes_of ~outcome:Fault name parameters layout arguments)
      [
        ("a negative size", "n : int", "<<_:pad(n)>>", "~8");
        ("a size above its max", "n : int", "<<_:pad(n max 7)>>", "8");
        ("an operand shorter than its size", "b : bytes, n : int", "<<b:bytes(n)>>", "source 0w1, 6");
        ("an operand longer than its size", "b : bytes, n : int", "<<b:bytes(n), 1:u8>>", "source 0w1, 4");
        ("an operand of another length than a constant size", "b : bytes", "<<b:bytes(4)>>", "source 0w1");
        ("two operands of wrong lengths that make up the length", "b : bytes, n : int",
         "<<b:bytes(n - 1), b:bytes(n + 1)>>", "source 0w1, 5");
        ("a little-endian field inside a byte", "n : int", "<<_:pad(n), 1:u16le, 0:u4>>", "4");
        ("bytes inside a byte after ones on a byte", "b : bytes, n : int",
         "<<_:pad(n), b:bytes, 1:u4, b:bytes, 1:u4>>", "source 0w1, 8");
        ("no whole bytes after bytes on a byte", "b : bytes, n : int",
         "<<_:pad(n), b:bytes, 1:u4>>", "source 0w1, 8");
        ("no whole bytes of a computed size", "n : int", "<<1:u4, _:pad(n)>>", "5");
        ("a length beyond int", "n : int", "<<_:pad(n), _:pad(n)>>", "1073741824");
        ("a length beyond int by its constant fields", "n : int", "<<_:pad(n), 1:u8>>", "2147483640");
        ("constant widths beyond int beside a computed one", "n : int",
         "<<_:pad(n), _:pad(2147483640), _:pad(16)>>", "8");
        ("a constant width beyond int", "b : bytes, n : int",
         "<<_:pad(n), b:bytes(300000000)>>", "source 0w1, 8");
        (* Two checks fail, and the earlier one decides the fault. *)
        ("an end beyond int before a negative size", "n : int, m : int",
         "<<_:pad(n), 1:u8, _:pad(m)>>", "2147483640, ~1");
        ("a negative size before an end beyond int", "n : int, m : int",
         "<<_:pad(n), _:pad(m), 1:u8>>", "2147483640, ~1");
        ("an end beyond int before a start inside a byte", "b : bytes, n : int",
         "<<_:pad(n), 1:u8, b:bytes>>", "source 0w1, 2147483644");
        ("a start inside a byte before an end beyond int", "b : bytes, n : int",
         "<<_:pad(n), b:bytes, 1:u64>>", "source 0w1, 2147483604");
        ("an end beyond int before an operand's length", "b : bytes, n : int",
         "<<1:u8, b:bytes(n)>>", "source 0w1, 268435455");
        ("an operand's length before an end beyond int", "b : bytes, n : int",
         "<<b:bytes(n), 1:u8>>", "source 0w1, 268435455");
        ("a size above its max before an end beyond int", "b : bytes, n : int",
         "<<1:u8, b:bytes(n max 100)>>", "source 0w1, 268435455");
        ("a field out of its range before a negative size", "x : u8, n : int",
         "<<x:u4, 0:u4, _:pad(n)>>", "0w16, ~1");
        ("a negative size before a field out of its range", "x : u8, n : int",
         "<<_:pad(n), x:u4, 0:u4>>", "0w16, ~1");
        ("a size's overflow before an earlier negative size", "n : int, m : int",
         "<<_:pad(m), _:pad(n + 1)>>", "2147483647, ~1");
        ("a size's name beyond int", "w : u32", "<<_:pad(w)>>", "0w2147483648");
        ("a size that divides by zero before an earlier check", "n : int, m : int",
         "<<_:pad(m), _:pad(8 mod n)>>", "0, ~1");
      ]

(* Builds that pass their checks and stop at their room: a length no
   string has, with a region that has no room for it either, and a region
   without room for a computed length. *)
let past_their_room : (Isa.fault * string * string) list =
  [
    ( Object_too_large, "a computed length above the limit of a string",
      "fun f (n : int) = region r limit 8 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<_:pad(n), 1:u8>>), 7) end\n\
       fun main () = f 2147483632\n" );
    ( Region_limit, "a computed length past its region's limit",
      "fun f (n : int) = region r limit 16 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<_:pad(n), 1:u8>>), 7) end\n\
       fun main () = f 800\n" );
  ]
  |> List.map (fun ((fault : Isa.fault), name, body) -> (fault, name, Bit_programs.digests ^ body))

(* Builds whose range check and whose room both fail: the VM must stop at
   the check, which stands before the reserve.  The evaluator has no
   limits, so agreement with it alone would let the reserve's stop, an
   earlier one, pass. *)
let checked_before_room : (Isa.fault * string * string) list =
  [
    ( Overflow, "a field out of its range in a region with no room",
      "fun f (x : u8) = region r limit 8 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<x:u4, 0:u4, 0:u64, 0:u64>>), 7) end\n\
       fun main () = f 0w16\n" );
    ( Overflow, "a last field out of its range in a region with no room",
      "fun f (x : i16) = region r limit 0 in\n\
      \  digest_bits (Bits.buildIn (r, <<0:u64, 0:u64, x:i9>>), 7) end\n\
       fun main () = f 256\n" );
    ( Overflow, "a computed length beyond int in a region with no room",
      "fun f (n : int) = region r limit 0 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<_:pad(n), 0:u8>>), 7) end\n\
       fun main () = f 2147483640\n" );
    ( Bounds, "a computed length of no whole bytes in a region with no room",
      "fun f (n : int) = region r limit 0 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<_:pad(n), 0:u8>>), 7) end\n\
       fun main () = f 20\n" );
    ( Bounds, "a computed length of no whole bytes above the limit of a string",
      "fun f (n : int) = Bytes.buildHeap <<_:pad(n), 0:u8>>\n\
       fun main () = digest_bytes (f 2147483601, 7)\n" );
  ]
  |> List.map (fun ((fault : Isa.fault), name, body) -> (fault, name, Bit_programs.digests ^ body))

(* A build whose fields pass, in a region without room for it. *)
let past_its_region =
  Bit_programs.digests
  ^ "fun f (x : u8) = region r limit 8 in\n\
    \  digest_bytes (Bytes.buildIn (r, <<x:u4, 0:u4, 0:u64, 0:u64>>), 7) end\n\
     fun main () = f 0w15\n"

(* --- The builds of the bit-syntax specification *)

(* The records of bit_vectors.txt, each its lines as words. *)
let records text =
  let step (records, current) line =
    match String.trim line with
    | "end" -> (List.rev current :: records, [])
    | "" -> (records, current)
    | line -> (records, String.split_on_char ' ' line :: current)
  in
  List.rev (fst (List.fold_left step ([], []) (String.split_on_char '\n' text)))

let integer_literal ty value =
  let negative = String.starts_with ~prefix:"-" value in
  if String.starts_with ~prefix:"u" ty then "0w" ^ value
  else if negative then "~" ^ String.sub value 1 (String.length value - 1)
  else value

(* The build records into a region or the heap, each as a program.  Each
   [bytes] or [bits] operand is cut out of an owner of its own, at the
   offset the record gives. *)
let spec_programs text =
  let build record =
    let values key =
      List.filter_map
        (function first :: rest when first = key -> Some rest | [] | _ :: _ -> None)
        record
    in
    let source = String.concat " " (List.concat (values "source")) in
    let into =
      match values "form" with
      | [ [ "builder"; "bytes_in" ] ] -> Some ("digest_bytes", "Bytes.buildIn (r, " ^ source ^ ")")
      | [ [ "builder"; "bits_in" ] ] -> Some ("digest_bits", "Bits.buildIn (r, " ^ source ^ ")")
      | [ [ "builder"; "bytes_heap" ] ] -> Some ("digest_bytes", "Bytes.buildHeap " ^ source)
      | _ -> None
    in
    match (values "build", into) with
    | [ name ], Some (digest, build) ->
        let variables =
          List.map (function [ name; ty ] -> (name, ty) | _ -> failwith "a variable of no type")
            (values "variable")
        in
        let term ord =
          match String.split_on_char ':' (List.nth (Bit_programs.segments source) ord) with
          | term :: _ -> term
          | [] -> failwith "a segment of no term"
        in
        let operands =
          List.map
            (function
              | [ ord; hex; at; bits ] -> (term (int_of_string ord), (hex, at, bits))
              | _ -> failwith "an operand of another shape")
            (values "operand")
        in
        let given name =
          match List.find_opt (fun given -> List.hd given = name) (values "given") with
          | Some [ _; value ] -> value
          | Some _ | None -> failwith ("no value of " ^ name)
        in
        let typed (name, ty) = name ^ " : " ^ ty in
        let cut (name, ty) =
          let hex, at, bits = List.assoc name operands in
          Bit_programs.byte_string ("owner_" ^ name) hex
          ^ Printf.sprintf
              "fun cut_%s (b : bytes) : bits = case b of <<_:bits(%s), v:bits(%s), _:bits>> => v \
               | <<v:bits>> => v\n"
              name at bits
          ^
          if ty = "bytes" then
            Printf.sprintf
              "fun view_%s (b : bytes) : bytes = case b of <<_:bytes(%d), v:bytes(%d), _:bytes>> \
               => v | v => v\n"
              name
              (int_of_string at / 8)
              (int_of_string bits / 8)
          else ""
        in
        let is_view (_, ty) = ty = "bytes" || ty = "bits" in
        let argument (name, ty) =
          if ty = "bytes" then Printf.sprintf "view_%s owner_%s" name name
          else if ty = "bits" then Printf.sprintf "cut_%s owner_%s" name name
          else integer_literal ty (given name)
        in
        let listed f = "(" ^ String.concat ", " (List.map f variables) ^ ")" in
        Some
          (program
             ~outcome:(if values "fault" = [] then Value else Fault)
             (String.concat " " name)
             (Printf.sprintf "%sfun f %s = region r limit 256 in %s (%s, 7) end\nfun main () = f %s\n"
                (String.concat "" (List.map cut (List.filter is_view variables)))
                (listed typed) digest build (listed argument)))
    | _ -> None
  in
  List.filter_map build (records text)

(* --- Concatenations *)

(* [doubled (b, n)]: [b] joined to itself [n] times over; [made (n, first)]:
   a value of [n] bytes, [first] on; [listed]: values of the lengths a list
   gives, their bytes going on from one to the next. *)
let part_makers =
  {|fun doubled (b : bytes, 0) = b
  | doubled (b : bytes, n : int) = doubled (Bytes.concatHeap [b, b], n - 1)
fun made (n : int, first : int) =
  let fun one (i, parts) =
        if i < 0 then parts
        else one (i - 1, (let val x = U8.fromInt ((first + i) mod 256) in Bytes.buildHeap <<x:u8>> end) :: parts)
  in Bytes.concatHeap (one (n - 1, [])) end
fun listed ([], _) = []
  | listed (n :: rest, first) = made (n, first) :: listed (rest, first + n)
|}

let concatenation_of ?outcome name body = program ?outcome name (part_makers ^ body)

(* Constants of the image: [half], 2^17 bytes, which twice are 8 more than a
   byte string holds, [rest], the 8 fewer that fill one with it, and [full],
   one filled. *)
let long_constants =
  {|val eight = Bytes.buildHeap <<1:u32, 2:u32>>
fun powers n = if n < 0 then [] else doubled (eight, n) :: powers (n - 1)
val half = doubled (eight, 14)
val rest = Bytes.concatHeap (powers 13)
val full = Bytes.concatHeap [half, rest]
|}

let concatenations =
  [
    concatenation_of "a concatenation of no part"
      "fun main () = digest_bytes (Bytes.concatHeap [], 7) + 1\n";
    concatenation_of "a concatenation of empty parts"
      "fun main () = digest_bytes (Bytes.concatHeap (listed ([0, 0, 3, 0, 1, 0], 9)), 7)\n";
    concatenation_of "a concatenation of one part"
      "fun main () = digest_bytes (Bytes.concatHeap (listed ([5], 250)), 7)\n";
    concatenation_of "a concatenation of parts around a chunk"
      "fun main () = digest_bytes (Bytes.concatHeap (listed ([31, 32, 33, 1, 63, 64, 65, 100], 1)), 7)\n";
    concatenation_of "a concatenation of one value many times"
      "fun main () = let val b = made (37, 3) in digest_bytes (Bytes.concatHeap [b, b, b, b, b], 7) end\n";
    concatenation_of "a concatenation of views of one value"
      "fun main () = case made (90, 5) of\n\
      \  <<a:bytes(1), b:bytes(40), c:bytes(3), d:bytes>> =>\n\
      \    digest_bytes (Bytes.concatHeap [d, c, b, a, c], 7)\n\
       | _ => 0\n";
    concatenation_of "a concatenation of concatenations"
      "fun main () = digest_bytes (Bytes.concatHeap [Bytes.concatHeap (listed ([3, 40], 1)), \
       made (7, 100), Bytes.concatHeap []], 7)\n";
    concatenation_of "a concatenation in a region"
      "fun f parts = region r limit 512 in digest_bytes (Bytes.concatIn (r, parts), 7) end\n\
       fun main () = f (listed ([31, 0, 70, 2], 11))\n";
    concatenation_of "a concatenation in a region of parts in regions"
      "fun f (a : u8, b : u16) = region r limit 512 in\n\
      \  let val x = Bytes.buildIn (r, <<a:u8, b:u16>>)\n\
      \      val y = Bytes.concatIn (r, (x :: ((made (3, 9) :: ((x :: []) at r)) at r)) at r)\n\
      \  in region s limit 256 in digest_bytes (Bytes.concatIn (s, (y :: ((x :: ((y :: []) at s)) at s)) at s), 7) end end end\n\
       fun main () = f (0w200, 0w40000)\n";
    concatenation_of "a concatenation in the heap of parts in a region"
      "fun f (a : u8, b : u16) = region r limit 512 in\n\
      \  let val x = Bytes.buildIn (r, <<a:u8, b:u16>>)\n\
      \  in Bytes.concatHeap ((x :: ((made (3, 9) :: ((x :: []) at r)) at r)) at r) end end\n\
       fun main () = digest_bytes (f (0w200, 0w40000), 7)\n";
    concatenation_of "a concatenation in a loop, its last value kept"
      "fun go (0, b : bytes, h : int) = digest_bytes (b, h)\n\
      \  | go (n : int, b : bytes, h : int) =\n\
      \      go (n - 1, Bytes.concatHeap [made (n, n), b, made (2, h)], digest_bytes (b, h))\n\
       fun main () = go (6, made (4, 0), 7)\n";
    concatenation_of "a concatenation given as a value"
      "fun apply (f, xs) = f xs\n\
       val join = Bytes.concatHeap\n\
       fun digest_all ([], h) = h | digest_all (b :: rest, h) = digest_all (rest, digest_bytes (b, h))\n\
       fun main () = digest_all (List.map join [listed ([3, 4], 1), [], listed ([40], 2)], \
       digest_bytes (apply (join, listed ([33, 2], 5)), 7))\n";
    concatenation_of "a concatenation at build time"
      "val table = Bytes.concatHeap [Bytes.buildHeap <<1:u8, 2:u16>>, Bytes.buildHeap <<>>, Bytes.buildHeap <<0xAABBCCDD:u32>>]\n\
       fun main () = digest_bytes (table, 7) + digest_bytes (Bytes.concatHeap [table, made (3, 1), table], 9)\n";
    concatenation_of "concatenations of one list in both places"
      "fun f parts = digest_bytes (Bytes.concatHeap parts, region r limit 512 in \
       digest_bytes (Bytes.concatIn (r, parts), 7) end)\n\
       fun main () = f (listed ([1, 50, 3], 77))\n";
    concatenation_of "a concatenation as long as a byte string"
      (long_constants
     ^ "fun main () = case Bytes.concatHeap [rest, half] of\n\
       \  <<_:bytes(262128), x:u32, y:u32>> => U32.toInt (x * 0w16 + y) | _ => 0\n");
    concatenation_of ~outcome:Fault "a part whose own field is out of range"
      "fun part (x : u8) = Bytes.buildHeap <<x:u4, 0:u4>>\n\
       fun main () = digest_bytes (Bytes.concatHeap [part 0w3, part 0w16], 7)\n";
  ]

let refused_concatenations : (Isa.fault * (string * string)) list =
  let refused (fault : Isa.fault) name body =
    let { name; text; outcome = _ } = concatenation_of name body in
    (fault, (name, text))
  in
  [
    refused Object_too_large "a concatenation past a byte string's limit"
      (long_constants ^ "fun main () = digest_bytes (Bytes.concatHeap [half, half], 7)\n");
    (* Every length together leaves int. *)
    refused Object_too_large "a concatenation whose lengths together leave int"
      (long_constants
     ^ "fun copies (0, l) = l | copies (n : int, l) = copies (n - 1, full :: l)\n\
        val many = copies (8300, [])\n\
        fun main () = digest_bytes (Bytes.concatHeap many, 7)\n");
    refused Object_too_large "a concatenation past the limit in a region without room"
      (long_constants
     ^ "fun main () = region r limit 64 in digest_bytes (Bytes.concatIn (r, [half, half]), 7) end\n");
    refused Region_limit "a concatenation past its region's limit"
      "fun f parts = region r limit 64 in digest_bytes (Bytes.concatIn (r, parts), 7) end\n\
       fun main () = f (listed ([30, 30], 11))\n";
  ]

type destination = In_heap | In_region

let concatenation destination ~times ~parts ~bytes =
  let once =
    match destination with
    | In_heap -> "case Bytes.concatHeap parts of <<>> => n | _ => n + 1"
    | In_region ->
        "region r limit 4000 in case Bytes.concatIn (r, parts) of <<>> => n | _ => n + 1 end"
  in
  part_makers
  ^ Printf.sprintf
      "fun copies (0, _, l) = l | copies (n : int, b : bytes, l) = copies (n - 1, b, b :: l)\n\
       fun again (0, _, n) = n\n\
      \  | again (times : int, parts, n) = again (times - 1, parts, %s)\n\
       fun main () = again (%d, copies (%d, made (%d, 1), []), 0)\n"
      once times parts bytes

(* --- Generated builds *)

type field = { width : int; signed : bool; little : bool }

let type_of { width; signed; little = _ } =
  let bits = if width <= 8 then 8 else if width <= 16 then 16 else if width <= 32 then 32 else 64 in
  Printf.sprintf "%s%d" (if signed then "i" else "u") bits

(* A value of the field's type at an edge of the field's range or of the
   type's, or anywhere in the type, as source text, and whether the field
   holds it. *)
let drawn_value state field =
  let type_bits = int_of_string (String.sub (type_of field) 1 (String.length (type_of field) - 1)) in
  let one = Exact.of_int 1 in
  let power bits = Exact.shift_left one bits in
  let range bits =
    if field.signed then (Exact.negate (power (bits - 1)), Exact.subtract (power (bits - 1)) one)
    else (Exact.zero, Exact.subtract (power bits) one)
  in
  let within (low, high) n = Exact.compare low n <= 0 && Exact.compare n high <= 0 in
  let low, high = range field.width in
  let anywhere =
    let bits = Exact.of_unsigned_int64 (Random.State.bits64 state) in
    let bits = Exact.subtract bits (if field.signed then power 63 else Exact.zero) in
    Option.get (Exact.floor_divide bits (power (64 - Random.State.int state field.width - 1)))
  in
  let candidates =
    [ low; high; anywhere; anywhere; anywhere; Exact.subtract low one; Exact.add high one ]
  in
  let value = List.nth candidates (Random.State.int state (List.length candidates)) in
  let value = if within (range type_bits) value then value else high in
  let text = Exact.to_string value in
  (integer_literal (type_of field) text, within (low, high) value)

let drawn_fields state =
  let rec draw count at =
    if count = 0 then (at, [])
    else
      let aligned = at mod 8 = 0 in
      let little = aligned && Random.State.bool state in
      let width =
        if little then 8 * (2 + Random.State.int state 7) else 1 + Random.State.int state 64
      in
      let field = { width; signed = Random.State.bool state; little } in
      let at, rest = draw (count - 1) (at + width) in
      (at, field :: rest)
  in
  draw (1 + Random.State.int state 5) 0

(* The generated build of [seed]: one to five fields at any width, the
   last completing the byte of a [bytes] value, each a parameter, a
   computation or a literal, in the heap or in a region. *)
let generated seed =
  let state = Random.State.make [| seed |] in
  let bits, fields = drawn_fields state in
  let into = Random.State.int state 3 in
  let fields =
    if into = 2 || bits mod 8 = 0 then fields
    else fields @ [ { width = 8 - (bits mod 8); signed = Random.State.bool state; little = false } ]
  in
  let drawn = List.map (fun field -> (field, drawn_value state field)) fields in
  let name index = Printf.sprintf "x%d" index in
  let segment index (field, (literal, holds)) =
    let term =
      match Random.State.int state 4 with
      | 0 when holds -> literal
      | 1 -> Printf.sprintf "(id (%s, trace))" (name index)
      | _ -> name index
    in
    Printf.sprintf "%s:%s%d%s" term
      (if field.signed then "i" else "u")
      field.width
      (if field.little then "le" else "")
  in
  let layout = "<<" ^ String.concat ", " (List.mapi segment drawn) ^ ">>" in
  let digest, build =
    match into with
    | 0 -> ("digest_bytes", "Bytes.buildHeap " ^ layout)
    | 1 -> ("digest_bytes", "Bytes.buildIn (r, " ^ layout ^ ")")
    | _ -> ("digest_bits", "Bits.buildIn (r, " ^ layout ^ ")")
  in
  let listed f = String.concat ", " (List.mapi f drawn) in
  program
    ~outcome:(if List.for_all (fun (_, (_, holds)) -> holds) drawn then Value else Fault)
    (Printf.sprintf "the generated build %d" seed)
    (Printf.sprintf
       "fun id (x, trace : int ref) = (trace := !trace * 3 + 1; x)\n\
        fun f (%s) = region r limit 256 in\n\
       \  let val trace = ref 0 val h = %s (%s, 7) in h + !trace end end\n\
        fun main () = f (%s)\n"
       (listed (fun index (field, _) -> name index ^ " : " ^ type_of field))
       digest build
       (listed (fun _ (_, (literal, _)) -> literal)))

let generated_programs = List.init 48 (fun index -> generated (7_501 + index))

(* --- Generated builds of runs *)

type run_field =
  | Number of { width : int; literal : string; holds : bool }
  | Copy of { bytes : bool; at : int; length : int; size : (int * int option) option }
      (* [length] units from bit [at] of the source; the size and the max
         written, in units *)
  | Pad of { size : int; max : int option }

(* The generated build of [seed]: one to six fields, of integers, copies
   cut out of one source at any bit and zeros, their sizes parameters,
   expressions of one or constants the function binds; a size, a max, a start or the whole length is
   sometimes wrong. *)
let generated_runs seed =
  let state = Random.State.make [| seed |] in
  let below n = Random.State.int state n in
  let one_in n = below n = 0 in
  let max_of size = if one_in 3 then Some (Int.max 0 (size + if one_in 8 then -1 else below 3)) else None in
  let stated length = if one_in 12 then length + 1 - (2 * below 2) else length in
  let into = below 3 in
  let draw at =
    match below 6 with
    | 0 | 1 ->
        let width = 1 + below 16 in
        let holds = not (one_in 16) in
        let value = if holds then below (1 lsl width) else 1 lsl width in
        let holds = holds || width = 8 || width = 16 in
        let value = if width = 8 || width = 16 then value land ((1 lsl width) - 1) else value in
        Number { width; literal = Printf.sprintf "0w%d" value; holds }
    | 2 | 3 when at mod 8 = 0 || one_in 12 ->
        let length = if one_in 6 then 32 + below 3 else below 6 in
        let size = if one_in 4 then None else let size = stated length in Some (size, max_of size) in
        Copy { bytes = true; at = 8 * below 4; length; size }
    | 2 | 3 | 4 ->
        let length = if one_in 6 then 250 + below 40 else below 40 in
        let size = if one_in 4 then None else let size = stated length in Some (size, max_of size) in
        Copy { bytes = false; at = below 24; length; size }
    | _ ->
        let size = if one_in 6 then 250 + below 40 else below 40 in
        let size = if one_in 16 then -1 - size else size in
        Pad { size; max = max_of size }
  in
  let width = function
    | Number { width; _ } -> width
    | Copy { bytes; length; _ } -> if bytes then 8 * length else length
    | Pad { size; _ } -> Int.max 0 size
  in
  let rec draw_fields count at =
    if count = 0 then (at, [])
    else
      let field = draw at in
      let at, rest = draw_fields (count - 1) (at + width field) in
      (at, field :: rest)
  in
  let bits, fields = draw_fields (1 + below 6) 0 in
  let fields =
    if into = 2 || one_in 12 then fields
    else fields @ [ Pad { size = (8 - (bits mod 8)) mod 8; max = None } ]
  in
  let within size max = size >= 0 && Option.fold ~none:true ~some:(fun max -> size <= max) max in
  let holds (at, ok) field =
    let passes =
      match field with
      | Number { holds; _ } -> holds
      | Pad { size; max } -> within size max
      | Copy { bytes; length; size; at = _ } ->
          ((not bytes) || at mod 8 = 0)
          && Option.fold ~none:true ~some:(fun (size, max) -> size = length && within size max) size
    in
    (at + width field, ok && passes)
  in
  let length, ok = List.fold_left holds (0, true) fields in
  let ok = ok && (into = 2 || length mod 8 = 0) in
  (* A size as text, with the parameter and its argument, or the binding,
     of the variable it names: a size written as a literal alone would be
     checked before the program runs. *)
  let bindings = ref [] in
  let size_text index (size, max) =
    let name = Printf.sprintf "n%d" index in
    let bound = one_in 3 in
    let text, argument =
      match below 3 with
      | 0 -> (name, size)
      | 1 -> (Printf.sprintf "%s - 3" name, size + 3)
      | _ -> (Printf.sprintf "2 * %s + %d" name (((size mod 2) + 2) mod 2), (size - (((size mod 2) + 2) mod 2)) / 2)
    in
    let max = match max with Some max -> Printf.sprintf " max %d" max | None -> "" in
    let argument = integer_literal "i32" (string_of_int argument) in
    if bound then bindings := Printf.sprintf "val %s = %s " name argument :: !bindings;
    (Printf.sprintf "(%s%s)" text max, if bound then [] else [ (name, "int", argument) ])
  in
  let segment index field =
    let name = Printf.sprintf "x%d" index in
    match field with
    | Number { width; literal; holds = _ } ->
        let ty = if width <= 8 then "u8" else "u16" in
        (Printf.sprintf "%s:u%d" name width, [ (name, ty, literal) ], "")
    | Pad { size; max } ->
        let text, given = size_text index (size, max) in
        ("_:pad" ^ text, given, "")
    | Copy { bytes; at; length; size } ->
        let run, unit = if bytes then ("bytes", 8) else ("bits", 1) in
        let text, given =
          match size with
          | None -> ("", [])
          | Some size ->
              let text, given = size_text index size in
              (text, given)
        in
        let cut =
          Printf.sprintf
            "fun cut%d (b : bytes) : %s = case b of <<_:%s(%d), v:%s(%d), _:%s>> => v%s\n"
            index run run (at / unit) run length run
            (if at = 0 && length = 0 then "" else Printf.sprintf " | <<r:%s>> => r" run)
        in
        ( Printf.sprintf "%s:%s%s" name run text,
          (name, run, Printf.sprintf "cut%d b" index) :: given,
          cut )
  in
  let segments = List.mapi segment fields in
  let layout = "<<" ^ String.concat ", " (List.map (fun (text, _, _) -> text) segments) ^ ">>" in
  let given = List.concat_map (fun (_, given, _) -> given) segments in
  let digest, build =
    match into with
    | 0 -> ("digest_bytes", "Bytes.buildHeap " ^ layout)
    | 1 -> ("digest_bytes", "Bytes.buildIn (r, " ^ layout ^ ")")
    | _ -> ("digest_long", "Bits.buildIn (r, " ^ layout ^ ")")
  in
  let listed f = String.concat ", " (List.map f given) in
  program
    ~outcome:(if ok then Value else Fault)
    (Printf.sprintf "the generated build of runs %d" seed)
    (source_of_bytes
    ^ String.concat "" (List.map (fun (_, _, cut) -> cut) segments)
    ^ Printf.sprintf
        "fun f (%s) = region r limit 2048 in let %s in %s (%s, 7) end end\n\
         fun main () = let val b = long (0w165, 3, source 0w90) in f (%s) end\n"
        (listed (fun (name, ty, _) -> name ^ " : " ^ ty))
        (String.concat "" !bindings) digest build
        (listed (fun (_, _, argument) -> argument)))

let generated_run_programs = List.init 32 (fun index -> generated_runs (7_601 + index))
