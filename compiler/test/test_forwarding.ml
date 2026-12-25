(* Tests of what refs hold, followed over joins and loops (Forwarding), and of
   the refs that can never be one object (Separate_objects): the loads of refs
   and of flat refs left in the function [f] of fixed programs, one test for each
   rule of the interfaces, read off the SSA form with the pass off and on; and
   every program of the generator (Program_gen), which the checker of the SSA
   form accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let func_exn objects forwarding text =
  let result =
    Result.bind
      (Ssa_pipeline.typed ~basis:true (parse_exn text))
      (Ssa_pipeline.compiled ~objects ~repeats:Reuse_values ~flat_refs:Store_flat ~forwarding
         Ssa_build.Jump_to_entry)
  in
  match result with
  | Error message -> Alcotest.fail message
  | Ok (_, _, checked) ->
      List.find
        (fun (func : Ssa_ir.func) -> Core_name.func_name func.name = "f")
        (Ssa_check.program checked).functions

let loads (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute (Read_ref _) | Read_flat _ -> true
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
      | Fn _ | Call_value _ | Construct _ | New_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
      | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      false

let count objects forwarding text =
  let func = func_exn objects forwarding text in
  List.length
    (List.concat_map
       (fun (block : Ssa_ir.block) -> List.filter loads block.instructions)
       func.blocks)

(* The loads of refs in [f] of [text] that no loop repeats. *)
let outside_loops text =
  let blocks = Array.of_list (func_exn Tell_apart Follow_paths text).blocks in
  let loops = Loops.of_blocks blocks in
  let once label = not (List.exists (fun (loop : Loops.loop) -> loop.holds.(label)) loops) in
  let count label (block : Ssa_ir.block) =
    if once label then List.length (List.filter loads block.instructions) else 0
  in
  Array.fold_left ( + ) 0 (Array.mapi count blocks)

let before_a_loop name expected text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check int) "loads outside the loop" expected (outside_loops text))

(* [f] of [text] has [off] loads of refs without the pass and [on] with it. *)
let left ?(objects = Separate_objects.Tell_apart) name ~off ~on text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (pair int int))
        "loads without the pass and with it" (off, on)
        (count objects Read_after_joins text, count objects Follow_paths text))

let two_refs = "\nfun main () = f (ref 1, ref 2) + f (ref 3, ref 4)"

(* A second ref that may be the first. *)
let one_ref = "\nfun main () = let val r = ref 1 in f (r, r) + f (ref 3, ref 4) end"

let limit = "fun f (r : int ref, s : int ref) = (if !r > 5 then r := 5 else (); !r)"
let beside = "fun f (r : int ref, s : int ref) = let val a = !r in s := a; a + !r end"

let joins =
  [
    left "stored on one arm, loaded above the other" ~off:2 ~on:1 (limit ^ two_refs);
    left "a write on one arm that may be the place" ~off:2 ~on:2
      ("fun f (r : int ref, s : int ref) = (if !r > 5 then s := 5 else (); !r)" ^ one_ref);
    left "an arm that calls what writes it" ~off:2 ~on:2
      ("fun g (r : int ref, n : int) = if n = 0 then () else (r := n; g (r, n - 1))\n\
        fun f (r : int ref, s : int ref) =\n\
       \  (if !s > 5 then (g (r, 3); g (s, 2)) else r := 6; !r)" ^ two_refs);
    left "two arms that call what writes it" ~off:2 ~on:2
      ("fun g (r : int ref, n : int) = if n = 0 then () else (r := n; g (r, n - 1))\n\
        fun f (r : int ref, s : int ref) =\n\
       \  (if !s > 5 then (g (r, 3); g (s, 2)) else if !s > 2 then (g (r, 4); g (s, 1))\n\
       \   else r := 6; !r)" ^ two_refs);
    left "an arm that writes in a loop" ~off:2 ~on:1
      ("fun g (r : int ref, n : int) = if n = 0 then () else (r := n; g (r, n - 1))\n\
        fun f (r : int ref, s : int ref) = (if !r > 5 then g (r, 3) else (); !r)" ^ two_refs);
    left "each arm stores" ~off:2 ~on:1
      ("fun f (r : int ref, s : int ref) = (if !s > 5 then r := 5 else r := 6; !r)" ^ two_refs);
  ]

