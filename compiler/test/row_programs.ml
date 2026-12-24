(* The programs of the compare-and-branch and add-constant instructions
   (see the interface).  An answer is a sum weighted by place, so one wrong
   test changes it. *)

type program = { name : string; answer : Program_gen.ty; text : string }

let int : Program_gen.ty = Integer I32

let senses = [ "<"; "<="; ">"; ">="; "="; "<>" ]

(* One bit for each sense that holds of [left] and [right]. *)
let bits left right =
  String.concat " + "
    (List.mapi
       (fun place sense ->
         Printf.sprintf "(if %s %s %s then %d else 0)" left sense right (1 lsl place))
       senses)

let weighted calls =
  String.concat " + "
    (List.mapi (fun place call -> Printf.sprintf "%d * %s" (place + 1) call) calls)

(* Every sense of every pair of [values], slot against slot, and of every
   value against each of [constants], on either side. *)
let tests ty values constants =
  let against = List.mapi (fun place constant -> (Printf.sprintf "c%d" place, constant)) constants in
  let pairs =
    List.concat_map
      (fun x -> List.map (fun y -> Printf.sprintf "slots (%s, %s)" x y) values)
      values
  in
  let calls =
    List.concat_map
      (fun x -> List.map (fun (name, _) -> Printf.sprintf "%s %s" name x) against)
      values
  in
  {
    name = "tests at " ^ ty;
    answer = int;
    text =
      Printf.sprintf "fun slots (x : %s, y : %s) : int = %s\n" ty ty (bits "x" "y")
      ^ String.concat ""
          (List.map
             (fun (name, constant) ->
               Printf.sprintf "fun %s (x : %s) : int = %s + 64 * (%s)\n" name ty
                 (bits "x" constant) (bits constant "x"))
             against)
      ^ Printf.sprintf "fun main () : int = %s\n    + %s\n" (weighted pairs) (weighted calls);
  }

let at_most_words = [ "~1"; "0"; "1"; "15"; "16"; "254"; "255"; "256" ]

let every_type =
  [
    tests "int"
      ([ "~2147483648"; "~2"; "2"; "257"; "2147483647" ] @ at_most_words)
      ([ "~2147483648"; "~2"; "2147483647" ] @ at_most_words);
    tests "i8" [ "~128"; "~1"; "0"; "1"; "126"; "127" ] [ "~128"; "~1"; "0"; "126"; "127" ];
    tests "i16" [ "~32768"; "~1"; "0"; "255"; "32767" ] [ "~32768"; "~1"; "254"; "255"; "32767" ];
    tests "u8" [ "0"; "1"; "127"; "128"; "254"; "255" ] [ "0"; "128"; "254"; "255" ];
    tests "u16" [ "0"; "255"; "256"; "32768"; "65535" ] [ "0"; "254"; "255"; "65535" ];
    tests "u32" [ "0"; "1"; "255"; "2147483647"; "2147483648"; "4294967295" ]
      [ "0"; "1"; "255"; "256"; "2147483648"; "4294967295" ];
    tests "char" [ "#\"\\000\""; "#\"a\""; "#\"\\254\""; "#\"\\255\"" ]
      [ "#\"\\000\""; "#\"a\""; "#\"\\254\""; "#\"\\255\"" ];
    tests "i64" [ "~4294967296"; "~1"; "0"; "1"; "4294967296" ] [ "~1"; "0"; "1"; "4294967296" ];
  ]

(* A switch at [ty] on [keys], searched and in a chain. *)
let switch ty keys values =
  {
    name = Printf.sprintf "a switch on %d keys at %s" (List.length keys) ty;
    answer = int;
    text =
      Printf.sprintf "fun f (x : %s) : int = case x of %s | _ => 99\n" ty
        (String.concat " | "
           (List.mapi (fun place key -> Printf.sprintf "%s => %d" key (place + 1)) keys))
      ^ Printf.sprintf "fun main () : int = %s\n"
          (weighted (List.map (fun value -> Printf.sprintf "f %s" value) (keys @ values)));
  }

