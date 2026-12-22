(* Build_programs: programs that build byte and bit strings of integer
   fields, for the differential test.  Each program's [main] gives an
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

(* Builds whose range check and whose room both fail: the VM must stop at
   the check, which stands before the reserve.  The evaluator has no
   limits, so agreement with it alone would let the reserve's stop, an
   earlier one, pass. *)
let checked_before_room =
  [
    ( "a field out of its range in a region with no room",
      "fun f (x : u8) = region r limit 8 in\n\
      \  digest_bytes (Bytes.buildIn (r, <<x:u4, 0:u4, 0:u64, 0:u64>>), 7) end\n\
       fun main () = f 0w16\n" );
    ( "a last field out of its range in a region with no room",
      "fun f (x : i16) = region r limit 0 in\n\
      \  digest_bits (Bits.buildIn (r, <<0:u64, 0:u64, x:i9>>), 7) end\n\
       fun main () = f 256\n" );
  ]
  |> List.map (fun (name, body) -> (name, Bit_programs.digests ^ body))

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

(* The build records whose fields are all integers of a constant width,
   into a region or the heap, each as a program. *)
let spec_programs text =
  let build record =
    let values key =
      List.filter_map
        (function first :: rest when first = key -> Some rest | [] | _ :: _ -> None)
        record
    in
    let source = String.concat " " (List.concat (values "source")) in
    let runs = [ "bytes"; "bits"; "pad" ] in
    let is_run segment =
      match String.split_on_char ':' segment with
      | [ _; format ] -> List.exists (fun run -> String.starts_with ~prefix:run format) runs
      | _ -> false
    in
    let covered = not (List.exists is_run (Bit_programs.segments source)) in
    let into =
      match values "form" with
      | [ [ "builder"; "bytes_in" ] ] -> Some ("digest_bytes", "Bytes.buildIn (r, " ^ source ^ ")")
      | [ [ "builder"; "bits_in" ] ] -> Some ("digest_bits", "Bits.buildIn (r, " ^ source ^ ")")
      | [ [ "builder"; "bytes_heap" ] ] -> Some ("digest_bytes", "Bytes.buildHeap " ^ source)
      | _ -> None
    in
    match (values "build", into) with
    | [ name ], Some (digest, build) when covered ->
        let variables =
          List.map (function [ name; ty ] -> (name, ty) | _ -> failwith "a variable of no type")
            (values "variable")
        in
        let given name =
          match List.find_opt (fun given -> List.hd given = name) (values "given") with
          | Some [ _; value ] -> value
          | Some _ | None -> failwith ("no value of " ^ name)
        in
        let typed (name, ty) = name ^ " : " ^ ty in
        let argument (name, ty) = integer_literal ty (given name) in
        let listed f = "(" ^ String.concat ", " (List.map f variables) ^ ")" in
        Some
          (program
             ~outcome:(if values "fault" = [] then Value else Fault)
             (String.concat " " name)
             (Printf.sprintf "fun f %s = region r limit 256 in %s (%s, 7) end\nfun main () = f %s\n"
                (listed typed) digest build (listed argument)))
    | _ -> None
  in
  List.filter_map build (records text)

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