let objects =
  [
    left "a write of a ref made elsewhere" ~off:1 ~on:1 (beside ^ two_refs);
    left "by types alone" ~objects:By_type_alone ~off:2 ~on:2 (beside ^ two_refs);
    left "a write of what may be the same ref" ~off:2 ~on:2 (beside ^ one_ref);
    left "refs of one function value's calls" ~off:2 ~on:2
      (beside
      ^ "\nfun h (n : int) = if n = 0 then (fn (r : int ref) => f (r, r)) else (fn r => !r)\n\
         fun main () = h 0 (ref 1) + h 1 (ref 2) + f (ref 3, ref 4)");
    left "refs of one line" ~off:2 ~on:2
      (beside ^ "\nfun new (n : int) = ref n\nfun main () = f (new 1, new 2) + f (new 3, new 4)");
  ]

let in_an_option =
  left "a ref that an array in an option holds" ~off:2 ~on:2
    "fun f (r : int ref, n : int) : int =\n\
    \  region q limit 256 in\n\
    \    case Array.tryNewIn (q, 3, r) of NONE => 0\n\
    \    | SOME a => let val x = !r val () = Array.sub (a, 1) := x + n in x * 1000 + !r end\n\
    \  end\n\
     fun main () = f (ref 3, 5) + f (ref 4, 6)"

let in_a_region =
  left "a ref stored in a region and read after it" ~off:2 ~on:2
    "fun f (r : int ref, n : int) : int =\n\
    \  let val y = region q limit 64 in\n\
    \    let val c = ref n at q in r := !c * 3; !c end end\n\
    \  in y + !r end\n\
     fun main () = f (ref 3, 5) + f (ref 4, 6)"

let loop ~start round =
  "fun f (r : int ref, s : int ref) =\n\
  \  let fun loop (i : int, t : int) = if i >= 9 then t else (" ^ round
  ^ "; loop (i + 1, t + !r * i)) in loop (" ^ start ^ ", 0) end" ^ two_refs

let loops =
  [
    left "a ref that no round writes" ~off:1 ~on:1 (loop ~start:"0" "s := t");
    left "a loop that may end before its first load" ~off:2 ~on:2 (loop ~start:"!s" "s := t");
    before_a_loop "no load before a loop that may end first" 1 (loop ~start:"!s" "s := t");
    before_a_loop "a load before a loop that reads in its first round" 1 (loop ~start:"0" "s := t");
    before_a_loop "no load of another ref that later rounds read" 0
      ("fun f (r : int ref, s : int ref) =\n\
       \  let fun loop (r : int ref, s : int ref, i : int, t : int) =\n\
       \    if i >= 9 then t\n\
       \    else let val x = !r in if x < 5 then t + x else loop (s, r, i + 1, t + x) end\n\
       \  in loop (r, s, 0, 0) end" ^ two_refs);
    left "a round that writes it" ~off:2 ~on:1
      ("fun f (r : int ref, s : int ref) =\n\
       \  let fun loop (i : int, t : int) =\n\
       \    if i >= 9 then t else let val a = !r in r := a + i; loop (i + 1, t + a) end\n\
       \  in r := !s; loop (0, 0) end" ^ two_refs);
  ]

let accepted (generated : Program_gen.t) =
  match Ssa_pipeline.typed ~basis:true generated.program with
  | Error _ -> true
  | Ok closed -> (
      match
        Ssa_pipeline.compiled ~refs:Hold_values ~repeats:Reuse_values ~flat_refs:Store_flat
          ~forwarding:Follow_paths ~sinking:Sink Ssa_build.Jump_to_entry closed
      with
      | Error message when String.starts_with ~prefix:"Ssa_check" message ->
          QCheck2.Test.fail_report message
      | Error _ | Ok _ -> true)

let generated =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 59 |])
    (QCheck2.Test.make ~name:"accepted" ~count:600
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:true)
       accepted)

let () =
  Alcotest.run "forwarding"
    [
      ("joins", joins); ("objects", in_an_option :: in_a_region :: objects); ("loops", loops); ("generator", [ generated ]);
    ]