let switches =
  [
    switch "int"
      [ "255"; "~1"; "0"; "254"; "256"; "1"; "70000"; "~2147483648"; "2147483647" ]
      [ "2"; "~2"; "253"; "257"; "69999"; "70001"; "~2147483647"; "2147483646" ];
    switch "int" [ "3"; "0"; "7"; "5"; "255" ] [ "~1"; "1"; "4"; "6"; "8"; "254"; "256" ];
    switch "int" [ "0"; "9" ] [ "~1"; "1"; "8"; "10" ];
    switch "u32" [ "0"; "255"; "1"; "2147483648"; "4294967295" ]
      [ "2"; "254"; "256"; "2147483647"; "4294967294" ];
    switch "u32" [ "0"; "255"; "1"; "7" ] [ "2"; "2147483648"; "4294967295" ];
    switch "u8" [ "0"; "128"; "255"; "127"; "1" ] [ "2"; "126"; "129"; "254" ];
    switch "char" [ "#\"a\""; "#\"\\255\""; "#\"\\000\""; "#\"b\"" ] [ "#\"c\""; "#\"\\254\"" ];
    switch "i64" [ "0"; "1"; "4294967296"; "~1" ] [ "4294967297"; "2" ];
    switch "i64" [ "0" ] [ "4294967296"; "1" ];
    {
      name = "a switch on a boxed datatype's tag and an enumeration";
      answer = int;
      text =
        "datatype shape = None | A of int * int | B of int * int * int | C of int * int | \
         D of int * int * int\n\
         datatype color = Red | Green | Blue | Black | White\n\
         fun f (None) = 1 | f (A (a, b)) = a + b | f (B (a, b, c)) = a + b * c\n\
        \  | f (C (a, b)) = a - b\n\
        \  | f (D (a, b, c)) = a * b - c\n\
         fun g Red = 1 | g Green = 20 | g Blue = 300 | g Black = 4000 | g White = 50000\n\
         fun main () = f None + f (A (100, 7)) + 3 * f (B (5, 6, 7)) + 5 * f (C (90, 1))\n\
        \  + 7 * f (D (8, 9, 10))\n\
        \  + g Red + g Green + g Blue + g Black + g White\n";
    };
  ]

let written =
  [
    ( "equalities of floats",
      "val nan = F32.fromBits 0wx7FC00000\n\
       fun same (a : f32, b : f32) = if F32.== (a, b) then 1 else 0\n\
       fun long (a : real, b : real) = if Real.== (a, b) then 1 else 0\n\
       fun main () = same (0.0, ~0.0) + 2 * same (nan, nan) + 4 * same (1.5, 1.5)\n\
      \  + 8 * same (1.5, 2.5)\n\
      \  + 16 * long (0.0, ~0.0) + 32 * long (1.5, 2.5)\n" );
    ( "a call between a comparison and its branch",
      "fun g (n : int) = if n = 0 then 0 else 1 + g (n - 1)\n\
       fun f (x : int, y : int) =\n\
      \  let val below = x < y\n\
      \      val a = g 3\n\
      \      val b = a * a + a\n\
      \  in if below then a + b else a - b end\n\
       fun main () = f (1, 2) + 100 * f (2, 1) + 10000 * f (2, 2)\n" );
    ( "operands live across a collection",
      "fun build (n : int) = if n = 0 then [] else n :: build (n - 1)\n\
       fun sum ([] : int list) = 0 | sum (x :: xs) = x + sum xs\n\
       fun f (x : int, y : int, r : int ref) =\n\
      \  let val below = x < y\n\
      \      val total = sum (build 40)\n\
      \  in if below then total + !r else !r - total end\n\
       fun main () = f (1, 2, ref 5) + 3 * f (2, 1, ref 7)\n" );
    ( "a comparison branched on and also returned",
      "fun f (x : int, y : int) =\n\
      \  let val below = x < y\n\
      \      val a = if below then x * 2 else y * 3\n\
      \  in (a, below) end\n\
       fun g (a, true) = a | g (a, false) = ~a\n\
       fun main () = g (f (1, 2)) + 10 * g (f (5, 4)) + 100 * g (f (4, 4))\n" );
    ( "a comparison branched on twice",
      "fun f (x : int, y : int) =\n\
      \  let val below = x < y\n\
      \      val a = if below then x * 2 else y * 3\n\
      \      val b = if below then a + 1 else a - 1\n\
      \  in a * b end\n\
       fun main () = f (1, 2) + 100 * f (5, 4) + 10000 * f (4, 4)\n" );
    ( "operands reused before the branch",
      "fun f (x : int, y : int) =\n\
      \  let val below = x < y\n\
      \      val a = x * 7\n\
      \      val b = y * 11\n\
      \      val c = a - b\n\
      \  in if below then c * 2 else c * 3 end\n\
       fun main () = f (1, 2) + 100 * f (5, 4) + 10000 * f (4, 4)\n" );
    ( "a field loaded between a comparison and its branch",
      "datatype shape = Point | Box of int * int\n\
       fun f (Point, x : int, y : int) = x - y\n\
      \  | f (Box (a, b), x, y) =\n\
      \      let val z = if x < y then a * 3 else y in z + a - b end\n\
       fun main () = f (Box (7, 1), 1, 2) + 100 * f (Box (8, 3), 5, 4) + 10000 * f (Point, 4, 1)\n" );
    ( "an object matched again within a case, with one for another constructor",
      "datatype t = E | L of int | T of t * int\n\
       fun f (t, n : int) =\n\
      \  case t of\n\
      \    E => 0\n\
      \  | T (_, b) => b\n\
      \  | L a => (case t of E => n | L c => c + n | T (_, b) => a + b)\n\
       fun main () = f (L 3, 1) + 10 * f (T (E, 5), 2) + 100 * f (E, 7)\n" );
    ( "comparisons of two constants",
      "fun below (x : int) = if x < 1000 then 1 else 2\n\
       fun above (x : int) = if x > 7 then 1 else 2\n\
       fun same (x : int, y : int) = if x = y then 1 else 2\n\
       fun words (x : u32, y : u32) = if x = y then 1 else 2\n\
       fun main () = below 5000 + 3 * above 5000 + 9 * same (~5, 3000)\n\
      \  + 27 * words (300, 4294967295)\n" );
    ( "constants added to a value that lives on, and on either side",
      "fun first (x : int) = 300 + x\n\
       fun from (x : int) = 300 - x\n\
       fun both (x : int) = let val y = x + 7 val z = x - 9 in y * z - x end\n\
       fun bytes (x : i8) = let val y = x + 7 val z = x - 9 in if y > z then y - x else z end\n\
       fun main () = first 5 + 3 * from 5 + 5 * both 11 + 7 * first ~5\n\
      \  + (if bytes 11 = 7 then 10000 else 0) + (if bytes ~20 = 7 then 20000 else 0)\n" );
  ]
  |> List.map (fun (name, text) -> { name; answer = int; text })

