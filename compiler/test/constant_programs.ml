(* Constant_programs: arithmetic with a constant operand, at every integer
   type, which the compiler makes shifts, ands and shorter products of.

   A program takes the numbers of its type one after another, so no stage
   knows them: all of them at 8 bits; at any other width both ends of the
   type, the numbers around 0 and a spread between.  A constant one bit off, a
   quotient rounded the wrong way or a fault lost gives another answer. *)

let value name text : Build_programs.program = { name; text; outcome = Value }
let fault name text : Build_programs.program = { name; text; outcome = Fault }

type number_type = { name : string; signed : bool; bits : int }

let types =
  List.concat_map
    (fun bits ->
      [
        { name = Printf.sprintf "I%d" bits; signed = true; bits };
        { name = Printf.sprintf "U%d" bits; signed = false; bits };
      ])
    [ 8; 16; 32; 64 ]

(* 2^[exponent] as a literal of [t]. *)
let literal t exponent =
  (if t.signed then "" else "0w") ^ Printf.sprintf "%Lu" (Int64.shift_left 1L exponent)

let negative t exponent = "~" ^ literal t exponent

(* The powers of two that [t] holds. *)
let exponents t = List.init (if t.signed then t.bits - 1 else t.bits) Fun.id

(* The [i]th number of [t], for [i] from 0 to 255, cut out of a pattern of 64
   bits: every one at 8 bits, else eight at each end of a signed type, the
   numbers around 0 and a spread over the type. *)
let numbers t =
  let pattern =
    if t.bits = 8 then "n"
    else
      Printf.sprintf
        "if i < 8 then U64.shiftLeft (0w1, 0w%d) + n\n\
        \  else if i < 16 then U64.shiftLeft (0w1, 0w%d) + 0w7 - n\n\
        \  else if i < 48 then n - 0w32\n\
        \  else U64.shiftRight (n * 0w11400714819323198485, 0w%d)"
        (t.bits - 1) (t.bits - 1) (64 - t.bits)
  in
  let cut =
    match (t.signed, t.bits) with
    | false, 64 -> "p"
    | true, 64 -> "I64.fromBits p"
    | false, _ -> t.name ^ ".truncate p"
    | true, _ -> t.name ^ ".truncate (I64.fromBits p)"
  in
  Printf.sprintf
    "fun pattern (i : int, n : u64) = %s\n\
     fun cut (p : u64) = %s\n\
     fun number (i : int) = cut (pattern (i, U64.fromInt i))\n"
    pattern cut

(* What [f] gives of every number, in one hash. *)
let hashed t f =
  Printf.sprintf
    "%sfun f (x : %s) = %s\n\
     fun go (i : int, h : int) = if i > 255 then h else go (i + 1, h * 31 mod 65521 + f (number i))\n\
     fun main () = go (0, 7)\n"
    (numbers t)
    (String.lowercase_ascii t.name)
    f

(* The sum of [results], numbers of [t], each less than 100 and with a
   weight of its own. *)
let summed t results =
  let modulus = if t.signed then "97" else "0w97" in
  String.concat "\n  + "
    (List.mapi
       (fun place result ->
         Printf.sprintf "%d * %s.toInt ((%s) mod %s)" ((place * 7 mod 89) + 1) t.name result modulus)
       results)

let divisions t =
  let infix operator divisor = Printf.sprintf "x %s %s" operator divisor
  and named operation divisor = Printf.sprintf "%s.%s (x, %s)" t.name operation divisor in
  let operations =
    [ ("div", infix "div"); ("mod", infix "mod") ]
    @ if t.signed then [ ("quot", named "quot"); ("rem", named "rem") ] else []
  in
  let each sign literal exponents =
    List.map
      (fun (name, operation) ->
        value
          (Printf.sprintf "every %spower of two under %s, %s" sign name t.name)
          (hashed t
             (summed t (List.map (fun exponent -> operation (literal t exponent)) exponents))))
      operations
  in
  each "" literal (exponents t)
  @
  if t.signed then
    each "negative " negative (List.tl (exponents t))
    @ [
        fault
          (Printf.sprintf "the least number divided by ~1 among powers, %s" t.name)
          (hashed t (summed t [ "x div 2"; "x div ~1" ]));
      ]
  else []

