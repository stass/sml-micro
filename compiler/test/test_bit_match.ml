(* Tests of matching bit patterns in the reference evaluator (Bit_match).

   Each layout is written in source and typed by the front end; the bytes
   and bits it reads are made here directly, as no program of the
   language makes a bytes or bits value of its own.  Covered: integer
   fields of every width from 1 to 64, signed and unsigned, in both byte
   orders; bytes and bits fields of static, dynamic and bounded size;
   literals and pins; a value too short or too long for its pattern; the
   first clause that matches among several; the order rule's first failure
   on the telemetry frame's vectors of spec/bytes; and, as a property,
   values written by a reference encoder in this file read back as the
   fields encoded, wherever the value lies in its owner. *)

(* --- Layouts from source *)

let typed_exn text =
  match Parse.program ~path:"test.sml" text with
  | Error error -> Alcotest.fail (Parse.describe error)
  | Ok ast -> (
      match Basis_fixture.closed ast with
      | Ok closed -> closed.typed
      | Error error -> Alcotest.fail (Type_error.describe error))

(* A typed program's top-level values as a scope, and the layout of each
   clause of each of its functions, by the function's name. *)
type program = {
  scope : Value.env;
  functions : (string * Bit_pattern.t list) list;
}

let layout (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_bits pattern -> pattern
  | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con _ | Pat_tuple _
  | Pat_record _ | Pat_list _ | Pat_as _ ->
      Alcotest.fail "a clause whose parameter is not a bit pattern"

let clause_layout (clause : Typed_tree.clause Ast.node) =
  match clause.desc.params with
  | [ pat ] -> layout pat
  | [] | _ :: _ :: _ -> Alcotest.fail "a clause of other than one parameter"

let program text =
  let typed = typed_exn text in
  let outcome = Eval.program typed in
  Option.iter
    (fun stopped -> Alcotest.fail (Eval.describe_stop stopped))
    outcome.stopped;
  let scope =
    List.fold_left
      (fun scope (binding : Eval.binding) ->
        Binder_map.add binding.var binding.value scope)
      Binder_map.empty outcome.bindings
  in
  let functions (dec : Typed_tree.dec) =
    match dec.desc with
    | Fun { functions; _ } ->
        List.map
          (fun (f : Typed_tree.function_binding) ->
            (Value_var.name f.var, List.map clause_layout f.clauses))
          functions
    | Val _ | Datatype _ | Local _ -> []
  in
  { scope;
    functions = List.concat_map functions (Basis_fixture.program_part typed) }

let clauses program name =
  match List.assoc_opt name program.functions with
  | Some clauses -> clauses
  | None -> Alcotest.failf "no function %s" name

(* --- Values *)

let owner hex =
  String.split_on_char ' ' hex
  |> List.filter (fun byte -> byte <> "")
  |> List.map (fun byte -> Char.chr (int_of_string ("0x" ^ byte)))
  |> List.to_seq |> String.of_seq

let bytes hex = Bit_string.of_bytes (owner hex)

let bits hex length = Bit_string.view (owner hex) ~at:0 ~length

(* [value]'s bits copied into a new owner at bit [shift], every other bit
   of the owner [fill]. *)
let placed ~fill ~shift value =
  let length = Bit_string.length value in
  let filler = if fill = 1 then '\xff' else '\x00' in
  let store = Bytes.make (((shift + length) / 8) + 2) filler in
  for i = 0 to length - 1 do
    let p = shift + i in
    let mask = 0x80 lsr (p mod 8) in
    let byte = Char.code (Bytes.get store (p / 8)) in
    let byte =
      if Bit_string.bit value i = 1 then byte lor mask
      else byte land lnot mask
    in
    Bytes.set store (p / 8) (Char.chr byte)
  done;
  Bit_string.view (Bytes.to_string store) ~at:shift ~length

(* A value on the heap: the tests read values that reach no region. *)
let heap_value bits = Value.Bit_string { bits; home = Global }

let parse program pattern value =
  Bit_match.parse program.scope pattern ~home:Global value

let matches program pattern value =
  Bit_match.matches program.scope pattern ~home:Global value

(* --- Outcomes as text *)

let reason_text : Bit_match.reason -> string = function
  | Literal -> "literal"
  | Length -> "length"
  | Alignment -> "alignment"

(* "done USED NAME=VALUE ...", the layout's binders in field order;
   "need K"; "bad REASON OFFSET". *)
let outcome_text (pattern : Bit_pattern.t)
    (outcome : Bit_match.outcome) =
  match outcome with
  | Done { used; scope } ->
      let binding (var, _) =
        Value_var.name var ^ "="
        ^ Value_text.describe (Binder_map.find var scope)
      in
      String.concat " "
        (("done " ^ string_of_int used)
        :: List.map binding (Typed_tree_walk.bit_binders pattern.fields))
  | Need k -> "need " ^ string_of_int k
  | Bad { reason; offset } ->
      Printf.sprintf "bad %s %d" (reason_text reason) offset

(* The outcome of the first clause of [name] on [value]; the same outcome
   must come wherever the value lies in an owner. *)
let parse_text program name value =
  let pattern = List.hd (clauses program name) in
  let text = outcome_text pattern (parse program pattern value) in
  List.iter
    (fun (fill, shift) ->
      let moved = placed ~fill ~shift value in
      let again =
        outcome_text pattern (parse program pattern moved)
      in
      if again <> text then
        Alcotest.failf "%s at bit %d among %d bits: %s, not %s" name shift fill
          again text)
    [ (0, 3); (1, 5); (1, 8) ];
  text

(* The text of the first clause of [name] that matches [value], counted
   from 1, with its binders; "no clause" when none does. *)
let match_text program name value =
  let rec first index = function
    | [] -> "no clause"
    | pattern :: rest -> (
        match matches program pattern value with
        | Some scope ->
            let used = Bit_string.length value in
            let outcome = Bit_match.Done { used; scope } in
            Printf.sprintf "clause %d: %s" index (outcome_text pattern outcome)
        | None -> first (index + 1) rest)
  in
  first 1 (clauses program name)

let check_cases program run cases =
  List.iter
    (fun (name, value, expected) ->
      Alcotest.(check string) name expected (run program name value))
    cases

(* --- Hand-worked cases *)

let integer_program =
  lazy
    (program
       "fun be (<<a:u3, b:i5, c:u16, d:i12, rest:bits>> : bits) = ()\n\
        fun le (<<a:u16le, b:i16le, c:u24le, d:i32le, e:u64le, f:i64le>> : \
        bytes) = ()\n\
        fun wide (<<a:u64, b:i64, c:u1, d:i1>> : bits) = ()")

let integers () =
  let program = Lazy.force integer_program in
  check_cases program parse_text
    [ ("be", bits "BF FF 80 80 00" 40,
       "done 40 a=5 b=~1 c=65408 d=~2048 rest=<<0x0:u4>>");
      ("be", bits "1F 00 01 7F F0" 39,
       "done 39 a=0 b=~1 c=1 d=2047 rest=<<0x0:u3>>");
      ( "le",
        bytes
          "34 12 FE FF 03 02 01 00 00 00 80 EF CD AB 89 67 45 23 01 FF FF FF \
           FF FF FF FF FF",
        "done 216 a=4660 b=~2 c=66051 d=~2147483648 \
         e=81985529216486895 f=~1" );
      ( "wide", bits "FF FF FF FF FF FF FF FF 80 00 00 00 00 00 00 00 C0" 130,
        "done 130 a=18446744073709551615 b=~9223372036854775808 c=1 d=~1" ) ]

let runs_program =
  lazy
    (program
       "val most = 4\n\
        fun counted (<<n:u8, b:bytes(n max most), rest:bytes>>) = ()\n\
        fun sized (<<k:u4, b:bits(2 * k - 1), _:pad(3), rest:bits>> : bits) \
        = ()\n\
        fun fixed (<<a:bytes(2), b:bits(5), c:u3>>) = ()\n\
        fun unaligned (<<k:u4, b:bits(k), c:u16le>> : bits) = ()\n\
        fun floors (<<k:i8, b:bits(k div 2 + k mod 3)>> : bits) = ()")

let runs () =
  let program = Lazy.force runs_program in
  check_cases program parse_text
    [ ( "counted", bytes "03 AA BB CC DD",
        "done 40 n=3 b=<<0xAA:u8, 0xBB:u8, 0xCC:u8>> rest=<<0xDD:u8>>" );
      ( "counted", bytes "04 AA BB CC DD",
        "done 40 n=4 b=<<0xAA:u8, 0xBB:u8, 0xCC:u8, 0xDD:u8>> rest=<<>>" );
      ("counted", bytes "05 AA BB CC DD EE", "bad length 0");
      ("counted", bytes "04 AA", "need 24");
      ("sized", bits "3B 80" 13, "done 13 k=3 b=<<0x17:u5>> rest=<<0x0:u1>>");
      ("sized", bits "00" 8, "bad length 0");
      ("sized", bits "30" 4, "need 8");
      ( "fixed", bytes "12 34 F5",
        "done 24 a=<<0x12:u8, 0x34:u8>> b=<<0x1E:u5>> c=5" );
      ("unaligned", bits "4A 34 12" 24, "done 24 k=4 b=<<0xA:u4>> c=4660");
      ("unaligned", bits "31 23 45" 24, "bad alignment 0");
      ("floors", bits "FF 80" 9, "done 9 k=~1 b=<<0x1:u1>>");
      ("floors", bits "07 F0" 12, "done 12 k=7 b=<<0xF:u4>>");
      ("floors", bits "FB 00" 16, "bad length 0");
      ("floors", bits "FA" 8, "bad length 0") ]

let pins_program =
  lazy
    (program
       "val magic : u8 = 0wxA7\n\
        val big : u8 = 0w20\n\
        val low : i8 = ~3\n\
        fun magic_first (<<^magic:u8, x:u8>> : bytes) = ()\n\
        fun never (<<^big:u4, x:u4>> : bits) = ()\n\
        fun signed (<<^low:i8, 0:u4, ~2:i4>> : bits) = ()")

let pins () =
  let program = Lazy.force pins_program in
  check_cases program parse_text
    [ ("magic_first", bytes "A7 01", "done 16 x=1");
      ("magic_first", bytes "A6 01", "bad literal 0");
      ("never", bits "40" 8, "bad literal 0");
      ("never", bits "F0" 8, "bad literal 0");
      ("signed", bits "FD 0E" 16, "done 16");
      ("signed", bits "FD 1E" 16, "bad literal 8");
      ("signed", bits "FD 0D" 16, "bad literal 12") ]

let clauses_program =
  lazy
    (program
       "fun step <<0:u8, x:u8>> = ()\n\
       \  | step <<x:u8, rest:bytes>> = ()\n\
       \  | step <<>> = ()\n\
        fun exact (<<x:u4>> : bits) = ()\n\
       \  | exact (<<x:u4, y:u4>> : bits) = ()\n\
       \  | exact (<<rest:bits>> : bits) = ()")

let fall_through () =
  let program = Lazy.force clauses_program in
  check_cases program match_text
    [ ("step", bytes "00 07", "clause 1: done 16 x=7");
      ( "step", bytes "00 07 08",
        "clause 2: done 24 x=0 rest=<<0x7:u8, 0x8:u8>>" );
      ("step", bytes "01 07", "clause 2: done 16 x=1 rest=<<0x7:u8>>");
      ("step", bytes "", "clause 3: done 0");
      ("exact", bits "A0" 4, "clause 1: done 4 x=10");
      ("exact", bits "AB" 8, "clause 2: done 8 x=10 y=11");
      ("exact", bits "AB" 6, "clause 3: done 6 rest=<<0x2A:u6>>");
      ("exact", bits "" 0, "clause 3: done 0 rest=<<>>") ]

(* --- The telemetry frame's vectors *)

let telemetry_file = "../../spec/bytes/telemetry.txt"

(* Each [frame] line's bytes and the result it states, its leading word and
   number; then, for [done], the bindings by the line's names. *)
let telemetry () =
  let program =
    program
      "fun telemetry (<<0xA7:u8, 1:u3, flags:u5, n:u16be, t:i16le, \
       body:bytes(n max 512)>>) = ()"
  in
  let pattern = List.hd (clauses program "telemetry") in
  let frames =
    In_channel.with_open_text telemetry_file In_channel.input_lines
    |> List.filter_map (fun line ->
           match String.split_on_char '=' line with
           | [ input; result ] when String.starts_with ~prefix:"frame " input ->
               Some
                 ( String.sub input 6 (String.length input - 6),
                   String.split_on_char ' ' (String.trim result) )
           | _ :: _ | [] -> None)
  in
  Alcotest.(check bool) "frames read" true (List.length frames >= 5);
  List.iter
    (fun (hex, result) ->
      let value = bytes hex in
      let outcome = parse program pattern value in
      let bound scope name =
        let var, _ =
          List.find
            (fun (var, _) -> Value_var.name var = name)
            (Typed_tree_walk.bit_binders pattern.fields)
        in
        Value_text.describe (Binder_map.find var scope)
      in
      match (result, outcome) with
      | "done" :: used :: named, Done { used = got_used; scope } ->
          let used = int_of_string used in
          Alcotest.(check int) hex used got_used;
          Alcotest.(check bool) (hex ^ " matches whole")
            (used = Bit_string.length value)
            (Option.is_some (matches program pattern value));
          let rec pairs = function
            | key :: text :: rest -> (key, int_of_string text) :: pairs rest
            | [] | [ _ ] -> []
          in
          let expect key text name =
            Alcotest.(check string) (hex ^ " " ^ key) text (bound scope name)
          in
          List.iter
            (fun (key, n) ->
              let integer = Value_text.describe (Integer (Exact.of_int n)) in
              match key with
              | "flags" -> expect key integer "flags"
              | "length" -> expect key integer "n"
              | "temperature" -> expect key integer "t"
              | "body_at" ->
                  let body = Bit_string.sub value ~at:n ~length:(used - n) in
                  expect key (Value_text.describe (heap_value body)) "body"
              | "version" -> ()
              | other -> Alcotest.failf "an unknown name %s" other)
            (pairs named)
      | expected, (Done _ | Need _ | Bad _) ->
          let got = String.split_on_char ' ' (outcome_text pattern outcome) in
          Alcotest.(check (list string)) hex expected
            (List.filteri (fun i _ -> i < List.length expected) got))
    frames

(* --- The reference encoder *)

type segment =
  | Integer of { width : int; signed : bool; endian : Ast.endian; n : Int64.t }
      (** [n] in range for the field, two's complement when signed *)
  | Run of { run : [ `Bits | `Bytes ]; bits : string }
      (** a [bits] or [bytes] field of static size, its bits as '0' and '1' *)
  | Counted of { run : [ `Bits | `Bytes ]; bits : string }
      (** a count in a [u8] field, then a field of that size *)

(* The bits of [n]'s low [width] bits, most significant first. *)
let integer_bits ~width n =
  String.init width (fun k ->
      if Int64.logand (Int64.shift_right_logical n (width - 1 - k)) 1L = 1L
      then '1' else '0')

(* The bits a segment writes, the reference encoder's one rule per
   format: little endian writes the bytes least significant first. *)
let encode = function
  | Integer { width; endian = Big_endian; n; _ } -> integer_bits ~width n
  | Integer { width; endian = Little_endian; n; _ } ->
      String.concat ""
        (List.init (width / 8) (fun k ->
             integer_bits ~width:8 (Int64.shift_right_logical n (8 * k))))
  | Run { bits; _ } -> bits
  | Counted { run; bits } ->
      let unit = match run with `Bytes -> 8 | `Bits -> 1 in
      integer_bits ~width:8 (Int64.of_int (String.length bits / unit)) ^ bits

let exact_of ~signed n =
  if (not signed) || Int64.compare n 0L >= 0 then Exact.of_unsigned_int64 n
  else Exact.negate (Exact.of_unsigned_int64 (Int64.neg n))

let run_text = function `Bits -> "bits" | `Bytes -> "bytes"

(* A segment's source text, binding [x<i>] (and [n<i>] for a count). *)
let segment_source i = function
  | Integer { width; signed; endian; _ } ->
      Printf.sprintf "x%d:%s%d%s" i
        (if signed then "i" else "u")
        width
        (match endian with Big_endian -> "" | Little_endian -> "le")
  | Run { run; bits } ->
      let unit = match run with `Bytes -> 8 | `Bits -> 1 in
      Printf.sprintf "x%d:%s(%d)" i (run_text run) (String.length bits / unit)
  | Counted { run; _ } ->
      Printf.sprintf "n%d:u8, x%d:%s(n%d max 200)" i i (run_text run) i

let of_bit_text text =
  let length = String.length text in
  let store = Bytes.make ((length + 7) / 8) '\x00' in
  String.iteri
    (fun p c ->
      if c = '1' then
        Bytes.set store (p / 8)
          (Char.chr
             (Char.code (Bytes.get store (p / 8)) lor (0x80 lsr (p mod 8)))))
    text;
  Bit_string.view (Bytes.to_string store) ~at:0 ~length

let gen_bits count =
  QCheck2.Gen.(
    map
      (fun l -> String.of_seq (List.to_seq l))
      (list_size (return count) (oneof_list [ '0'; '1' ])))

(* A segment that may start at bit phase [phase]: little endian and bytes
   fields only on a byte boundary. *)
let gen_segment phase =
  let open QCheck2.Gen in
  let integer =
    let* width = int_range 1 64 in
    let* signed = bool in
    let* little = bool in
    let endian : Ast.endian =
      if little && width mod 8 = 0 && phase = 0 then Little_endian
      else Big_endian
    in
    let+ raw = int64 in
    let n =
      if signed then Int64.shift_right raw (64 - width)
      else Int64.shift_right_logical raw (64 - width)
    in
    Integer { width; signed; endian; n }
  in
  let run make =
    let* run =
      if phase = 0 then oneof_list [ `Bits; `Bytes ] else return `Bits
    in
    let* count = int_range 0 12 in
    let+ bits =
      gen_bits (match run with `Bytes -> 8 * count | `Bits -> count)
    in
    make run bits
  in
  oneof_weighted
    [ (4, integer);
      (1, run (fun run bits -> Run { run; bits }));
      (1, run (fun run bits -> Counted { run; bits })) ]

(* A layout of one to six segments and the bits after them, which a
   final [rest:bits] takes; the subject is [bytes], and so whole bytes,
   when a [bytes] field needs it. *)
let gen_layout =
  let open QCheck2.Gen in
  let rec segments count phase =
    if count = 0 then return []
    else
      let* segment = gen_segment phase in
      let phase = (phase + String.length (encode segment)) mod 8 in
      let+ rest = segments (count - 1) phase in
      segment :: rest
  in
  let* count = int_range 1 6 in
  let* segments = segments count 0 in
  let written = String.concat "" (List.map encode segments) in
  let is_bytes =
    List.exists
      (function
        | Run { run = `Bytes; _ } | Counted { run = `Bytes; _ } -> true
        | Run { run = `Bits; _ } | Counted { run = `Bits; _ } | Integer _ ->
            false)
      segments
  in
  let* extra = int_range 0 9 in
  let extra =
    if is_bytes then (8 - (String.length written mod 8)) mod 8 else extra
  in
  let+ rest = gen_bits extra in
  (segments, is_bytes, rest)

let layout_source (segments, is_bytes, _) =
  Printf.sprintf "fun f (<<%s, rest:bits>> : %s) = ()"
    (String.concat ", " (List.mapi segment_source segments))
    (if is_bytes then "bytes" else "bits")

(* Matching the encoded value binds each field to what was encoded. *)
let encoded_reads_back =
  QCheck2.Test.make ~name:"matching an encoded value binds the encoded fields"
    ~count:150 ~print:layout_source gen_layout
    (fun ((segments, _, rest) as layout) ->
      let program = program (layout_source layout) in
      let pattern = List.hd (clauses program "f") in
      let written = String.concat "" (List.map encode segments) ^ rest in
      let value = placed ~fill:1 ~shift:3 (of_bit_text written) in
      match matches program pattern value with
      | None -> QCheck2.Test.fail_reportf "no match on %s" written
      | Some scope ->
          let bound name =
            let var, _ =
              List.find
                (fun (var, _) -> Value_var.name var = name)
                (Typed_tree_walk.bit_binders pattern.fields)
            in
            Binder_map.find var scope
          in
          let same name (expected : Value.t) =
            let got = bound name in
            Value_text.describe got = Value_text.describe expected
            || QCheck2.Test.fail_reportf "%s = %s, not %s" name
                 (Value_text.describe got) (Value_text.describe expected)
          in
          List.for_all Fun.id
            (List.mapi
               (fun i segment ->
                 let x = Printf.sprintf "x%d" i in
                 match segment with
                 | Integer { n; signed; _ } ->
                     same x (Integer (exact_of ~signed n))
                 | Run { bits; _ } | Counted { bits; _ } ->
                     same x (heap_value (of_bit_text bits)))
               segments)
          && same "rest" (heap_value (of_bit_text rest)))

(* Every integer format, read back from what the encoder writes for the
   edges of its range and a pattern of alternating bits. *)
let widths () =
  let formats =
    List.concat_map
      (fun width ->
        List.concat_map
          (fun signed ->
            Integer { width; signed; endian = Big_endian; n = 0L }
            :: (if width mod 8 = 0 then
                  [ Integer { width; signed; endian = Little_endian; n = 0L } ]
                else []))
          [ false; true ])
      (List.init 64 succ)
  in
  let name segment =
    "f_"
    ^ String.map (function ':' -> '_' | c -> c) (segment_source 0 segment)
  in
  let program =
    program
      (String.concat "\n"
         (List.map
            (fun segment ->
              Printf.sprintf "fun %s (<<%s>> : bits) = ()" (name segment)
                (segment_source 0 segment))
            formats))
  in
  List.iter
    (fun segment ->
      match segment with
      | Integer { width; signed; _ } ->
          let least = Int64.shift_right Int64.min_int (64 - width) in
          let all = Int64.shift_right_logical (-1L) (64 - width) in
          let alternating = Int64.logand 0x5555_5555_5555_5555L all in
          let values =
            if signed then
              let shift = 64 - width in
              [ least; -1L; 0L; Int64.lognot least;
                Int64.shift_right (Int64.shift_left alternating shift) shift ]
            else [ 0L; 1L; all; alternating ]
          in
          List.iter
            (fun n ->
              let segment = match segment with
                | Integer i -> Integer { i with n }
                | Run _ | Counted _ -> segment
              in
              let value =
                placed ~fill:1 ~shift:3 (of_bit_text (encode segment))
              in
              let pattern = List.hd (clauses program (name segment)) in
              let expected =
                Value_text.describe (Integer (exact_of ~signed n))
              in
              let got =
                match matches program pattern value with
                | Some scope -> (
                    match Typed_tree_walk.bit_binders pattern.fields with
                    | [ (var, _) ] ->
                        Value_text.describe (Binder_map.find var scope)
                    | _ -> "binders")
                | None -> "no match"
              in
              Alcotest.(check string) (name segment) expected got)
            values
      | Run _ | Counted _ -> ())
    formats

(* --- The specification's vectors *)

(* One parse input or build of the bit-syntax specification, as the renderer writes it:
   its first line, then every line up to [end]: its layout, the values
   given and the results stated. *)
type vector = { name : string; lines : string list }

let vectors_file = "bit_vectors.txt"

let read_vectors () =
  let lines = In_channel.with_open_text vectors_file In_channel.input_lines in
  let step (vectors, current) line =
    match (current, line) with
    | None, _ -> (vectors, Some { name = line; lines = [] })
    | Some vector, "end" ->
        ({ vector with lines = List.rev vector.lines } :: vectors, None)
    | Some vector, _ ->
        (vectors, Some { vector with lines = line :: vector.lines })
  in
  match List.fold_left step ([], None) lines with
  | vectors, None -> List.rev vectors
  | _, Some vector ->
      Alcotest.failf "%s: %s has no end" vectors_file vector.name

(* The lines of [vector] that start with [key], each as its other words. *)
let lines_of vector key =
  List.filter_map
    (fun line ->
      match String.split_on_char ' ' line with
      | first :: rest when first = key -> Some rest
      | _ :: _ | [] -> None)
    vector.lines

let one_line vector key =
  match lines_of vector key with
  | [ rest ] -> rest
  | [] | _ :: _ :: _ -> Alcotest.failf "%s: not one %s line" vector.name key

(* A view as written: the owner's bytes in hexadecimal ("-" for none), its
   first bit and its number of bits. *)
let written_view vector = function
  | [ hex; at; length ] ->
      let hex = if hex = "-" then "" else hex in
      let owner =
        String.init
          (String.length hex / 2)
          (fun i -> Char.chr (int_of_string ("0x" ^ String.sub hex (2 * i) 2)))
      in
      Bit_string.view owner ~at:(int_of_string at)
        ~length:(int_of_string length)
  | _ -> Alcotest.failf "%s: a view of other than three words" vector.name

(* A value as the specification writes it, as a literal of the language. *)
let literal_text value =
  if String.starts_with ~prefix:"-" value then
    "~" ^ String.sub value 1 (String.length value - 1)
  else value

(* The program a vector's layout stands in: each constant a top-level
   [val], each variable a parameter of [the_test] after [parameters], and
   [body] its body. *)
let vector_program vector ~parameters ~body =
  let constant = function
    | [ name; ty; value ] ->
        Printf.sprintf "val %s : %s = %s" name ty (literal_text value)
    | _ -> Alcotest.failf "%s: a constant line" vector.name
  in
  let variable = function
    | [ name; ty ] -> Printf.sprintf "(%s : %s)" name ty
    | _ -> Alcotest.failf "%s: a variable line" vector.name
  in
  let parameters =
    parameters @ List.map variable (lines_of vector "variable")
  in
  String.concat "\n"
    (List.map constant (lines_of vector "constant")
    @ [ Printf.sprintf "fun the_test %s = %s" (String.concat " " parameters)
          body ])

(* The typed body of [the_test] in [text], and the program's top-level
   values as a scope. *)
let typed_body vector text =
  let typed = typed_exn text in
  let outcome = Eval.program typed in
  Option.iter
    (fun stopped -> Alcotest.fail (Eval.describe_stop stopped))
    outcome.stopped;
  let scope =
    List.fold_left
      (fun scope (binding : Eval.binding) ->
        Binder_map.add binding.var binding.value scope)
      Binder_map.empty outcome.bindings
  in
  let body (dec : Typed_tree.dec) =
    match dec.desc with
    | Fun { functions = [ { var; clauses = [ clause ]; _ } ]; _ }
      when Value_var.name var = "the_test" ->
        Some clause.desc.clause_body
    | Fun _ | Val _ | Datatype _ | Local _ -> None
  in
  match List.filter_map body (Basis_fixture.program_part typed) with
  | [ body ] -> (body, scope)
  | [] | _ :: _ :: _ -> Alcotest.failf "%s: no function the_test" vector.name

(* [scope] with each name the vector gives a value bound, through every
   binder of [vars] that has that name. *)
let given_scope vector scope vars =
  let given =
    List.map
      (function
        | [ name; value ] -> (name, value)
        | _ -> Alcotest.failf "%s: a given line" vector.name)
      (lines_of vector "given")
  in
  List.fold_left
    (fun scope var ->
      match List.assoc_opt (Value_var.name var) given with
      | Some value ->
          Binder_map.add var
            (Value.Integer (Exact.of_int (int_of_string value)))
            scope
      | None -> scope)
    scope vars

let format_vars : Bit_pattern.format -> _ = function
  | Bit_run { size = Some size; _ } -> Bit_size.names size
  | Bit_run { size = None; _ } | Bit_integer _ -> []

(* The hexadecimal text of [bits] as the specification writes a view: its
   bytes, the bits after its end zero, "-" for none; then 0 and its
   length. *)
let view_text bits =
  let length = Bit_string.length bits in
  let byte i =
    let rec from k acc =
      if k = 8 then acc
      else
        let p = (8 * i) + k in
        let bit = if p < length then Bit_string.bit bits p else 0 in
        from (k + 1) ((2 * acc) + bit)
    in
    Printf.sprintf "%02X" (from 0 0)
  in
  let hex = String.concat "" (List.init ((length + 7) / 8) byte) in
  Printf.sprintf "%s 0 %d" (if hex = "" then "-" else hex) length

(* A parse input: the layout as the layout of a parse form over a subject
   of the stated type, read by Bit_match on the stated view; the outcome
   and every value and view the vector states Done binds.  A view is
   compared by its bits and length, as nothing can observe where it
   lies. *)
let input_lines vector =
  let subject = String.concat " " (one_line vector "subject") in
  let text =
    vector_program vector
      ~parameters:[ Printf.sprintf "(the_subject : %s)" subject ]
      ~body:
        (Printf.sprintf
           "parse the_subject with %s of Done the_used => the_used | Need \
            the_need => the_need | Bad (_, the_offset) => the_offset"
           (String.concat " " (one_line vector "source")))
  in
  let body, scope = typed_body vector text in
  let pattern =
    match[@warning "-fragile-match"] body.desc with
    | Parse { layout = { desc = Pat_bits pattern; _ }; _ } -> pattern
    | _ -> Alcotest.failf "%s: the body is no parse form" vector.name
  in
  let pins =
    List.concat_map
      (fun (field : Bit_pattern.field) ->
        (match field.term with
        | Bit_pin var -> [ var ]
        | Bit_bind _ | Bit_skip | Bit_literal _ -> [])
        @ format_vars field.format)
      pattern.fields
  in
  let scope = given_scope vector scope pins in
  let input = written_view vector (one_line vector "owner") in
  match Bit_match.parse scope pattern ~home:Global input with
  | Need k -> [ Printf.sprintf "expect need %d none" k ]
  | Bad { reason; offset } ->
      [ Printf.sprintf "expect bad %d %s" offset (reason_text reason) ]
  | Done { used; scope } ->
      let bound name =
        match
          List.find_opt
            (fun (var, _) -> Value_var.name var = name)
            (Typed_tree_walk.bit_binders pattern.fields)
        with
        | Some (var, _) -> Binder_map.find var scope
        | None -> Alcotest.failf "%s: no binder %s" vector.name name
      in
      let value = function
        | [ name; _ ] -> (
            match[@warning "-fragile-match"] bound name with
            | Integer n ->
                let n = Exact.to_string n in
                let n =
                  if String.starts_with ~prefix:"~" n then
                    "-" ^ String.sub n 1 (String.length n - 1)
                  else n
                in
                Printf.sprintf "value %s %s" name n
            | other -> "value " ^ name ^ " " ^ Value_text.describe other)
        | _ -> Alcotest.failf "%s: a value line" vector.name
      in
      let view = function
        | [ name; at; length ] -> (
            match[@warning "-fragile-match"] bound name with
            | Bit_string { bits; _ } ->
                let at = int_of_string at in
                let same =
                  at + Bit_string.length bits <= Bit_string.length input
                  && view_text bits
                     = view_text
                         (Bit_string.sub input ~at
                            ~length:(Bit_string.length bits))
                in
                Printf.sprintf "view %s %s %d" name
                  (if same then string_of_int at else "elsewhere")
                  (Bit_string.length bits)
            | other ->
                String.concat " "
                  [ "view"; name; Value_text.describe other; length ])
        | _ -> Alcotest.failf "%s: a view line" vector.name
      in
      (Printf.sprintf "expect done %d none" used
      :: List.map value (lines_of vector "value"))
      @ List.map view (lines_of vector "view")

let fault_text : Isa.fault -> string = function
  | Overflow -> "overflow"
  | Divide_by_zero -> "divide_by_zero"
  | Bounds -> "bounds"
  | Region_limit | Heap_limit | Object_too_large | Stack_limit | Loan_expired
  | Quota | Unreachable | Bad_message ->
      "a fault no build raises"

(* A build: the layout as the builder of the build function of its
   destination, run by Bit_build with each operand the vector's view or
   given value; its fault or the value it builds. *)
let build_lines vector =
  let place, call =
    match one_line vector "form" with
    | [ "builder"; "bytes_in" ] ->
        ("(the_region : region)", "Bytes.buildIn (the_region, ")
    | [ "builder"; "bits_in" ] ->
        ("(the_region : region)", "Bits.buildIn (the_region, ")
    | [ "builder"; "bytes_heap" ] -> ("()", "Bytes.buildHeap (")
    | [ "builder"; "writer" ] ->
        ("(the_writer : Buffer.writer)", "Buffer.buildInto (the_writer, ")
    | _ -> Alcotest.failf "%s: a build of another destination" vector.name
  in
  let text =
    vector_program vector ~parameters:[ place ]
      ~body:(call ^ String.concat " " (one_line vector "source") ^ ")")
  in
  let body, scope = typed_body vector text in
  let destination, segments =
    match[@warning "-fragile-match"] body.desc with
    | Build { destination; segments } -> (destination, segments)
    | _ -> Alcotest.failf "%s: the body is no build" vector.name
  in
  let operand_name (segment : Typed_tree.exp Typed_tree.build_segment) =
    match[@warning "-fragile-match"] segment.operand with
    | Build_operand { desc = Var var; _ } -> Some (Value_var.name var)
    | Build_operand _ | Build_literal _ | Build_zeros -> None
  in
  let views =
    List.map
      (function
        | ord :: view -> (
            match operand_name (List.nth segments (int_of_string ord)) with
            | Some name -> (name, written_view vector view)
            | None ->
                Alcotest.failf "%s: operand %s names no variable" vector.name
                  ord)
        | [] -> Alcotest.failf "%s: an operand line" vector.name)
      (lines_of vector "operand")
  in
  let vars =
    List.concat_map
      (fun (segment : Typed_tree.exp Typed_tree.build_segment) ->
        (match[@warning "-fragile-match"] segment.operand with
        | Build_operand { desc = Var var; _ } -> [ var ]
        | Build_operand _ | Build_literal _ | Build_zeros -> [])
        @ format_vars segment.field_format)
      segments
  in
  let scope = given_scope vector scope vars in
  let operand (exp : Typed_tree.exp) : Value.t =
    match[@warning "-fragile-match"] exp.desc with
    | Var var -> (
        match List.assoc_opt (Value_var.name var) views with
        | Some bits -> heap_value bits
        | None -> Binder_map.find var scope)
    | Literal (Integer_value { value; _ }) -> Integer value
    | _ -> Alcotest.failf "%s: an operand of another form" vector.name
  in
  match
    Bit_build.build ~operand ~scope
      ~whole_bytes:(Build_form.whole_bytes destination)
      ~reserve:(fun _length -> Ok ()) segments
  with
  | Built bits -> [ "built " ^ view_text bits ]
  | Refused () -> [ "refused" ]
  | Faulted { fault; _ } -> [ "fault " ^ fault_text fault ]

(* Every vector's results are exactly the ones the specification states. *)
let spec_vectors () =
  let vectors = read_vectors () in
  let stated vector =
    List.filter
      (fun line ->
        List.exists
          (fun key -> String.starts_with ~prefix:(key ^ " ") line)
          [ "expect"; "value"; "view"; "fault"; "built" ])
      vector.lines
  in
  let count kind =
    List.length
      (List.filter
         (fun vector -> String.starts_with ~prefix:(kind ^ " ") vector.name)
         vectors)
  in
  Alcotest.(check bool) "inputs and builds are read" true
    (count "input" > 0 && count "build" > 0);
  List.iter
    (fun vector ->
      let got =
        if String.starts_with ~prefix:"input " vector.name then
          input_lines vector
        else build_lines vector
      in
      Alcotest.(check (list string)) vector.name (stated vector) got)
    vectors

(* The result of a parse holds for every input that extends it: a [Bad]
   stays the same [Bad], no input longer by fewer than [k] bits than one
   that needs [k] gives [Done], and with a final unsized field a [Done]
   stays [Done] with the whole input.  Checked on every prefix of an
   encoded value with one bit flipped, a [bytes] subject cut at whole
   bytes. *)
let extension =
  let gen =
    QCheck2.Gen.(
      let* ((segments, _, rest) as layout) = gen_layout in
      let length =
        String.length (String.concat "" (List.map encode segments) ^ rest)
      in
      let+ flipped = int_range 0 (max 0 (length - 1)) in
      (layout, flipped))
  in
  QCheck2.Test.make ~name:"a parse result holds for every longer input"
    ~count:60
    ~print:(fun (layout, flipped) ->
      Printf.sprintf "%s, bit %d flipped" (layout_source layout) flipped)
    gen
    (fun (((segments, is_bytes, rest) as layout), flipped) ->
      let program = program (layout_source layout) in
      let pattern = List.hd (clauses program "f") in
      let written = String.concat "" (List.map encode segments) ^ rest in
      let written =
        String.mapi
          (fun i c ->
            if i <> flipped then c else if c = '0' then '1' else '0')
          written
      in
      let value = of_bit_text written in
      let step = if is_bytes then 8 else 1 in
      let lengths =
        List.filter
          (fun p -> p mod step = 0)
          (List.init (Bit_string.length value + 1) Fun.id)
      in
      let prefix p = Bit_string.sub value ~at:0 ~length:p in
      let results =
        List.map (fun p -> (p, parse program pattern (prefix p))) lengths
      in
      let holds (p, (result : Bit_match.outcome))
          (q, (later : Bit_match.outcome)) =
        q <= p
        ||
        match (result, later) with
        | Bad { reason; offset }, Bad later ->
            reason = later.reason && offset = later.offset
        | Bad _, (Need _ | Done _) -> false
        | Need k, Done _ -> q - p >= k
        | Need _, (Need _ | Bad _) -> true
        | Done _, Done { used; _ } -> used = q
        | Done _, (Need _ | Bad _) -> false
      in
      List.for_all
        (fun earlier ->
          List.for_all
            (fun later ->
              holds earlier later
              || QCheck2.Test.fail_reportf "%d bits: %s; %d bits: %s"
                   (fst earlier)
                   (outcome_text pattern (snd earlier))
                   (fst later)
                   (outcome_text pattern (snd later)))
            results)
        results)

(* The bytes of a view, read whole and compared, at every bit of a byte it
   can start at, the end of its owner among its ends: each is the byte its
   bits make, read one at a time. *)
let shifted_bytes () =
  let owner = "\x00\xFF\x81\x7E\x5A" in
  let by_bits view =
    String.init (Bit_string.length view / 8) (fun index ->
        let add byte k = (2 * byte) + Bit_string.bit view ((8 * index) + k) in
        Char.chr (List.fold_left add 0 (List.init 8 Fun.id)))
  in
  let views =
    List.concat_map
      (fun at ->
        List.init (((8 * String.length owner) - at) / 8 + 1) (fun count ->
            Bit_string.view owner ~at ~length:(8 * count)))
      (List.init 9 Fun.id)
  in
  List.iter
    (fun view ->
      Alcotest.(check string) "bytes" (by_bits view) (Bit_string.bytes view);
      List.iter
        (fun other ->
          let sign order = Int.compare order 0 in
          Alcotest.(check int) "order"
            (sign (String.compare (by_bits view) (by_bits other)))
            (sign (Bit_string.compare_bytes view other)))
        views)
    views

let () =
  Alcotest.run "bit_match"
    [ ( "fields",
        [ Alcotest.test_case "every integer format" `Quick widths;
          Alcotest.test_case "integers" `Quick integers;
          Alcotest.test_case "bytes and bits runs" `Quick runs;
          Alcotest.test_case "bytes of a shifted view" `Quick shifted_bytes;
          Alcotest.test_case "literals and pins" `Quick pins ] );
      ( "matches",
        [ Alcotest.test_case "clauses fall through" `Quick fall_through;
          Alcotest.test_case "telemetry frames" `Quick telemetry ] );
      ( "specification",
        [ Alcotest.test_case "parse inputs and builds" `Quick spec_vectors;
          QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 73 |])
            extension ] );
      ( "encoder",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 72 |])
            encoded_reads_back ] ) ]
