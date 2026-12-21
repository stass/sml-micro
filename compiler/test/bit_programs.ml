(* Bit_programs: programs that match bit patterns with integer fields, for
   the differential test.  Every subject is a top-level value, so its
   owner is a constant built from exactly its bytes and ends where the
   subject ends, or a view the program cuts from one.

   Each program's [main] gives an [int] digest of one result per subject:
   0 where no clause with fields matched, else a digest of the number of
   the clause and what it bound, an integer by its bits and a view by a
   digest of its bits, so a value that differs, a view that holds
   other bits, a fault and a different clause all show. *)

let digests =
  {|fun digest_bytes (b : bytes, h : int) =
  case b of <<x:u8, r:bytes>> => digest_bytes (r, (h * 263 + U8.toInt x + 1) mod 1000003) | _ => h
fun digest_bits (b : bits, h : int) =
  case b of <<x:u1, r:bits>> => digest_bits (r, (h * 3 + U8.toInt x + 1) mod 1000003) | _ => h
fun mix (h : int, v : u64) =
  let fun part (h, x) = (h * 31 + U64.toInt (x mod 0w1000003)) mod 1000003
  in part (part (part (h, v), v div 0w1000003), v div 0w1000003 div 0w1000003) end
fun combine (results : int list, h : int) =
  case results of [] => h | x :: rest => combine (rest, (h * 37 + x) mod 1000003)
|}

(* A binder of a layout as source text, and what it binds. *)
type binder = Integer_binder of { name : string; integer : string } | View_binder of { name : string; bytes : bool }

