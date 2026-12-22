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

(* One of the specification's inputs: the [length] bits from [at] of the
   bytes [hex], and the values of the names in scope. *)
type spec_input = { hex : string; at : int; length : int; given : string list }

(* The inputs of one layout, with the names in scope around it. *)
type spec_group = {
  subject : string;
  source : string;
  variables : (string * string) list;
  constants : (string * string * string) list;
  inputs : spec_input list;
}

(* The parse inputs of bit_vectors.txt, grouped by layout and names in
   scope. *)
let spec_groups text =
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
  List.rev_map
    (fun ((subject, source, variables, constants), members) ->
      let variables =
        List.map
          (function [ name; ty ] -> (name, ty) | _ -> failwith "bit vectors: a variable line")
          variables
      in
      let input record =
        let values =
          List.map (function [ n; v ] -> (n, v) | _ -> ("", "")) (lines_of record "given")
        in
        let given (name, _) =
          match List.assoc_opt name values with
          | Some value -> literal_text value
          | None -> failwith ("bit vectors: no value given for " ^ name)
        in
        match one record "owner" with
        | [ hex; at; length ] ->
            { hex = (if hex = "-" then "" else hex);
              at = int_of_string at;
              length = int_of_string length;
              given = List.map given variables }
        | _ -> failwith "bit vectors: an owner line"
      in
      { subject = String.concat " " subject;
        source;
        variables;
        constants =
          List.map
            (function
              | [ name; ty; value ] -> (name, ty, literal_text value)
              | _ -> failwith "bit vectors: a constant line")
            constants;
        inputs = List.rev_map input members })
    groups

let constant_text (name, ty, value) = Printf.sprintf "val %s : %s = %s\n" name ty value

let parameter_text (name, ty) = Printf.sprintf ", %s : %s" name ty

(* The specification's parse inputs, read as whole values: each group one
   program that matches every input of the group with the layout and a
   last [_]. *)
let spec_programs text =
  List.mapi
    (fun index { subject; source; variables; constants; inputs } ->
      let bytes = subject = "bytes" in
      let owners =
        List.mapi
          (fun i { hex; at; length; given } ->
                let owner = Printf.sprintf "owner%d" i in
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
                (byte_string owner hex ^ cut, String.concat ", " (view :: given)))
          inputs
      in
      let text =
        String.concat "" (List.map constant_text constants)
        ^ String.concat "" (List.map fst owners)
        ^ digests
        ^ Printf.sprintf "fun the_test (s : %s%s) =\n  case s of %s%s\n" subject
            (String.concat "" (List.map parameter_text variables))
            (clause 1 source)
            (* A layout of one field that takes the rest matches every subject. *)
            (match segments source with
             | [ only ] when String.ends_with ~suffix:":bytes" only || String.ends_with ~suffix:":bits" only -> ""
             | _ -> "\n  | _ => 0")
        ^ Printf.sprintf "fun main () = combine ([%s], 0)\n"
            (String.concat ", " (List.map (fun (_, args) -> "the_test (" ^ args ^ ")") owners))
      in
      (Printf.sprintf "bit vectors %d: %s over %s" index source subject, text))
    (spec_groups text)

(* Parse forms *)

(* What a parse gives, as an [int]: which arm ran, its count, the reason
   and every binder of the layout. *)
let parse_arms source =
  let bound =
    List.fold_left
      (fun h value -> Printf.sprintf "mix (%s, %s)" h value)
      "mix (11, U64.fromInt used_)"
      (List.map reported (binders source))
  in
  Printf.sprintf
    "%s of\n\
    \    Done used_ => %s\n\
    \  | Need k_ => mix (12, U64.fromInt k_)\n\
    \  | Bad (reason_, offset_) =>\n\
    \      mix (case reason_ of Parse.Literal => 13 | Parse.Length => 14 | Parse.Alignment => 15,\n\
    \           U64.fromInt offset_)"
    source bound