(* One addition whose answer or fault is the program's.  Its value and
   another change places on the way, so that neither is a known constant. *)
let addition (ty, (answer : Program_gen.ty)) value operator constant =
  {
    name = Printf.sprintf "%s %s %s at %s" value operator constant ty;
    answer;
    text =
      Printf.sprintf
        "fun f (x : %s) : %s = x %s %s\n\
         fun g (n : int, x : %s, y : %s) = if n = 0 then f x else g (n - 1, y, x)\n\
         fun main () = g (2, %s, 0)\n"
        ty ty operator constant ty ty value;
  }

let edges =
  List.concat_map
    (fun (ty, value, constants) ->
      List.concat_map
        (fun constant -> [ addition ty value "+" constant; addition ty value "-" constant ])
        constants)
    [
      (("int", Program_gen.Integer I32), "2147483647", [ "1"; "~1"; "0"; "32767"; "~32768"; "32768" ]);
      (("int", Program_gen.Integer I32), "~2147483648", [ "1"; "~1"; "0"; "32767"; "~32768"; "32768" ]);
      (("int", Program_gen.Integer I32), "5", [ "32767"; "~32767"; "32768"; "~32768"; "~32769"; "32769"; "70000"; "~70000" ]);
      (("i8", Program_gen.Integer I8), "127", [ "1"; "~1" ]);
      (("i8", Program_gen.Integer I8), "~128", [ "1"; "~1" ]);
      (("i8", Program_gen.Integer I8), "100", [ "27"; "28"; "127"; "~128" ]);
      (("i16", Program_gen.Integer I16), "32767", [ "1"; "32767"; "~32768" ]);
      (("i16", Program_gen.Integer I16), "~32768", [ "1"; "32767"; "~32768" ]);
      (("u8", Program_gen.Integer U8), "255", [ "1"; "255" ]);
    ]

(* [bump] adds the constant to the cell twice and sums what each addition
   gives; it calls itself, so its cell stays an object.  The constants are the
   ends of one byte read signed and their neighbors. *)
let field_additions =
  List.map
    (fun (value, constant) ->
      {
        name = Printf.sprintf "%s + %s in a cell" value constant;
        answer = int;
        text =
          Printf.sprintf
            "fun bump (r : int ref, n : int) : int =\n\
            \  if n = 0 then 0 else (r := !r + %s; !r mod 1000 + bump (r, n - 1))\n\
             fun main () = let val r = ref %s in bump (r, 2) * 7 + !r mod 1000 end\n"
            constant value;
      })
    [ ("5", "1"); ("5", "~1"); ("5", "127"); ("5", "128"); ("5", "~128"); ("5", "~129");
      ("2147483645", "1"); ("2147483646", "1"); ("~2147483647", "~1"); ("~2147483646", "~1") ]

let programs =
  every_type @ switches @ written
  @ edges @ field_additions
