type vector = { line : string; structure : string; bits : string; text : string }

let line vector = vector.line

let sml_int n = if n < 0 then "~" ^ string_of_int (-n) else string_of_int n

let vector_of line =
  let vector structure bits digits exponent =
    let exponent =
      match int_of_string_opt exponent with
      | Some 0 -> ""
      | Some n -> "E" ^ sml_int n
      | None -> failwith (Printf.sprintf "shortest.txt: cannot read %S" line)
    in
    { line; structure; bits; text = "0." ^ digits ^ exponent }
  in
  match String.split_on_char ' ' line with
  | [ "real"; bits; digits; exponent ] -> vector "Real" bits digits exponent
  | [ "f32"; bits; digits; exponent ] -> vector "F32" bits digits exponent
  | _ -> failwith (Printf.sprintf "shortest.txt: cannot read %S" line)

let vectors text =
  String.split_on_char '\n' text
  |> List.filter (fun line -> line <> "" && line.[0] <> '#')
  |> List.map vector_of

let rec chunks size vectors =
  if List.compare_length_with vectors size <= 0 then [ vectors ]
  else
    List.filteri (fun i _ -> i < size) vectors
    :: chunks size (List.filteri (fun i _ -> i >= size) vectors)

(* The pairs of a text and the expected one, compared in order. *)
let first_wrong pairs =
  "fun first_wrong ([] : (string * string) list, _) = ~1\n\
  \  | first_wrong ((text, expected) :: rest, i) =\n\
  \      if text = expected then first_wrong (rest, i + 1) else i\n\
   fun main () = first_wrong ([\n  "
  ^ String.concat ",\n  " pairs ^ "], 0)\n"

(* The patterns stand in lists, so the text of each float is computed by
   the program and not by its build. *)
let exact_program vectors =
  let of_structure structure ty =
    let held = List.filter (fun vector -> vector.structure = structure) vectors in
    Printf.sprintf
      "val held%s : (%s * string) list = [%s]\n\
       fun wrong%s ([] : (%s * string) list, _) = ~1\n\
      \  | wrong%s ((bits, expected) :: rest, i) =\n\
      \      if %s.fmt StringCvt.EXACT (%s.fromBits bits) = expected then wrong%s (rest, i + 1)\n\
      \      else i\n"
      structure ty
      (String.concat ",\n  "
         (List.map (fun vector -> Printf.sprintf "(0wx%s, \"%s\")" vector.bits vector.text) held))
      structure ty structure structure structure structure
  in
  of_structure "Real" "u64" ^ of_structure "F32" "u32"
  ^ Printf.sprintf
      "fun main () =\n\
      \  let val i = wrongReal (heldReal, 0) in\n\
      \    if i >= 0 then i\n\
      \    else let val i = wrongF32 (heldF32, 0) in if i >= 0 then i + %d else ~1 end\n\
      \  end\n"
      (List.length (List.filter (fun vector -> vector.structure = "Real") vectors))

let fmt structure (form, value, text) =
  Printf.sprintf "(%s.fmt (StringCvt.%s) (%s), \"%s\")" structure form value text

let shown structure (value, text) = Printf.sprintf "(%s.toString (%s), \"%s\")" structure value text