let bits_of_hex hex =
  String.concat ""
    (List.init (String.length hex) (fun i ->
         let digit = int_of_string ("0x" ^ String.sub hex i 1) in
         String.init 4 (fun b -> if digit land (8 lsr b) <> 0 then '1' else '0')))

(* The bytes of the text of bits [bits], its last byte filled with ones,
   which are no bits of any subject cut from it. *)
let hex_of_bits bits =
  let filled = bits ^ String.make ((8 - (String.length bits mod 8)) mod 8) '1' in
  String.concat ""
    (List.init (String.length filled / 8) (fun i ->
         Printf.sprintf "%02X" (int_of_string ("0b" ^ String.sub filled (8 * i) 8))))

(* [main] combining the results of [calls], a few in each function, so
   that no frame holds them all. *)
let main_of calls =
  let rec parts k calls =
    match calls with
    | [] -> Printf.sprintf "fun main () = %s\n" (List.fold_left (fun h i -> Printf.sprintf "part%d (%s)" i h) "0" (List.init k Fun.id))
    | _ :: _ ->
        let now = List.filteri (fun i _ -> i < 8) calls in
        Printf.sprintf "fun part%d h = combine ([%s], h)\n" k (String.concat ", " now)
        ^ parts (k + 1) (List.filteri (fun i _ -> i >= 8) calls)
  in
  parts 0 calls

(* A program that parses with the layout [source] each of [inputs], the
   bits of a subject with what its function takes besides, each subject in
   an owner of its own whose last byte is the subject's last: a load that
   passes the subject by a byte faults.  A subject of [bits] follows its
   own length in its owner, so it starts at bit 16. *)
let parsing ?(constants = []) ?(variables = []) ~subject source inputs =
  let owner i (bits, _) =
    let name = Printf.sprintf "subject%d" i in
    if subject = "bytes" then byte_string name (hex_of_bits bits)
    else byte_string name (Printf.sprintf "%04X" (String.length bits) ^ hex_of_bits bits)
  in
  let call i (_, given) =
    let view = if subject = "bytes" then Printf.sprintf "subject%d" i else Printf.sprintf "cut subject%d" i in
    Printf.sprintf "f (%s)" (String.concat ", " (view :: given))
  in
  String.concat "" (List.map constant_text constants)
  ^ String.concat "" (List.mapi owner inputs)
  ^ digests
  ^ "fun cut (b : bytes) : bits = case b of <<n:u16, v:bits(n), _:bits>> => v | <<v:bits>> => v\n"
  ^ Printf.sprintf "fun f (s : %s%s) =\n  parse s with %s\n" subject
      (String.concat "" (List.map parameter_text variables))
      (parse_arms source)
  ^ main_of (List.mapi call inputs)

(* Every prefix of the text of bits [bits], in steps of [step]. *)
let prefixes ~step bits =
  List.init ((String.length bits / step) + 1) (fun n -> String.sub bits 0 (n * step))

(* [bytes] fields as [bits] fields of the same bits, in the text of a
   layout whose [bytes] sizes have no [max] and no name but binders. *)
let as_bits source =
  let segment text =
    match String.index_opt text ':' with
    | Some colon when String.starts_with ~prefix:"bytes" (String.sub text (colon + 1) (String.length text - colon - 1)) -> (
        let term = String.sub text 0 colon in
        match String.index_opt text '(' with
        | None -> term ^ ":bits"
        | Some opened ->
            Printf.sprintf "%s:bits(8 * %s)" term
              (String.sub text opened (String.length text - opened)))
    | Some _ | None -> text
  in
  "<<" ^ String.concat ", " (List.map segment (segments source)) ^ ">>"

let has_max source =
  List.exists (fun word -> word = "max") (String.split_on_char ' ' source)

(* The specification's parse inputs as parses: each group one program that
   parses every prefix of every input, a [bytes] subject cut at every byte
   and, under the layout written for [bits], at every bit. *)
