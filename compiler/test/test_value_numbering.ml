(* Tests of the values that the program has already used again
   (Value_numbering): what is left of the computations, reads and cases of the
   function [f] of fixed programs, one test for each rule of the interface,
   read off the SSA form; the same with the off switch; and every program of
   the generator (Program_gen), which the checker of the SSA form accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let func_exn repeats text =
  let result =
    Result.bind
      (Ssa_pipeline.typed ~basis:true (parse_exn text))
      (Ssa_pipeline.compiled ~repeats Ssa_build.Jump_to_entry)
  in
  match result with
  | Error message -> Alcotest.fail message
  | Ok (_, _, checked) ->
      List.find
        (fun (func : Ssa_ir.func) -> Core_name.func_name func.name = "f")
        (Ssa_check.program checked).functions

(* What the tests count of an instruction. *)
let kind (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute (Read_ref _) -> Some "read"
  | Compute (Read_element _) -> Some "element"
  | Compute (Operation { operation = Arithmetic _; _ }) -> Some "arithmetic"
  | Compute (Operation { operation = Ordering _ | Equality _; _ }) -> Some "comparison"
  | Compute
      ( Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _ | Fn _
      | Call_value _ | Construct _ | New_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
      | Freeze _ | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _
      | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      None

(* What the tests count of a block's end: a switch, and the leaves it takes
   from its subject. *)
let ends (block : Ssa_ir.block) =
  match block.terminator with
  | Switch { cases; _ } ->
      "switch"
      :: List.concat_map
           (fun (case : Ssa_ir.case) ->
             match case with
             | Constructor_case { fields; _ } -> List.map (fun _ -> "field") fields
             | Value_case _ -> [])
           cases
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      []

let count repeats what text =
  let found =
    List.concat_map
      (fun (block : Ssa_ir.block) -> List.filter_map kind block.instructions @ ends block)
      (func_exn repeats text).blocks
  in
  List.length (List.filter (String.equal what) found)

(* [f] of [text] has [before] of [what] as written and [after] of them left. *)
let left name what ~before ~after text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (pair int int))
        ("each " ^ what ^ ", as written and left")
        (before, after)
        (count Compute_again what text, count Reuse_values what text))

let two_refs = "\nfun main () = f (ref 1, ref 2) + f (ref 3, ref 4)"

(* A second ref that may be the first. *)
let one_ref = "\nfun main () = let val r = ref 1 in f (r, r) + f (ref 3, ref 4) end"

let tree = "datatype t = E | T of int * int * t\n"
let two_trees = "\nfun main () = f (T (1, 2, E)) + f (T (3, 4, E))"

let places =
  [
    left "a ref read twice" "read" ~before:2 ~after:1
      ("fun f (r : int ref, s : int ref) = !r + !r" ^ two_refs);
    left "a ref read after a write of what may be the same" "read" ~before:2 ~after:2
      ("fun f (r : int ref, s : int ref) = let val a = !r in s := 7; a + !r end" ^ one_ref);
    left "a ref read after a write of one made elsewhere" "read" ~before:2 ~after:1
      ("fun f (r : int ref, s : int ref) = let val a = !r in s := 7; a + !r end" ^ two_refs);
    left "a ref read after a write of another type" "read" ~before:2 ~after:1
      "fun f (r : int ref, s : bool ref) = let val a = !r in s := true; a + !r end\n\
       fun main () = f (ref 1, ref false) + f (ref 3, ref false)";
    left "a ref read after its own write" "read" ~before:1 ~after:0
      ("fun f (r : int ref, s : int ref) = (r := 7; !r)" ^ two_refs);
    left "a ref read as it was made" "read" ~before:1 ~after:0
      "fun g (r : int ref) = r := 1\n\
       fun f (n : int) = let val r = ref n val a = !r in g r; a end\n\
       fun main () = f 1 + f 2";
    left "a call that writes the type" "read" ~before:2 ~after:2
      ("fun h (r : int ref, n : int) = if n = 0 then () else (r := n; h (r, n - 1))\n\
        fun g (r : int ref) = (h (r, 3); h (r, 4))\n\
        fun f (r : int ref, s : int ref) = let val a = !r in g s; a + !r end" ^ one_ref);
    left "a call that writes another type" "read" ~before:2 ~after:1
      "fun g (b : bool ref, n : int) = if n = 0 then () else (b := true; g (b, n - 1))\n\
       fun f (r : int ref, b : bool ref) = let val a = !r in g (b, 3); a + !r end\n\
       fun main () = f (ref 1, ref false) + f (ref 3, ref false)";
    left "a write on one path" "read" ~before:2 ~after:2
      ("fun f (r : int ref, s : int ref) =\n\
       \  let val a = !r in if a > 3 then s := 7 else (); a + !r end" ^ one_ref);
    left "a write in the loop that reads" "read" ~before:3 ~after:2
      "fun f (r : int ref, n : int) =\n\
      \  let val a = !r in while !r < n do r := !r + a; a end\n\
       fun main () = f (ref 1, 5) + f (ref 2, 9)";
    left "an element read again" "element" ~before:2 ~after:1
      "fun f (a : int array, i : int) = Array.sub (a, i) + Array.sub (a, i)\n\
       fun main () = f (Array.array (3, 1), 1) + f (Array.array (3, 2), 2)";
    left "an element read after a write beside it" "element" ~before:2 ~after:2
      "fun f (a : int array, i : int) =\n\
      \  let val x = Array.sub (a, i) in Array.update (a, i + 1, 5); x + Array.sub (a, i) end\n\
       fun main () = f (Array.array (3, 1), 1) + f (Array.array (3, 2), 0)";
  ]

let computations =
  [
    left "a product of one sum" "arithmetic" ~before:3 ~after:2
      "fun f (a : int, b : int) = (a + b) * (a + b)\nfun main () = f (1, 2) + f (3, 4)";
    left "a sum passed to two calls" "arithmetic" ~before:3 ~after:3
      "fun g (n : int) = if n = 0 then 1 else g (n - 1)\n\
       fun f (n : int) = g (n + 1) * g (n + 1)\n\
       fun main () = f 1 + f 2";
    left "a sum on each arm of a test" "arithmetic" ~before:3 ~after:3
      "fun f (a : int, b : int) = if a > 3 then a + b else 0 - (a + b)\n\
       fun main () = f (1, 2) + f (4, 3)";
    left "a comparison that its own branch settles" "comparison" ~before:2 ~after:1
      "fun f (a : int, b : int) = if a < b then (if a < b then 1 else 2) else 3\n\
       fun main () = f (1, 2) + f (4, 3)";
  ]

let cases =
  [
    left "a leaf taken again" "field" ~before:4 ~after:3
      (tree
      ^ "fun f (t : t) =\n\
        \  case t of E => 0 | T (a, _, u) =>\n\
        \    (case u of E => (case t of T (b, c, _) => a + b + c | E => 5) | T _ => a)"
      ^ two_trees);
    left "a match that another settles" "switch" ~before:2 ~after:1
      (tree
      ^ "fun f (t : t) =\n\
        \  case t of E => 0 | T (a, _, _) => a + (case t of T (b, _, _) => b | E => 5)"
      ^ two_trees);
    left "a match of an object just built" "switch" ~before:4 ~after:3
      (tree
      ^ "fun g (t : t, n : int) = case t of E => n | T (a, _, u) => if n > a then n else g (u, n + a)\n\
         fun f (n : int, m : int) =\n\
        \  let val t = T (n, m, E) in\n\
        \    (case t of T (a, b, _) => if a > b then g (t, a) else b | E => 5) end\n\
         fun main () = f (1, 2) + f (4, 3)");
    left "a leaf of one of two objects built" "switch" ~before:2 ~after:2
      (tree
      ^ "fun f (n : int, m : int) =\n\
        \  let val t = if n > m then T (n, m, E) else T (m, n, E) in\n\
        \    (case t of T (a, _, _) => a | E => 5) end\n\
         fun main () = f (1, 2) + f (4, 3)");
    left "another constructor's arm under a settled case" "field" ~before:4 ~after:4
      "datatype t = A of int * int | B of bool * bool * char | C\n\
       fun f (x : t, k : int) =\n\
      \  case x of\n\
      \    A (p, _) =>\n\
      \      if p > k then (case x of A (_, q) => p + q | B (b, _, _) => if b then 1 else 2 | C => 7)\n\
      \      else p\n\
      \  | B (_, c, _) => if c then 3 else 4\n\
      \  | C => 5\n\
       fun main () = f (A (3, 4), 1) + f (B (true, false, #\"a\"), 1) + f (C, 1)";
  ]

(* Every value a function computes in a region stays in it. *)
let in_a_region =
  left "a value of a region after its leave" "arithmetic" ~before:3 ~after:3
    "fun f (n : int, m : int) =\n\
    \  let val x = region r limit 64 in let val c = ref (n + m) at r in !c end end\n\
    \  in x * (n + m) end\n\
     fun main () = f (1, 2) + f (3, 4)"

let accepted (generated : Program_gen.t) =
  match Ssa_pipeline.typed ~basis:true generated.program with
  | Error _ -> true
  | Ok closed -> (
      match
        Ssa_pipeline.compiled ~repeats:Reuse_values ~sinking:Sink Ssa_build.Jump_to_entry closed
      with
      | Error message when String.starts_with ~prefix:"Ssa_check" message ->
          QCheck2.Test.fail_report message
      | Error _ | Ok _ -> true)

let generated =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 53 |])
    (QCheck2.Test.make ~name:"accepted" ~count:600
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:true)
       accepted)

let () =
  Alcotest.run "value numbering"
    [
      ("places", places);
      ("computations", computations);
      ("cases", cases);
      ("regions", [ in_a_region ]);
      ("generator", [ generated ]);
    ]