let layout_programs =
  [
    ( "floats by toString",
      first_wrong
        (List.map (shown "Real")
           [
             ("0.0", "0"); ("~0.0", "~0"); ("1.0", "1"); ("~1.5", "~1.5"); ("100.0", "100"); ("1000.0", "1E3");
             ("1200.0", "1200"); ("12000.0", "12000"); ("120000.0", "1.2E5"); ("0.01", "0.01"); ("0.001", "1E~3");
             ("0.0012", "0.0012"); ("~0.00999", "~0.00999"); ("0.00012", "1.2E~4"); ("3.14159265358979", "3.14159265359");
             ("0.9999999999996", "1"); ("Real.fromBits 0wx3FF0000000000001", "1"); ("1E300", "1E300");
             ("~1.23456789012345E~300", "~1.23456789012E~300"); ("123456789012.5", "123456789012");
             ("Real.posInf", "inf"); ("Real.negInf", "~inf"); ("Real.nan", "nan"); ("Real.~ Real.nan", "nan");
             ("F32.toLarge 0.1", "0.10000000149") ]
        @ List.map (shown "F32")
            [
              ("0.1", "0.1"); ("~0.0", "~0"); ("16777216.0", "16777216"); ("F32.maxFinite", "3.4028235E38");
              ("F32.minPos", "1E~45"); ("F32.minNormalPos", "1.1754944E~38"); ("F32.negInf", "~inf"); ("F32.nan", "nan") ]) );
    ( "floats in every form",
      first_wrong
        (List.map (fmt "Real")
           [
             ("EXACT", "0.0", "0.0"); ("EXACT", "~0.0", "~0.0"); ("EXACT", "0.5", "0.5"); ("EXACT", "0.05", "0.5E~1");
             ("EXACT", "~Real.maxFinite", "~0.17976931348623157E309"); ("EXACT", "Real.minPos", "0.5E~323");
             ("EXACT", "~2.2250738585072014E~308", "~0.22250738585072014E~307"); ("EXACT", "Real.posInf", "inf");
             ("SCI NONE", "0.0", "0.000000E0"); ("SCI NONE", "~1234.5", "~1.234500E3"); ("SCI (SOME 0)", "~0.0", "~0E0");
             ("SCI (SOME 0)", "9.5", "9E0"); ("SCI (SOME 0)", "9.51", "1E1"); ("SCI (SOME 2)", "0.0099951", "1.00E~2");
             ("SCI (SOME 20)", "0.1", "1.00000000000000000000E~1"); ("SCI (SOME 1)", "1.25", "1.2E0");
             ("FIX NONE", "0.0", "0.000000"); ("FIX (SOME 0)", "~0.0", "~0"); ("FIX (SOME 0)", "3.5", "3");
             ("FIX (SOME 0)", "0.5", "0"); ("FIX (SOME 0)", "0.51", "1"); ("FIX (SOME 0)", "~0.2", "~0");
             ("FIX (SOME 2)", "0.375", "0.37"); ("FIX (SOME 1)", "99.96", "100.0"); ("FIX (SOME 2)", "0.004", "0.00");
             ("FIX (SOME 2)", "0.006", "0.01"); ("FIX (SOME 2)", "0.0006", "0.00"); ("FIX (SOME 2)", "1200.0", "1200.00");
             ("FIX (SOME 20)", "0.1", "0.10000000000000000000");
             ("FIX (SOME 3)", "~1.5E30", "~1500000000000000000000000000000.000"); ("FIX (SOME 2)", "Real.nan", "nan");
             ("GEN (SOME 1)", "0.00149", "1E~3"); ("GEN (SOME 2)", "0.00149", "0.0015"); ("GEN (SOME 3)", "99.95", "99.9");
             ("GEN (SOME 3)", "99.96", "100"); ("GEN (SOME 1)", "999.0", "1E3"); ("GEN (SOME 2147483647)", "0.3", "0.3") ]
        @ List.map (fmt "F32")
            [
              ("EXACT", "0.1", "0.1"); ("EXACT", "~3.4028235E38", "~0.34028235E39"); ("FIX (SOME 9)", "0.1", "0.100000000");
              ("SCI (SOME 9)", "0.2", "2.000000000E~1"); ("GEN (SOME 4)", "3.14159", "3.142") ]) );
    ( "a float of many places",
      "fun main () =\n\
      \  let val s = Real.fmt (StringCvt.FIX (SOME 1000)) 1E300 in\n\
      \    if size s = 1302 andalso String.substring (s, 0, 2) = \"10\" andalso String.substring (s, 300, 3) = \"0.0\"\n\
      \       andalso List.length (String.fields (fn c => c = #\"0\") s) = 1301 then ~1 else size s\n\
      \  end\n" );
  ]

let past_the_limit =
  List.map
    (fun form ->
      ( "a count above what a text holds: " ^ form,
        Printf.sprintf "fun main () = size (Real.fmt (StringCvt.%s) 0.5)\n" form ))
    [ "SCI (SOME 2147483647)"; "FIX (SOME 2147483647)" ]

let refused_counts =
  List.map
    (fun form ->
      ( "a count refused: " ^ form,
        Printf.sprintf
          "fun held (f : real -> string) = 1\n\
           fun main () = held (Real.fmt (StringCvt.%s))\n" form ))
    [ "SCI (SOME ~1)"; "FIX (SOME ~1)"; "GEN (SOME 0)" ]