let spec_parses text =
  List.concat
    (List.mapi
       (fun index { subject; source; variables; constants; inputs } ->
         let program ~subject ~step source =
           let cut { hex; at; length; given } =
             List.map
               (fun bits -> (bits, given))
               (prefixes ~step (String.sub (bits_of_hex hex) at length))
           in
           let inputs = List.sort_uniq compare (List.concat_map cut inputs) in
           ( Printf.sprintf "parse %d: %s over %s" index source subject,
             parsing ~constants ~variables ~subject source inputs )
         in
         if subject = "bytes" then
           program ~subject ~step:8 source
           :: (if has_max source then [] else [ program ~subject:"bits" ~step:1 (as_bits source) ])
         else [ program ~subject ~step:1 source ])
       (spec_groups text))


(* The telemetry frames as parses: every prefix of each at every byte, and
   under the layout written for [bits] at every bit. *)
let telemetry_parses text =
  let frames =
    List.filter_map
      (fun line ->
        match String.split_on_char '=' line with
        | [ left; _ ] when String.starts_with ~prefix:"frame " left ->
            Some
              (bits_of_hex
                 (String.concat ""
                    (List.filter (fun w -> w <> "" && w <> "frame") (String.split_on_char ' ' left))))
        | _ -> None)
      (String.split_on_char '\n' text)
  in
  let program ~subject ~step source =
    let inputs = List.sort_uniq compare (List.concat_map (prefixes ~step) frames) in
    ( "the telemetry frame parsed over " ^ subject,
      parsing ~subject source (List.map (fun bits -> (bits, [])) inputs) )
  in
  [ program ~subject:"bytes" ~step:8
      "<<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bytes(n max 512)>>";
    program ~subject:"bits" ~step:1
      "<<0xA7:u8, 1:u3, flags:u5, n:u16, t:i16le, body:bits(8 * n max 4096)>>" ]

(* Parses of every prefix of inputs written by hand: over [bits] cut at
   every bit, over [bytes] at every byte. *)
let written_parses =
  let parses ?variables ?(arguments = [ [] ]) ~subject name source hexes =
    let step = if subject = "bytes" then 8 else 1 in
    let cuts = List.concat_map (fun hex -> prefixes ~step (bits_of_hex hex)) hexes in
    let inputs =
      List.concat_map
        (fun bits -> List.map (fun given -> (bits, given)) arguments)
        (List.sort_uniq compare cuts)
    in
    (Printf.sprintf "%s: %s" name source, parsing ?variables ~subject source inputs)
  in
  let bits = "bits" and bytes = "bytes" in
  [ parses ~subject:bits "a layout of no field" "<<>>" [ "80" ];
    parses ~subject:bits "a layout of a rest alone" "<<r:bits>>" [ "A5" ];
    parses ~subject:bytes "a rest after a field" "<<a:u8, r:bytes>>" [ "A5C301" ];
    parses ~subject:bits "a run of literals" "<<1:u8, 2:u8, 3:u8, r:u4>>"
      [ "01020370"; "01020450"; "01040370"; "05020370"; "010900FF" ];
    parses ~subject:bits "a run with pins inside and outside their fields"
      ~variables:[ ("p", "u8"); ("q", "i8") ]
      ~arguments:[ [ "0w5"; "~4" ]; [ "0w8"; "~4" ]; [ "0w5"; "4" ]; [ "0w9"; "~5" ] ]
      "<<1:u5, ^p:u3, ^q:i3, 1:u5, x:u8>>" [ "0D81AA"; "0C81AA"; "0D61AA"; "1D81AA" ];
    parses ~subject:bits "several lengths before what they size"
      "<<a:u4, b:u4, c:u4, x:bits(a), 1:u2, y:bits(b), z:bits(c), 5:u3>>"
      [ "324F5D70"; "324F1BA8"; "0006A0"; "00069FFF"; "5550FFFFFFFF" ];
    parses ~subject:bits "a literal after a length whose end passes int"
      "<<n:u32, 7:u8, p:bits(n), q:bits(n), 3:u8>>"
      [ "7FFFFFFF07"; "7FFFFFFF08"; "3FFFFFFF07AA"; "3FFFFFF007AA"; "3FFFFFF006AA"; "000000040712" ^ "03"; "000000040755" ^ "04" ];
    parses ~subject:bytes "a size of negative factors whose end passes int"
      "<<n:u8, m:u8, p:bytes((n + ~16384) * (m + ~16384)), r:bytes>>"
      [ "0000"; "FFFF" ];
    parses ~subject:bits "an end past int before a start off its byte"
      "<<n:u32, m:u8, p:bits(n), x:u16le, y:u8>>"
      [ "7FFFFFFF0011"; "7FFFFFD10011"; "7FFFFFD00011"; "7FFFFF000011"; "0000000800AA010203"; "0000000700AA010203" ];
    parses ~subject:bytes "starts after widths of two lengths"
      "<<n:u8, m:u8, p:bits(n), b:bytes(m), _:pad(n), x:u16le, c:bytes(1), r:bytes>>"
      [ "0801AABBCC010203DD"; "0401AABBCC010203DD"; "1000AAAAAAAA010203"; "0002AABB010203" ];
    parses ~subject:bits "sizes in arithmetic with a max"
      "<<a:u4, b:i4, p:bits(a * b - 1 max 6), q:bits(12 div a), 2:u2>>"
      [ "12FFFFC0"; "1FAAAA"; "32B7D2"; "33FFFF"; "00FF"; "21A9FF"; "C1FFF8" ];
    parses ~subject:bits "a 64-bit field and a window after a view"
      "<<_:u1, x:u64, n:u7, p:bits(n), a:u3, _:u9, b:u24le, 1:u1>>"
      [ "FFFFFFFFFFFFFFFF846ABC12345680"; "7FFFFFFFFFFFFFFF046ABC12345600"; "0123456789ABCDEF866ABC12345680" ] ]

