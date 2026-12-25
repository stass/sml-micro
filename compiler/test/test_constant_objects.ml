(* Tests of the objects built of constants alone (Constant_objects): what the
   function [f] of fixed programs still builds and how many objects the
   program's image holds, one test for each rule of the interface, read off the
   SSA form with the pass and without it; and every program of the generator
   (Program_gen), which the checker of the SSA form accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let program_exn constructions text =
  let result =
    Result.bind
      (Ssa_pipeline.typed ~basis:true (parse_exn text))
      (Ssa_pipeline.compiled ~repeats:Reuse_values ~sinking:Sink ~constructions
         Ssa_build.Jump_to_entry)
  in
  match result with
  | Error message -> Alcotest.fail message
  | Ok (_, _, checked) -> Ssa_check.program checked

let builds (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute (Construct _) -> true
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
      | Fn _ | Call_value _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
      | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      false

(* The constructions in [f], and the constructions the image holds. *)
let count (program : Ssa_ir.program) =
  let f =
    List.find (fun (func : Ssa_ir.func) -> Core_name.func_name func.name = "f") program.functions
  in
  let built =
    List.concat_map (fun (block : Ssa_ir.block) -> List.filter builds block.instructions) f.blocks
  in
  let held (object_ : Core_ir.constant_object) =
    match object_.contents with
    | Construction _ -> true
    | Elements _ | Singleton _ | Closure _ | Byte_string _ -> false
  in
  (List.length built, List.length (List.filter held program.objects))

let tree =
  "datatype t = E | T of int * int * t | O of t option\n\
   | W of (int * int) option * int\n"

let main =
  "\nfun size (t : t, n : int) =\n\
   case t of T (a, _, u) => size (u, n + a) | E => n | _ => n + 1\n\
   fun main () = size (f 3, 0) + size (f 4, 0)"

let held name ~before ~after text =
  Alcotest.test_case name `Quick (fun () ->
      Alcotest.(check (pair (pair int int) (pair int int)))
        "built and held, without the pass and with it" (before, after)
        (count (program_exn Build_each text), count (program_exn Hold_in_image text)))

let rules =
  [
    held "an object of one that is held" ~before:(2, 0) ~after:(0, 2)
      (tree ^ "fun f (n : int) = T (1, 2, T (3, 4, E))" ^ main);
    held "two that are equal, and one that is not" ~before:(3, 0) ~after:(0, 2)
      (tree
      ^ "fun f (n : int) = if n > 5 then T (1, 2, E)\n\
         else if n > 3 then T (1, 2, E) else T (2, 1, E)"
      ^ main);
    held "one equal to a top-level value" ~before:(1, 1) ~after:(0, 1)
      (tree
      ^ "val top = T (1, 2, E)\nfun f (n : int) = if n > 3 then top else T (1, 2, E)" ^ main);
    held "one that an argument is in" ~before:(2, 0) ~after:(1, 1)
      (tree ^ "fun f (n : int) = T (n, 2, T (3, 4, E))" ^ main);
    held "one that holds a value of slots" ~before:(5, 0) ~after:(3, 1)
      (tree ^ "fun f (n : int) = if n > 3 then W (SOME (1, 2), 3) else O (SOME (T (n, 2, E)))"
      ^ main);
    held "one placed in a region" ~before:(1, 0) ~after:(1, 0)
      (tree
      ^ "fun look (t : t, n : int) = case t of\n\
         T (a, _, _) => if a > n then a else look (t, n - 1) | _ => n\n\
         fun f (n : int) = region r limit 64 in\n\
         let val t = T (3, 4, E) at r in look (t, n) end end\n\
         fun main () = f 3 + f 4");
  ]

let accepted (generated : Program_gen.t) =
  match Ssa_pipeline.typed ~basis:true generated.program with
  | Error _ -> true
  | Ok closed -> (
      match
        Ssa_pipeline.compiled ~refs:Hold_values ~repeats:Reuse_values ~sinking:Sink
          ~constructions:Hold_in_image Ssa_build.Jump_to_entry closed
      with
      | Error message when String.starts_with ~prefix:"Ssa_check" message ->
          QCheck2.Test.fail_report message
      | Error _ | Ok _ -> true)

let generated =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 61 |])
    (QCheck2.Test.make ~name:"accepted" ~count:600
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:true)
       accepted)

let () = Alcotest.run "constant objects" [ ("rules", rules); ("generator", [ generated ]) ]