(* Products: every power of two at an unsigned type, whose products wrap; at
   a signed type, factors and divisors on numbers small enough that no
   product overflows. *)
let products t =
  if not t.signed then
    [
      value
        (Printf.sprintf "every power of two as a factor, %s" t.name)
        (hashed t
           (summed t
              (List.concat_map
                 (fun exponent ->
                   let k = literal t exponent in
                   [ "x * " ^ k; k ^ " * x"; Printf.sprintf "x * %s div %s" k k ])
                 (exponents t))));
    ]
  else
    let half = t.bits / 2 in
    let powers = List.sort_uniq compare [ 0; 1; half - 2; half - 1 ] in
    let factors =
      List.concat_map (fun power -> [ literal t power; negative t power ]) powers
      @ [ "3"; "~6"; literal t (half - 2) ^ " * 3" ]
    and divisors =
      List.concat_map (fun power -> [ literal t power; negative t power ]) powers @ [ "3"; "12" ]
    in
    let result (factor, divisor) =
      let product = Printf.sprintf "x div %s * %s" (literal t half) factor in
      [
        Printf.sprintf "%s div %s" product divisor;
        Printf.sprintf "%s mod %s" product divisor;
        Printf.sprintf "%s.quot (%s, %s)" t.name product divisor;
        Printf.sprintf "%s.rem (%s, %s)" t.name product divisor;
      ]
    in
    List.map
      (fun factor ->
        value
          (Printf.sprintf "small numbers times %s, divided, %s" factor t.name)
          (hashed t
             (summed t (List.concat_map (fun divisor -> result (factor, divisor)) divisors))))
      factors
    @ List.map
         (fun (what, body) ->
           fault
             (Printf.sprintf "%s beyond the type, %s" what t.name)
             (hashed t (summed t [ body ])))
         [
           ("twice a number", "x * 2");
           ("a product divided", "x * 4 div 2");
           ( "a product by the least number, divided by ~1",
             Printf.sprintf
               "if x >= 0 andalso x <= 1 then x * %s div ~1 else 1"
               (negative t (t.bits - 1)) );
         ]

(* [body] of the four numbers of [int] from [first] on, which only a loop
   knows. *)
let from first body =
  Printf.sprintf
    "fun f (x : int) = %s\n\
     fun go (i : int, h : int) = if i > 3 then h else go (i + 1, h * 31 mod 65521 + f (%s + i) mod 97)\n\
     fun main () = go (0, 7)\n"
    body first

(* What an [i64] holds and an [int] does not: each body on the last numbers
   that give an [int], and with the first that gives none. *)
let narrowed =
  let scaled factor = Printf.sprintf "Int.fromLarge (Int.toLarge x * %s div 65536)" factor in
  List.concat_map
    (fun (what, body, lowest, highest) ->
      let last = Printf.sprintf "%s - 3" highest in
      [
        value (what ^ " at its low end") (from lowest body);
        value (what ^ " at its high end") (from last body);
        fault (what ^ " below its low end") (from (Printf.sprintf "(%s - 1)" lowest) body);
        fault (what ^ " above its high end") (from (Printf.sprintf "(%s - 2)" highest) body);
      ])
    [
      ("twice a fixed-point number", scaled "131072", "~1073741824", "1073741823");
      ("three times a fixed-point number", scaled "196608", "~715827882", "715827882");
      ("a fixed-point number halved and tripled", scaled "98304", "~1431655765", "1431655765");
      ("eight times a fixed-point number", scaled "(8 * 65536)", "~268435456", "268435455");
      ( "a wide sum of ints", "Int.fromLarge (Int.toLarge x + Int.toLarge (x + 5))", "~1073741826",
        "1073741821" );
      ( "a wide difference of ints",
        "Int.fromLarge (Int.toLarge x - Int.toLarge (~5 - x))", "~1073741826",
        "1073741821" );
      ("a wide square", "Int.fromLarge (Int.toLarge x * Int.toLarge x)", "~46340", "46340");
    ]
  @ [
      value "scaling that cannot leave int"
        (from "~2147483648"
           (String.concat " + "
              (List.map
                 (fun factor -> Printf.sprintf "%s mod 97" (scaled factor))
                 [ "1"; "2"; "3276"; "16384"; "32768"; "65536"; "~32768"; "~1"; "65535" ])));
      value "scaling that cannot leave int, at the high end"
        (from "2147483644"
           (String.concat " + "
              (List.map
                 (fun factor -> Printf.sprintf "%s mod 97" (scaled factor))
                 [ "1"; "2"; "3276"; "16384"; "32768"; "65536"; "~65536"; "~32768"; "~1"; "65535" ])));
    ]