(* Parses of random layouts over every prefix of random inputs, each drawn
   so that most of its literals and starts pass; the same every time. *)
let random_parses =
  let state = Random.State.make [| 74 |] in
  let draw n = Random.State.int state n in
  let random_bits n = String.init n (fun _ -> if draw 2 = 0 then '0' else '1') in
  let binary value width =
    String.init width (fun i -> if (value lsr (width - 1 - i)) land 1 = 1 then '1' else '0')
  in
  let value bits = if bits = "" then 0 else int_of_string ("0b" ^ bits) in
  (* A field: its text, given the binders before it that a size can read,
     the binder it adds, and its bits in an input. *)
  let field j names =
    let name = Printf.sprintf "v%d" j in
    let width = 1 + draw 5 in
    let sized format size_text size =
      ( Printf.sprintf "%s:%s(%s)" (if format = "pad" then "_" else name) format size_text,
        None,
        fun values -> random_bits (Int.max 0 (Int.min 40 (size values))) )
    in
    match draw 10 with
    | 0 | 1 ->
        let literal = draw (1 lsl width) in
        ( Printf.sprintf "%d:u%d" literal width,
          None,
          fun _ -> if draw 8 = 0 then random_bits width else binary literal width )
    | 2 | 3 | 4 ->
        (Printf.sprintf "%s:u%d" name width, Some name, fun _ -> random_bits width)
    | 5 -> (Printf.sprintf "_:u%d" width, None, fun _ -> random_bits width)
    | 6 | 7 | 8 when names <> [] -> (
        let read = List.nth names (draw (List.length names)) in
        let of_read f values = f (List.assoc read values) in
        let format = if draw 3 = 0 then "pad" else "bits" in
        match draw 5 with
        | 0 -> sized format (read ^ " max 9") (of_read Fun.id)
        | 1 -> sized format (Printf.sprintf "(%s - 2)" read) (of_read (fun v -> v - 2))
        | 2 -> sized format (Printf.sprintf "(2 * %s)" read) (of_read (fun v -> 2 * v))
        | 3 ->
            let other = List.nth names (draw (List.length names)) in
            sized format
              (Printf.sprintf "(%s + %s)" read other)
              (fun values -> List.assoc read values + List.assoc other values)
        | _ -> sized format read (of_read Fun.id))
    | _ -> sized "bits" (string_of_int width) (fun _ -> width)
  in
  let program index =
    let count = 3 + draw 6 in
    let rec layout j names =
      if j = count then []
      else
        let ((_, bound, _) as field) = field j names in
        field :: layout (j + 1) (Option.to_list bound @ names)
    in
    let fields = layout 0 [] in
    let texts = List.map (fun (text, _, _) -> text) fields in
    let texts = if draw 4 = 0 then texts @ [ "rest:bits" ] else texts in
    let input () =
      let step (bits, values) (_, bound, made) =
        let own = made values in
        (bits ^ own, match bound with Some name -> (name, value own) :: values | None -> values)
      in
      fst (List.fold_left step ("", []) fields) ^ random_bits (draw 3)
    in
    let source = "<<" ^ String.concat ", " texts ^ ">>" in
    let cuts = List.concat_map (fun _ -> prefixes ~step:1 (input ())) [ 1; 2; 3 ] in
    ( Printf.sprintf "random parse %d: %s" index source,
      parsing ~subject:"bits" source
        (List.map (fun bits -> (bits, [])) (List.sort_uniq compare cuts)) )
  in
  List.init 24 program

