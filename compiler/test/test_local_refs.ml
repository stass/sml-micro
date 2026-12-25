(* Tests of the refs that never leave their function (Local_refs): the refs
   made, read and written, and the parameters of its joins, in the function [f]
   of fixed programs, one test for each rule of the interface, read off the SSA
   form with the pass and without it; the reads of a leaf that nothing uses
   (Sinking); and every program of the generator (Program_gen), which the
   checker of the SSA form accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let func_exn refs sinking text =
  let result =
    Result.bind
      (Ssa_pipeline.typed ~basis:true (parse_exn text))
      (Ssa_pipeline.compiled ~refs ~sinking Ssa_build.Jump_to_entry)
  in
  match result with
  | Error message -> Alcotest.fail message
  | Ok (_, _, checked) ->
      List.find
        (fun (func : Ssa_ir.func) -> Core_name.func_name func.name = "f")
        (Ssa_check.program checked).functions

type counts = { made : int; reads : int; writes : int }

let count (func : Ssa_ir.func) =
  List.fold_left
    (fun counts (instruction : Ssa_ir.instruction) ->
      match instruction.operation with
      | Compute (New_ref _) -> { counts with made = counts.made + 1 }
      | Compute (Read_ref _) -> { counts with reads = counts.reads + 1 }
      | Compute (Write_ref _) -> { counts with writes = counts.writes + 1 }
      | Compute
          ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_array _
          | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
          | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
      | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
          counts)
    { made = 0; reads = 0; writes = 0 }
    (List.concat_map (fun (block : Ssa_ir.block) -> block.instructions) func.blocks)

let counts = Alcotest.testable (fun ppf { made; reads; writes } ->
    Format.fprintf ppf "%d made, %d read, %d written" made reads writes) ( = )

(* The refs of [text]'s [f] are values: none is left with the pass. *)
let gone name text =
  Alcotest.test_case name `Quick (fun () ->
      let without = count (func_exn Keep_refs Keep_places text) in
      Alcotest.(check bool) "a ref without the pass" true (without.made > 0);
      Alcotest.check counts "with the pass" { made = 0; reads = 0; writes = 0 }
        (count (func_exn Hold_values Keep_places text)))

(* Of the refs of [text]'s [f], those that stay with the pass, with their
   reads and writes. *)
let stay name (made, reads, writes) text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.check counts "with the pass" { made; reads; writes }
        (count (func_exn Hold_values Keep_places text)))

(* The parameters of each block of [f] that takes one, but for the entry's. *)
let parameters name expected text =
  Alcotest.test_case name `Quick (fun () ->
      let func = func_exn Hold_values Sink text in
      Alcotest.(check (list int)) "parameters" expected
        (List.filter_map
           (fun (block : Ssa_ir.block) ->
             match block.parameters with [] -> None | taken -> Some (List.length taken))
           (List.tl func.blocks)))

let main = "\nfun main () = f 3 + f 4"

let values =
  [
    gone "a counter" ("fun f (n : int) = let val i = ref 0 in while !i < n do i := !i + 1; !i end" ^ main);
    gone "a ref written on some paths"
      ("fun f (n : int) =\n\
       \  let val r = ref 5 in (case n of 0 => () | 1 => r := 7 | 3 => r := n | _ => ()); !r end" ^ main);
    gone "a ref read in a region"
      ("fun f (n : int) =\n\
       \  let val r = ref 5 in r := n; region a limit 64 in (Array.newIn (a, 2, !r); ()) end; !r end"
      ^ main);
    gone "a ref made and written in one region"
      ("fun f (n : int) =\n\
       \  region a limit 64 in let val r = ref 5 in (if n > 3 then r := n else ()); !r + 1 end end"
      ^ main);
    gone "a ref that nothing reads"
      ("fun f (n : int) = let val r = ref n in r := n * 2; n end" ^ main);
  ]

let objects =
  [
    stay "a ref passed on" (1, 1, 1)
      ("fun g (r : int ref, n : int) = if n = 0 then () else (r := !r + n; g (r, n - 1))\n\
        fun f (n : int) = let val r = ref 0 in r := n; g (r, n); g (r, 2); !r end" ^ main);
    stay "a ref returned" (1, 0, 1)
      "fun f (n : int) = let val r = ref 0 in r := n; r end\nfun main () = !(f 3) + !(f 4)";
    stay "one of two refs" (2, 2, 1)
      ("fun f (n : int) =\n\
       \  let val a = ref 1 val b = ref 2 val c = if n > 3 then a else b in c := 5; !a * 10 + !b end"
      ^ main);
    stay "a ref captured by a closure" (1, 1, 0)
      ("fun f (n : int) =\n\
       \  let val r = ref 0 in List.app (fn x => r := !r + x) [1, 2, n]; !r end" ^ main);
    stay "a ref stored in another" (3, 0, 0)
      ("fun g (r : int ref ref, n : int) = if n = 0 then !(!r) else (!r := n; g (r, n - 1))\n\
        fun f (n : int) = let val r = ref n in g (ref r, n) + g (ref r, 2) end" ^ main);
    stay "a ref placed in a region" (1, 1, 0)
      ("fun f (n : int) = region a limit 64 in let val r = ref n at a in !r + 1 end end" ^ main);
    stay "a ref written in a region opened after it" (1, 1, 1)
      ("fun f (n : int) = let val r = ref 0 in region a limit 64 in r := n end; !r end" ^ main);
    stay "a read that a region gives" (1, 1, 0)
      ("fun f (n : int) = let val r = ref n in region a limit 64 in !r end end" ^ main);
  ]

let joins =
  [
    parameters "a loop takes what changes in it" [ 2 ]
      ("fun f (n : int) =\n\
       \  let val i = ref 0 val sum = ref 0 val step = ref 2 in\n\
       \    while !i < n do (sum := !sum + !i; i := !i + !step); !sum\n\
       \  end" ^ main);
    parameters "a join takes what is read after it" [ 1 ]
      ("fun f (n : int) =\n\
       \  let val a = ref 1 val b = ref 2 in\n\
       \    (if n > 3 then (a := n; b := n) else ()); !a\n\
       \  end" ^ main);
    parameters "a join of equal paths takes nothing" []
      ("fun f (n : int) =\n\
       \  let val a = ref n in (if n > 3 then ignore (Array.array (n, 0)) else ()); !a end" ^ main);
  ]

(* The reads left of a ref of four leaves of which one is used. *)
let unread =
  Alcotest.test_case "one leaf of four" `Quick (fun () ->
      let text =
        "fun f (r : (int * real * int * int) ref) = #3 (!r)\n\
         fun main () = let val r = ref (1, 2.0, 3, 4) in f r + f r end"
      in
      let reads sinking = (count (func_exn Hold_values sinking text)).reads in
      Alcotest.(check (pair int int)) "off and on" (4, 1) (reads Keep_places, reads Sink))

let accepted (generated : Program_gen.t) =
  match Ssa_pipeline.typed ~basis:true generated.program with
  | Error _ -> true
  | Ok closed -> (
      match
        Ssa_pipeline.compiled ~refs:Hold_values ~repeats:Reuse_values ~sinking:Sink
          Ssa_build.Jump_to_entry closed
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
  Alcotest.run "local refs"
    [
      ("values", values);
      ("objects", objects);
      ("joins", joins);
      ("leaves", [ unread ]);
      ("generator", [ generated ]);
    ]