(* A conversion of what a test left one number of the target for: that number
   is a value, and the ones past it a fault. *)
let converted_ends =
  let ends name convert ~least ~greatest =
    let at compare bound =
      Printf.sprintf "if x %s %s then %s else 5" compare bound (convert "x")
    in
    let above =
      match greatest with
      | None -> []
      | Some greatest ->
          [
            value (name ^ ", the greatest alone")
              (from (greatest ^ " - 3") (at ">=" greatest));
            fault (name ^ ", past the greatest")
              (from (greatest ^ " - 2") (at ">=" greatest));
          ]
    in
    value (name ^ ", the least alone") (from least (at "<=" least))
    :: fault (name ^ ", past the least")
         (from (Printf.sprintf "(%s - 1)" least) (at "<=" least))
    :: above
  in
  let through name x = Printf.sprintf "%s.toInt (%s.fromInt %s)" name name x in
  List.concat_map
    (fun (name, least, greatest) ->
      ends ("an int to " ^ name) (through name) ~least ~greatest)
    [
      ("I8", "~128", Some "127");
      ("U8", "0", Some "255");
      ("I16", "~32768", Some "32767");
      ("U16", "0", Some "65535");
      ("U32", "0", None);
      ("U64", "0", None);
    ]
  @ List.concat_map
      (fun (what, body, highest) ->
        let body = Printf.sprintf "if x < 0 then 0 else %s" body in
        [
          value (what ^ " at its end") (from (highest ^ " - 3") body);
          fault (what ^ " past its end") (from (highest ^ " - 2") body);
        ])
      [
        ("twice a u32 to int", "U32.toInt (U32.fromInt x * 0w2)", "1073741823");
        ("three times a u64 to int", "U64.toInt (U64.fromInt x * 0w3)", "715827882");
      ]

let high_words =
  let word = { name = "U64"; signed = false; bits = 64 }
  and number = { name = "I64"; signed = true; bits = 64 } in
  [
    value "the high word of a u64"
      (hashed word
         "U32.toInt (U32.truncate (U64.shiftRight (x, 0w32)) mod 0w97)\n\
         \  + 100 * (U64.toInt (U64.shiftRight (U64.andb (x, 0wx7FFFFFFFFFFFFFFF), 0w32)) mod 89)\n\
         \  + 10000 * U64.toInt (x mod 0w83)");
    value "the 32 bits beside the high word of a u64"
      (hashed word
         "U32.toInt (U32.truncate (U64.shiftRight (x, 0w31)) mod 0w97)\n\
         \  + 100 * U32.toInt (U32.truncate (U64.shiftRight (x, 0w33)) mod 0w89)\n\
         \  + 10000 * U32.toInt (U32.truncate (U64.shiftRight (x, 0w1)) mod 0w83)");
    value "the high word of an i64, and of a widened int"
      (hashed number
         "I64.toInt (x div 4294967296) mod 97\n\
         \  + 100 * (I64.toInt (Int.toLarge (I64.toInt (x mod 1000) - 500) div 4294967296) + 1)");
    fault "a high word that no int holds"
      (hashed word "U64.toInt (U64.shiftRight (x, 0w32)) mod 97");
  ]

let programs =
  List.concat_map divisions types @ List.concat_map products types @ narrowed @ converted_ends
  @ high_words
