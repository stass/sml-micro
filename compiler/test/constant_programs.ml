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

let programs = List.concat_map divisions types
