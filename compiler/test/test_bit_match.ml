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
  functions : (string * Typed_tree.bit_field list list) list;
}

let layout (pat : Typed_tree.pat) =
  match pat.desc with
  | Pat_bits fields -> fields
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

(* --- Outcomes as text *)

let reason_text : Bit_match.reason -> string = function
  | Literal -> "literal"
  | Length -> "length"
  | Alignment -> "alignment"

(* "done USED NAME=VALUE ...", the layout's binders in field order;
   "need K"; "bad REASON OFFSET". *)
let outcome_text fields (outcome : Bit_match.outcome) =
  match outcome with
  | Done { used; scope } ->
      let binding (var, _) =
        Value_var.name var ^ "="
        ^ Value_text.describe (Binder_map.find var scope)
      in
      String.concat " "
        (("done " ^ string_of_int used)
        :: List.map binding (Typed_tree_walk.bit_binders fields))
  | Need k -> "need " ^ string_of_int k
  | Bad { reason; offset } ->
      Printf.sprintf "bad %s %d" (reason_text reason) offset

(* The outcome of the first clause of [name] on [value]; the same outcome
   must come wherever the value lies in an owner. *)
let parse_text program name value =
  let fields = List.hd (clauses program name) in
  let text = outcome_text fields (Bit_match.parse program.scope fields value) in
  List.iter
    (fun (fill, shift) ->
      let moved = placed ~fill ~shift value in
      let again =
        outcome_text fields (Bit_match.parse program.scope fields moved)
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
    | fields :: rest -> (
        match Bit_match.matches program.scope fields value with
        | Some scope ->
            let used = Bit_string.length value in
            let outcome = Bit_match.Done { used; scope } in
            Printf.sprintf "clause %d: %s" index (outcome_text fields outcome)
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
  let fields = List.hd (clauses program "telemetry") in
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
      let outcome = Bit_match.parse program.scope fields value in
      let bound scope name =
        let var, _ =
          List.find
            (fun (var, _) -> Value_var.name var = name)
            (Typed_tree_walk.bit_binders fields)
        in
        Value_text.describe (Binder_map.find var scope)
      in
      match (result, outcome) with
      | "done" :: used :: named, Done { used = got_used; scope } ->
          let used = int_of_string used in
          Alcotest.(check int) hex used got_used;
          Alcotest.(check bool) (hex ^ " matches whole")
            (used = Bit_string.length value)
            (Option.is_some (Bit_match.matches program.scope fields value));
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
                  expect key (Value_text.describe (Bit_string body)) "body"
              | "version" -> ()
              | other -> Alcotest.failf "an unknown name %s" other)
            (pairs named)
      | expected, (Done _ | Need _ | Bad _) ->
          let got = String.split_on_char ' ' (outcome_text fields outcome) in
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
      let fields = List.hd (clauses program "f") in
      let written = String.concat "" (List.map encode segments) ^ rest in
      let value = placed ~fill:1 ~shift:3 (of_bit_text written) in
      match Bit_match.matches program.scope fields value with
      | None -> QCheck2.Test.fail_reportf "no match on %s" written
      | Some scope ->
          let bound name =
            let var, _ =
              List.find
                (fun (var, _) -> Value_var.name var = name)
                (Typed_tree_walk.bit_binders fields)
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
                     same x (Bit_string (of_bit_text bits)))
               segments)
          && same "rest" (Bit_string (of_bit_text rest)))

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
              let fields = List.hd (clauses program (name segment)) in
              let expected =
                Value_text.describe (Integer (exact_of ~signed n))
              in
              let got =
                match Bit_match.matches program.scope fields value with
                | Some scope -> (
                    match Typed_tree_walk.bit_binders fields with
                    | [ (var, _) ] ->
                        Value_text.describe (Binder_map.find var scope)
                    | _ -> "binders")
                | None -> "no match"
              in
              Alcotest.(check string) (name segment) expected got)
            values
      | Run _ | Counted _ -> ())
    formats

let () =
  Alcotest.run "bit_match"
    [ ( "fields",
        [ Alcotest.test_case "every integer format" `Quick widths;
          Alcotest.test_case "integers" `Quick integers;
          Alcotest.test_case "bytes and bits runs" `Quick runs;
          Alcotest.test_case "literals and pins" `Quick pins ] );
      ( "matches",
        [ Alcotest.test_case "clauses fall through" `Quick fall_through;
          Alcotest.test_case "telemetry frames" `Quick telemetry ] );
      ( "encoder",
        [ QCheck_alcotest.to_alcotest
            ~rand:(Random.State.make [| 72 |])
            encoded_reads_back ] ) ]
