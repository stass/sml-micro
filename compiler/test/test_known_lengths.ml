(* Tests of the lengths that are read once or known (Known_lengths): the
   reads left in the function [f] of fixed programs, in its loops and in all,
   one test for each rule of the interface, read off the SSA form; and the
   same with the off switch. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let func_exn lengths text =
  let result =
    Result.bind
      (Ssa_pipeline.typed ~basis:true (parse_exn text))
      (Ssa_pipeline.compiled ~lengths Ssa_build.Jump_to_entry)
  in
  match result with
  | Error message -> Alcotest.fail message
  | Ok (_, _, checked) ->
      List.find
        (fun (func : Ssa_ir.func) -> Core_name.func_name func.name = "f")
        (Ssa_check.program checked).functions

let reads_length (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute (Length _) -> true
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
      | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Load_window _
      | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
      | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      false

(* The reads of a length in [f] of [text]: all of them, and those in a loop. *)
let count lengths text =
  let blocks = Array.of_list (func_exn lengths text).blocks in
  let loops = Loops.of_blocks blocks in
  let in_block label = List.length (List.filter reads_length blocks.(label).instructions) in
  let labels = List.init (Array.length blocks) Fun.id in
  let looped label = List.exists (fun (loop : Loops.loop) -> loop.holds.(label)) loops in
  let sum labels = List.fold_left (fun sum label -> sum + in_block label) 0 labels in
  (sum labels, sum (List.filter looped labels))

(* [f] of [text] has the reads [before] as written, in all and in its loops,
   and [after] of them left. *)
let left name ~before ~after text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (pair (pair int int) (pair int int)))
        "in all and in loops, as written and left" (before, after)
        (count Read_each_time text, count Reuse_lengths text))

let loop = "fun f (a : int array, k : int) =\n  let fun go (i : int, s : int) = "
let run = " in go (0, k) end\nfun main () = f (Array.array (3, 1), 1) + f (Array.array (4, 1), 2)"

let known =
  [
    left "read before the loop" ~before:(1, 1) ~after:(1, 0)
      (loop ^ "if i < Array.length a then go (i + 1, s + i) else s" ^ run);
    left "read out of two loops" ~before:(1, 1) ~after:(1, 0)
      (loop
     ^ "if i = 9 then s else let fun down (j, s) = if j >= Array.length a then s else down (j + 1, s + j) \
        in go (i + 1, down (0, s)) end" ^ run);
    left "read on some passes" ~before:(1, 1) ~after:(1, 1)
      (loop ^ "if i = 9 then s else go (i + 1, if s > 5 then s - Array.length a else s + 1)" ^ run);
    left "of an array the pass chooses" ~before:(1, 1) ~after:(1, 1)
      "fun f (a : int array array, k : int) =\n\
      \  let fun go (i : int, s : int) = if i < 0 then s else go (i - 1, s + Array.length (Array.sub (a, i)))\n\
      \  in go (1, k) end\n\
       fun main () = let val a = Array.array (2, Array.array (3, 1)) in f (a, 1) + f (a, 2) end";
    left "in a loop that may run the function again" ~before:(1, 1) ~after:(1, 1)
      (loop ^ "if i >= Array.length a then s else go (i + 1, s + (if k = 0 then 1 else f (a, k - 1)))" ^ run);
    left "a second read" ~before:(2, 0) ~after:(1, 0)
      "fun f (a : int array) = Array.length a * 3 + (if Array.length a > 2 then 1 else 0)\n\
       fun main () = f (Array.array (3, 1)) + f (Array.array (4, 1))";
    left "on two paths, neither first" ~before:(2, 0) ~after:(2, 0)
      "fun f (a : int array, k : int) = if k > 2 then Array.length a * 3 else Array.length a + k\n\
       fun main () = f (Array.array (3, 1), 1) + f (Array.array (4, 1), 3)";
    left "of an array of a constant count" ~before:(1, 0) ~after:(0, 0)
      "fun f (k : int) = let val a = Array.array (5, k) in Array.update (a, 1, 2); Array.length a + Array.sub (a, k) end\n\
       fun main () = f 1 + f 2";
    left "of an array of a count computed" ~before:(1, 0) ~after:(1, 0)
      "fun f (k : int) = let val a = Array.array (k * 2, k) in Array.update (a, 1, 2); Array.length a + Array.sub (a, k) end\n\
       fun main () = f 1 + f 2";
    left "of a constant vector" ~before:(1, 0) ~after:(0, 0)
      "val v = Vector.fromList [4, 5, 6]\n\
       fun f (k : int) = Vector.sub (v, k) + Vector.length v\nfun main () = f 1 + f 2";
  ]

let () = Alcotest.run "known lengths" [ ("reads", known) ]