(* Parse forms where a program puts them: in a function small enough to be
   copied into its callers, in a [fn] given to another function, in a loop
   that waits for what [Need] names, in a region with views of its input,
   inside the arms of another, in a polymorphic function, with a pin a
   closure captures, with arms in another order and names unbound, over a
   subject made in place, and with the reason kept as a value. *)
let parse_form_programs =
  let frames =
    "val s1 = Bytes.buildHeap <<0x01:u8, 0x02:u8, 0xAA:u8, 0xBB:u8, 0x01:u8, 0x00:u8, 0x01:u8, 0x03:u8, 0xCC:u8>>\n\
     val s2 = Bytes.buildHeap <<0x02:u8, 0x05:u8>>\n\
     val s3 = Bytes.buildHeap <<0x01:u8>>\n\
     val s4 = Bytes.buildHeap <<0x01:u8, 0xFF:u8>>\n"
  in
  let number =
    "fun number (r : Parse.failure) = case r of Parse.Literal => 1 | Parse.Length => 2 | Parse.Alignment => 3\n"
  in
  [ ( "a parse in a copied function and in a given fn",
      frames ^ digests ^ number
      ^ "fun tag (b : bytes) = parse b with <<t:u8>> of Done _ => U8.toInt t | Need k => 0 - k | Bad (_, _) => 999\n\
         fun both f (a, b) = f a * 1000 + f b\n\
         fun main () = combine ([tag s1, tag s2, tag s3,\n\
        \  both (fn (b : bytes) => parse b with <<1:u8, n:u8 , p:bytes(n max 9), _:bytes>> of\n\
        \      Bad (r, i) => number r * 100 + i | Done n' => n' + digest_bytes (p, 1) | Need k => k) (s1, s2),\n\
        \  both tag (s2, s4)], 0)\n" );
    ( "a loop over the frames of a stream",
      frames ^ digests ^ number
      ^ "fun frames (b : bytes, h) =\n\
        \  parse b with <<1:u8, n:u8, p:bytes(n max 9)>> of\n\
        \    Done used => (case b of <<_:u8, m:u8, _:bytes(m), rest:bytes>> => frames (rest, digest_bytes (p, h) + used) | _ => ~1)\n\
        \  | Need k => h * 10 + k\n\
        \  | Bad (r, i) => h * 100 + number r * 10 + i\n\
         fun main () =\n\
        \  let val i = ref 0 val h = ref 0 in\n\
        \    while !i < 3 do\n\
        \      (h := (parse s2 with <<a:u8, b:u8, c:u8>> of Done _ => 1 | Need k => !h + k + !i | Bad (_, _) => 2); i := !i + 1);\n\
        \    combine ([!h, frames (s1, 1), frames (s2, 2), frames (s3, 3), frames (s4, 4)], 0)\n\
        \  end\n" );
    ( "a parse in a region, over views, inside an arm of another",
      frames ^ digests ^ number
      ^ "fun inner (b : bytes, k : u8) =\n\
        \  region r limit 512 in\n\
        \    let val c = ref 1 at r\n\
        \        val h = (fn (b : bytes) => (parse b with <<^k:u8, x:u8, v:bytes>> of\n\
        \            Done n => (c := !c + n; digest_bytes (v, U8.toInt x)) | Need n => n + !c | Bad (_, i) => !c - i)) at r\n\
        \    in\n\
        \      (parse b with <<_:u8, body:bytes>> of\n\
        \         Done _ => (parse body with <<n:u8, q:bytes(n), z:u8>> of\n\
        \             Done m => h body + digest_bytes (q, m) + U8.toInt z\n\
        \           | Need m => m + h b | Bad (_, _) => ~1)\n\
        \       | Need _ => 77 | Bad (_, _) => ~2) + !c\n\
        \    end\n\
        \  end\n\
         fun main () = combine ([inner (s1, 0w1), inner (s1, 0w2), inner (s2, 0w2), inner (s3, 0w1), inner (s4, 0w0)], 0)\n" );
    ( "a parse of a polymorphic result, its reason a value",
      frames ^ digests ^ number
      ^ "structure S :> sig type t val x : t val n : t -> int end =\n\
        \  struct type t = Parse.failure val x = Parse.Alignment fun n (r : t) = case r of Parse.Alignment => 5 | _ => 6 end\n\
         val known = [Parse.Length, Parse.Literal]\n\
         fun kept (b : bytes, whole, other) =\n\
        \  parse b with <<t:u8, 5:u8>> of Done _ => (SOME whole, NONE) | Need _ => (NONE, NONE) | Bad (r, _) => (SOME other, SOME r)\n\
         fun value (v, r) =\n\
        \  (case v of SOME x => x | NONE => 40) * 10 + (case r of SOME r => number r | NONE => 0)\n\
         fun main () =\n\
        \  let val (a, r) = kept (s1, (1, 2), (5, 6))\n\
        \  in combine ([value (kept (s1, 1, 2)), value (kept (s2, 1, 2)), value (kept (s3, 1, 2)),\n\
        \    (case a of SOME (x, y) => x * 10 + y | NONE => 9), value (NONE, r)] , 0) * 100 + S.n S.x * 7 + (case known of r :: _ => number r | [] => 0)\n\
        \  end\n" );
    ( "a top-level fn whose parse and match read a pin's variable",
      frames
      ^ "val k : u8 = 0w1\n\
         val fs = [fn (b : bytes) => parse b with <<^k:u8, r:bytes>> of Done n => n | Need n => n | Bad (_, n) => 90 + n,\n\
        \  fn (b : bytes) => (case b of <<^k:u8, r:bytes>> => 5 | _ => 6)]\n\
         fun each (fs : (bytes -> int) list, b, h) = case fs of f :: rest => each (rest, b, h * 100 + f b) | [] => h\n\
         fun main () = each (fs, s1, 0) + each (fs, s2, 0)\n" );
    ( "a parse of a subject that a match gives",
      frames ^ digests
      ^ "fun f (b : bytes, x : int) =\n\
        \  case (b, x) of\n\
        \    (<<n:u8, r:bytes>>, 1) if U8.toInt n < 2 =>\n\
        \      (parse r with <<m:u8, w:bits(m), 1:u1>> of Done used => used + digest_bits (w, x) | Need used => used | Bad (_, used) => used + 50)\n\
        \  | (whole, y) => (parse whole with <<>> of Done n => n + y | Need n => n | Bad (_, n) => n)\n\
         fun main () = combine ([f (s1, 1), f (s2, 1), f (s3, 1), f (s4, 1), f (s1, 7)], 0)\n" ) ]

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