(* The top-level segments of a layout's text, between its brackets. *)
let segments source =
  let inner = String.sub source 2 (String.length source - 4) in
  let depth = ref 0 and start = ref 0 and found = ref [] in
  String.iteri
    (fun i c ->
      match c with
      | '(' -> incr depth
      | ')' -> decr depth
      | ',' when !depth = 0 ->
          found := String.trim (String.sub inner !start (i - !start)) :: !found;
          start := i + 1
      | _ -> ())
    inner;
  if String.trim inner = "" then []
  else List.rev (String.trim (String.sub inner !start (String.length inner - !start)) :: !found)

let is_name text =
  text <> ""
  && (match text.[0] with 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false)
  && String.for_all (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '\'' -> true | _ -> false) text

(* The binders of the layout [source], in field order. *)
let binders source =
  List.filter_map
    (fun segment ->
      match String.index_opt segment ':' with
      | None -> None
      | Some colon ->
          let term = String.sub segment 0 colon in
          let format = String.sub segment (colon + 1) (String.length segment - colon - 1) in
          if not (is_name term) then None
          else if String.starts_with ~prefix:"bytes" format then
            Some (View_binder { name = term; bytes = true })
          else if String.starts_with ~prefix:"bits" format then
            Some (View_binder { name = term; bytes = false })
          else
            let signed = format.[0] = 'i' in
            let digits =
              String.of_seq
                (Seq.take_while (function '0' .. '9' -> true | _ -> false)
                   (String.to_seq (String.sub format 1 (String.length format - 1))))
            in
            let width = int_of_string digits in
            let bits = List.find (fun bits -> width <= bits) [ 8; 16; 32; 64 ] in
            Some (Integer_binder { name = term; integer = Printf.sprintf "%s%d" (if signed then "I" else "U") bits }))
    (segments source)

(* What a clause gives for one binder, a [u64]. *)
let reported = function
  | Integer_binder { name; integer = ("U8" | "U16" | "U32") as integer } -> Printf.sprintf "%s.toLarge %s" integer name
  | Integer_binder { name; integer = "U64" } -> name
  | Integer_binder { name; integer = "I32" } -> Printf.sprintf "I64.toBits (Int.toLarge %s)" name
  | Integer_binder { name; integer } -> Printf.sprintf "I64.toBits (%s.toLarge %s)" integer name
  | View_binder { name; bytes = true } -> Printf.sprintf "U64.fromInt (digest_bytes (%s, 7))" name
  | View_binder { name; bytes = false } -> Printf.sprintf "U64.fromInt (digest_bits (%s, 7))" name

(* The clause [number] of [source] giving its number and binders. *)
let clause number source =
  Printf.sprintf "%s => %s" source
    (List.fold_left
       (fun h value -> Printf.sprintf "mix (%s, %s)" h value)
       (Printf.sprintf "mix (7, 0w%d)" number)
       (List.map reported (binders source)))

(* A top-level byte string of the bytes [hex]. *)
let byte_string name hex =
  let bytes = List.init (String.length hex / 2) (fun i -> String.sub hex (2 * i) 2) in
  Printf.sprintf "val %s = Bytes.buildHeap <<%s>>\n" name
    (String.concat ", " (List.map (fun byte -> "0x" ^ byte ^ ":u8") bytes))

let literal_text value =
  if String.starts_with ~prefix:"-" value then "~" ^ String.sub value 1 (String.length value - 1)
  else value

(* The bit-syntax specification's parse inputs, read as whole values: the
   records of bit_vectors.txt, grouped by layout and names in scope, each
   group one program that matches every input of the group with the
   layout and a last [_]. *)
let spec_programs text =
  let records =
    let lines = String.split_on_char '\n' text in
    let step (records, current) line =
      match (current, line) with
      | None, "" -> (records, None)
      | None, _ -> (records, Some [ line ])
      | Some lines, "end" -> (List.rev lines :: records, None)
      | Some lines, _ -> (records, Some (line :: lines))
    in
    List.rev (fst (List.fold_left step ([], None) lines))
  in
  let words line = String.split_on_char ' ' line in
  let lines_of record key =
    List.filter_map
      (fun line -> match words line with first :: rest when first = key -> Some rest | _ -> None)
      record
  in
  let one record key =
    match lines_of record key with [ rest ] -> rest | _ -> failwith ("bit vectors: not one " ^ key)
  in
  let inputs =
    List.filter (fun record -> match record with first :: _ -> String.starts_with ~prefix:"input " first | [] -> false) records
  in
  let key record =
    ( one record "subject",
      String.concat " " (one record "source"),
      lines_of record "variable",
      lines_of record "constant" )
  in
  let groups =
    List.fold_left
      (fun groups record ->
        let k = key record in
        match List.assoc_opt k groups with
        | Some members -> (k, record :: members) :: List.remove_assoc k groups
        | None -> (k, [ record ]) :: groups)
      [] inputs
  in
  List.mapi
    (fun index ((subject, source, variables, constants), members) ->
      let members = List.rev members in
      let subject = String.concat " " subject in
      let bytes = subject = "bytes" in
      let owners =
        List.mapi
          (fun i record ->
            match one record "owner" with
            | [ hex; at; length ] ->
                let hex = if hex = "-" then "" else hex in
                let owner = Printf.sprintf "owner%d" i in
                let at = int_of_string at and length = int_of_string length in
                let view =
                  if at = 0 && length = 4 * String.length hex && bytes then owner
                  else Printf.sprintf "view%d %s" i owner
                in
                (* The view at [at] of [length] bits; a last clause where a
                   shorter owner leaves the first one unmatched. *)
                let otherwise =
                  if at + length = 0 then "" else if bytes then " | _ => b" else " | <<v:bits>> => v"
                in
                let cut =
                  if bytes then
                    Printf.sprintf
                      "fun view%d (b : bytes) : bytes = case b of <<_:bytes(%d), v:bytes(%d), _:bytes>> => v%s\n"
                      i (at / 8) (length / 8) otherwise
                  else
                    Printf.sprintf
                      "fun view%d (b : bytes) : bits = case b of <<_:bits(%d), v:bits(%d), _:bits>> => v%s\n"
                      i at length otherwise
                in
                let given =
                  List.map
                    (function
                      | [ name; _ ] -> (
                          match List.assoc_opt name (List.map (function [ n; v ] -> (n, v) | _ -> ("", "")) (lines_of record "given")) with
                          | Some value -> literal_text value
                          | None -> failwith ("bit vectors: no value given for " ^ name))
                      | _ -> failwith "bit vectors: a variable line")
                    variables
                in
                (byte_string owner hex ^ cut, String.concat ", " (view :: given))
            | _ -> failwith "bit vectors: an owner line")
          members
      in
      let constant = function
        | [ name; ty; value ] -> Printf.sprintf "val %s : %s = %s\n" name ty (literal_text value)
        | _ -> failwith "bit vectors: a constant line"
      in
      let parameter = function
        | [ name; ty ] -> Printf.sprintf ", %s : %s" name ty
        | _ -> failwith "bit vectors: a variable line"
      in
      let text =
        String.concat "" (List.map constant constants)
        ^ String.concat "" (List.map fst owners)
        ^ digests
        ^ Printf.sprintf "fun the_test (s : %s%s) =\n  case s of %s%s\n" subject
            (String.concat "" (List.map parameter variables))
            (clause 1 source)
            (* A layout of one field that takes the rest matches every subject. *)
            (match segments source with
             | [ only ] when String.ends_with ~suffix:":bytes" only || String.ends_with ~suffix:":bits" only -> ""
             | _ -> "\n  | _ => 0")
        ^ Printf.sprintf "fun main () = combine ([%s], 0)\n"
            (String.concat ", " (List.map (fun (_, args) -> "the_test (" ^ args ^ ")") owners))
      in
      (Printf.sprintf "bit vectors %d: %s over %s" index source subject, text))
    (List.rev groups)

(* The telemetry header, a frame of it, and anything else, as a match. *)
let telemetry_match =
  [ "<<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>>";
    "<<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, rest:bytes>>";
    "<<0xA7:u8, v:u3, _:bits>>" ]

(* The telemetry vectors and every prefix of each, each in an owner of
   its own that ends where it ends, matched as whole values: one program
   whose [main] lists the result over each. *)
let telemetry_program text =
  let frames =
    List.filter_map
      (fun line ->
        match String.split_on_char '=' line with
        | [ left; _ ] when String.starts_with ~prefix:"frame " left ->
            Some
              (String.concat ""
                 (List.filter (fun w -> w <> "" && w <> "frame") (String.split_on_char ' ' left)))
        | _ -> None)
      (String.split_on_char '\n' text)
  in
  let prefixes =
    List.concat_map
      (fun hex -> List.init ((String.length hex / 2) + 1) (fun n -> String.sub hex 0 (2 * n)))
      frames
  in
  let owners = List.mapi (fun i hex -> byte_string (Printf.sprintf "frame%d" i) hex) prefixes in
  let text =
    String.concat "" owners ^ digests
    ^ Printf.sprintf "fun telemetry (s : bytes) =\n  case s of %s\n  | _ => 0\n"
        (String.concat "\n  | " (List.mapi (fun i source -> clause (i + 1) source) telemetry_match))
    ^ Printf.sprintf "fun main () = combine ([%s], 0)\n"
        (String.concat ", " (List.mapi (fun i _ -> Printf.sprintf "telemetry frame%d" i) prefixes))
  in
  (List.length frames, List.length prefixes, text)

(* A program that matches each of [subjects], the hexadecimal text of a
   byte string's bytes, with the clauses [sources] and a last [_];
   [parameters] and [arguments] add to the function's parameters, as
   pins name them. *)
let matching ?(parameters = "") ?(arguments = []) sources subjects =
  let owners = List.mapi (fun i hex -> byte_string (Printf.sprintf "subject%d" i) hex) subjects in
  String.concat "" owners ^ digests
  ^ Printf.sprintf "fun f (s : bytes%s) =\n  case s of %s\n  | _ => 0\n" parameters
      (String.concat "\n  | " (List.mapi (fun i source -> clause (i + 1) source) sources))
  ^ Printf.sprintf "fun main () = combine ([%s], 0)\n"
      (String.concat ", "
         (List.concat_map
            (fun i ->
              match arguments with
              | [] -> [ Printf.sprintf "f subject%d" i ]
              | _ -> List.map (fun argument -> Printf.sprintf "f (subject%d, %s)" i argument) arguments)
            (List.init (List.length subjects) Fun.id)))

let field_programs =
  let little_endian =
    List.map (fun n -> Printf.sprintf "<<h:u8, t:u%dle>>" n) [ 16; 24; 32; 40; 48; 56; 64 ]
  in
  [ ( "a field a short subject does not hold",
      matching [ "<<0:u8, r:bytes>>"; "<<a:u8, b:u8>>" ] [ "05"; "00"; "0506"; "" ] );
    ( "a pin and a run of literals",
      matching ~parameters:", p : u8" ~arguments:[ "0w0"; "0w1"; "0w2" ]
        [ "<<^p:u8, r:bytes>>"; "<<1:u8, 2:u8, r:bytes>>" ]
        [ "0102"; "0202"; "0103" ] );
    ( "a pin outside its field's range",
      matching ~parameters:", p : u8" ~arguments:[ "0w8"; "0w0"; "0w7" ]
        [ "<<0:u5, ^p:u3>>" ] [ "00"; "07"; "08" ] );
    ( "a signed pin and signed literals",
      matching ~parameters:", q : i8" ~arguments:[ "~4"; "3"; "~5"; "4" ]
        [ "<<1:u5, ^q:i3>>"; "<<~1:i4, ^q:i4>>" ] [ "0C"; "0B"; "FC"; "F3" ] );
    ( "signed fields and byte orders",
      matching
        [ "<<x:i3, y:u5>>"; "<<a:u8, x:i40, b:u8>>" ]
        [ "E0"; "60"; "AB8000000001CD"; "AB0000000080CD"; "AB7FFFFFFFFFCD" ] );
    ( "a signed little-endian field across words",
      matching [ "<<a:u8, x:i40le, b:u8>>" ] [ "AB8000000001CD"; "AB0000000080CD"; "AB7FFFFFFFFFCD" ] );
    ( "little-endian fields after a full byte",
      matching (little_endian @ [ "<<a:u8, b:u8le>>" ])
        [ "FF0102"; "FF010203"; "FF01020304"; "FF0102030405"; "FF010203040506";
          "FF01020304050607"; "FF0102030405060708"; "FFFE" ] );
    ( "one-byte fields in either byte order",
      matching [ "<<a:u8, b:i8le>>"; "<<h:u8, t:i16le>>" ] [ "ABCD"; "ABFF"; "FFFEFF"; "FF0180" ] );
    ( "64-bit fields at bit 1",
      matching [ "<<_:u1, x:u64, _:u7>>"; "<<_:u1, x:i64, _:bits>>" ]
        [ "FFFFFFFFFFFFFFFFFF"; "C000000000000000017F"; "80000000000000000080" ] );
    ( "a window over a field without a value",
      matching [ "<<a:u8, body:bytes(4), b:u8>>"; "<<a:u8, _:pad(12), b:u4, c:u16>>" ]
        [ "010203040506"; "0102030405" ] );
    ( "sizes read from the input with a max",
      matching
        [ "<<n:u8, p:bytes(n max 4), r:bytes>>"; "<<n:u8, p:bytes(n max 8), r:bytes>>" ]
        [ "06010203040506"; "02AABB"; "09"; "" ] );
    ( "sizes in arithmetic of several binders",
      matching
        [ "<<a:u8, b:u8, p:bytes((a * b - 1) max 3), q:bits(a), r:u8>>";
          "<<w:u32, h:bits(w), p:bytes(w)>>" ]
        [ "0102AA01"; "0202AABBCC40FF"; "00000001AA"; "FFFFFFFF00"; "0000000080FF" ] ) ]

(* [n] hexadecimal zero digits. *)
let zeros n = String.make n '0'

(* Sizes that read wide binders and constants, pins of top-level values,
   start checks after a width read from the input, and windows far from
   their base. *)
let place_programs =
  [ ( "sizes read from wide binders",
      matching
        [ "<<n:u64, p:bits(n), r:bits>>"; "<<n:i64, p:bits(n), r:bits>>"; "<<n:u32, p:bytes(n), r:bytes>>" ]
        [ "0000000000000004F0"; "FFFFFFFFFFFFFFFF00"; "000000007FFFFFFFFF"; "000000008000000000";
          "0000000102AA"; "80000000"; "FFFFFFFF00" ] );
    ( "sizes that divide",
      matching
        [ "<<a:u8, p:bits(16 div a), r:bits>>"; "<<a:i8, p:bits(a mod 3), r:bits>>";
          "<<a:u32, p:bits(a * a), r:bits>>" ]
        [ "00FFFF"; "08FFFF"; "FDFF"; "0000FFFF00"; "FFFFFFFF"; "00010000" ] );
    ( "sizes that read constants",
      "val K = 3\nval Big : i64 = 3000000000\nval Neg : i8 = ~1\nval Huge : u64 = 0w18446744073709551615\n"
      ^ matching
          [ "<<n:u8, p:bits(n * K), r:bits>>"; "<<n:u8, p:bits(n + Big)>>"; "<<n:u8, p:bits(Huge - n)>>";
            "<<n:u8, p:bits(Neg + n), r:bits>>" ]
          [ "02FF"; "01FF"; "00" ] );
    ( "pins of top-level values",
      "val P : u8 = 0w7\nval Q : i16 = ~2\nval W : u16 = 0w300\nval W2 : u16 = 0w600\n"
      ^ matching
          [ "<<^W2:u9, r:bits>>"; "<<^P:u8, x:u8>>"; "<<^Q:i16le, r:bytes>>"; "<<^Q:i16, r:bytes>>";
            "<<^W:u9, r:bits>>" ]
          [ "0701"; "FEFF"; "FFFE"; "9600"; "0801"; "9601"; "2C00" ] );
    ( "start checks after a width read from the input",
      matching
        [ "<<n:u8, p:bits(n), x:u16le, r:bits>>"; "<<n:u8, p:bits(n), q:bytes(1), r:bits>>";
          "<<n:u8, p:bits(n), r:bits>>" ]
        [ "08AABBCC"; "04ABBCC0"; "0CABBCC0DD" ] );
    ( "windows far from their base",
      matching
        [ "<<_:bytes(200), x:u16, r:bytes>>"; "<<n:u8, p:bytes(n), _:bytes(130), x:u8, y:u16le>>" ]
        [ zeros 400 ^ "1234"; "01AA" ^ zeros 260 ^ "770102"; "00" ^ zeros 260 ^ "770102" ] );
    ( "a window at a displacement after a width read from the input",
      matching
        [ "<<n:u8, p:bytes(n), _:u8, x:u8, y:u4, z:i4>>"; "<<n:u8, p:bits(n), _:u3, x:u8, r:bits>>" ]
        [ "02AABBCCDDEF"; "00CCDDEF"; "03AABBCCDD"; "0512345678" ] ) ]

(* Bit patterns where a match puts them: two subjects of one rule, a
   constructor's payload, the clauses of a fun and of a fn, a pin of an
   enclosing rule's binder, rules with guards, a pin a closure captures,
   and a pin of a generalized local value. *)
let pattern_programs =
  [ ( "bit patterns in every place a pattern stands",
      "val s1 = Bytes.buildHeap <<0x01:u8, 0x02:u8>>\nval s2 = Bytes.buildHeap <<0x02:u8, 0x05:u8>>\n\
       val s3 = Bytes.buildHeap <<0x07:u8>>\nval s4 = Bytes.buildHeap <<0x01:u8, 0x01:u8>>\n"
      ^ digests
      ^ "fun two (a : bytes, b : bytes) = case (a, b) of (<<1:u8, x:u8>>, <<2:u8, y:u8, r:bytes>>) => \
         U8.toInt x * 10 + U8.toInt y | (<<x:u8, _:bytes>>, <<y:u8>>) => 100 + U8.toInt x + U8.toInt y | _ => 0\n\
         fun opt (ob : bytes option) = case ob of SOME <<1:u8, x:u8>> => U8.toInt x | SOME <<x:u8, y:i8>> \
         => 1000 + I8.toInt y | SOME _ => 2 | NONE => 3\n\
         fun clauses (<<0:u8>> : bytes) = 1 | clauses <<n:u8, p:bytes(n), r:bytes>> = 10 + U8.toInt n | clauses _ = 0\n\
         val g = fn (<<1:u8, x:u8>> : bytes) => U8.toInt x | _ => 5\n\
         fun nested (s : bytes) = case s of <<a:u8, r:bytes>> => (case r of <<^a:u8, _:bytes>> => 1 | _ => 2) | _ => 0\n\
         fun guarded (s : bytes) = case s of <<a:u8, b:u8>> if a = b => 1 | <<a:u8, b:u8>> if U8.toInt a < 2 \
         => U8.toInt b | _ => 0\n\
         fun captured (s : bytes, k : u8) = let val h = fn (c : bytes) => (case c of <<^k:u8, _:bytes>> => 1 \
         | _ => 0) in h s end\n\
         fun main () = combine ([two (s1, s2), two (s3, s3), two (s2, s3), opt (SOME s1), opt (SOME s2), \
         opt (SOME s3), opt NONE, clauses s1, clauses s2, clauses s3, g s1, g s3, nested s1, nested s4, \
         guarded s1, guarded s2, guarded s4, captured (s1, 0w1), captured (s1, 0w2)], 0)\n" );
    ( "a pin of a generalized local value",
      "val s = Bytes.buildHeap <<0x03:u8>>\nfun f (b : bytes) =\n\
      \  let val (k, id) = (0w3 : u8, fn x => x) in\n\
      \    case b of <<^k:u8>> => id 1 | _ => 0\n\
      \  end\nfun main () = f s\n" ) ]

let written_programs = field_programs @ place_programs @ pattern_programs
