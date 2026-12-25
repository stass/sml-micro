(* Tests of the refs that live only in the object that holds them (Flat_refs):
   the flat refs of fixed programs, and the refs made and written, with the
   pass and without it, one program or more for each clause of the interface;
   and every program of the generator (Program_gen), which the checker of the
   SSA form accepts. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let flattened switch parsed =
  let ( let* ) = Result.bind in
  let* typed = Ssa_pipeline.typed ~basis:true parsed in
  let* layout, _, checked =
    Ssa_pipeline.compiled Ssa_build.Jump_to_entry typed
  in
  match Flat_refs.program switch layout checked with
  | Ok (checked, _) -> Ok (Ssa_check.program checked)
  | Error failure -> Error ("after flat refs: " ^ failure.what)

let program_exn switch text =
  match flattened switch (parse_exn text) with
  | Ok program -> program
  | Error message -> Alcotest.fail message

(* The names of the refs that [program] has flat: the payload leaves. *)
let flat (program : Ssa_ir.program) =
  List.map (fun (flat : Ssa_ir.flat_ref) -> flat.field) program.flat_refs

type counts = { made : int; flat_reads : int; flat_writes : int; writes : int }

(* The refs made and written, and the reads and writes of flat ones, in
   [program]. *)
let count (program : Ssa_ir.program) =
  let blocks = List.concat_map (fun (func : Ssa_ir.func) -> func.blocks) program.functions in
  List.fold_left
    (fun counts (instruction : Ssa_ir.instruction) ->
      match instruction.operation with
      | Read_flat _ -> { counts with flat_reads = counts.flat_reads + 1 }
      | Write_flat _ -> { counts with flat_writes = counts.flat_writes + 1 }
      | Compute (New_ref _) -> { counts with made = counts.made + 1 }
      | Compute (Write_ref _) -> { counts with writes = counts.writes + 1 }
      | Compute
          ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | Read_ref _ | New_array _
          | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
          | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
      | Load_field _ | Enter_region _ | Leave_region _ ->
          counts)
    { made = 0; flat_reads = 0; flat_writes = 0; writes = 0 }
    (List.concat_map (fun (block : Ssa_ir.block) -> block.instructions) blocks)

let node = "datatype node = End | Node of u32 * node ref * u32 ref\n"

(* A use of [Node] elsewhere, so that both its fields could be flat. *)
let ending = "\nfun main () = case f (0w3, Node (0w1, ref End, ref 0w2)) of n => U32.toInt n"

(* The flat refs of the program whose [f] is [text]. *)
let check_flat text expected () =
  let text = node ^ text ^ ending in
  Alcotest.(check (list int)) "with the pass" expected (flat (program_exn Store_flat text));
  Alcotest.(check (list int)) "without it" [] (flat (program_exn Keep_objects text))

let decisions =
  [
    ( "read and written through the object",
      "fun f (x, Node (n, next, count)) = (count := !count + x; next := End; !count + n) | f (x, End) = x",
      [ 1; 2 ] );
    ( "written after the object is made",
      "fun f (x, n) = let val c = ref x val m = Node (x, ref n, c) in c := !c + x; \
       case m of Node (_, _, d) => !d | End => x end",
      [ 1; 2 ] );
    ( "written before the object is made",
      "fun f (x, n) = let val c = ref x val () = c := !c + x val m = Node (x, ref n, c) in \
       case m of Node (_, _, d) => !d | End => x end",
      [ 1 ] );
    ( "given to two objects",
      "fun f (x, n) = let val c = ref x val m = Node (x, ref n, c) val k = Node (x, ref m, c) in \
       case k of Node (_, _, d) => (d := 0w9; case m of Node (_, _, e) => !e | End => x) | End => x end",
      [ 1 ] );
    ( "given to each object that a loop makes",
      "fun build (c, x, n) = if x = 0w0 then n else build (c, x - 0w1, Node (x, ref n, c))\n\
       fun f (x, n) = case build (ref x, x, n) of Node (_, _, d) => !d | End => x",
      [ 1 ] );
    ( "given to two fields of one object",
      "datatype pair = Pair of {left : u32 ref, right : u32 ref, a : u32, b : u32}\n\
       fun f (x, n) = let val c = ref x in case Pair {left = c, right = c, a = x, b = x} of \
       Pair {left, right, ...} => (left := 0w7; case n of Node (_, _, d) => !right + !d | End => x) end",
      [ 1; 2 ] );
    ( "given by the caller",
      "fun make (c, n) = if !c = 0w0 then make (c, n) else Node (0w1, ref n, c)\n\
       fun f (x, n) = case make (ref x, n) of Node (_, _, d) => !d | End => x",
      [ 1 ] );
    ( "passed to a function",
      "fun down (c, x) = if x = 0w0 then !c else (c := x; down (c, x - 0w1) + down (c, 0w0))\n\
       fun f (x, Node (_, _, c)) = down (c, x) | f (x, End) = x",
      [ 1 ] );
    ( "one of two, by a test",
      "fun f (x, n) = case n of Node (_, _, c) => \
       let val d = if x = 0w0 then c else ref x in d := !d + x; !c end | End => x",
      [ 1 ] );
    ( "kept in a second ref",
      "fun f (x, Node (_, next, c)) = let val r = ref c val a = Array.array (1, r) in \
       !(!(Array.sub (a, 0))) + x end | f (x, End) = x",
      [ 1 ] );
    ( "made in a region",
      "fun f (x, n) = region r limit 64 in \
       let val m = Node (x, ref End at r, ref x at r) at r in \
       case m of Node (_, _, c) => !c + x | End => x end end",
      [] );
    ( "in an object that a region block makes, and read after it",
      "fun f (x, n) = let val c = ref x val y = region r limit 64 in \
       let val m = Node (x, ref n, c) in case m of Node (_, _, d) => !d + !(ref x at r) | End => x end end \
       in c := !c + y; !c end",
      [ 1 ] );
  ]

(* A constructor of a datatype with two that have an object is asked for its
   tag, which the shape of a flat ref does not state. *)
let with_a_tag () =
  let text =
    "datatype node = Node of {left : node, count : u32 ref} | Leaf of u32 * u32 * u32 * u32\n\
     fun f (Leaf (a, b, c, d)) = a + b + c + d\n\
    \  | f (Node {left, count}) = (count := !count + 0w1; !count + f left)\n\
     fun main () = U32.toInt (f (Node {left = Leaf (0w1, 0w2, 0w3, 0w4), count = ref 0w5}))"
  in
  Alcotest.(check (list int)) "no flat ref" [] (flat (program_exn Store_flat text))

(* Each read of a ref that is flat is a read of its field, on each side of a
   write. *)
let accesses () =
  let text =
    node
    ^ "fun f (x, n) = let val c = ref x val m = Node (x, ref n, c) in c := !c + x; \
       case m of Node (_, next, d) => (case !next of End => !d | Node (_, _, e) => !d + !e) | End => x end"
    ^ ending
  in
  let counts switch = count (program_exn switch text) in
  let shown { made; flat_reads; flat_writes; writes } = [ made; flat_reads; flat_writes; writes ] in
  Alcotest.(check (list int)) "refs made, flat reads, flat writes, writes" [ 0; 5; 1; 0 ] (shown (counts Store_flat));
  Alcotest.(check (list int)) "without the pass" [ 4; 0; 0; 1 ] (shown (counts Keep_objects))

let accepted (generated : Program_gen.t) =
  match flattened Store_flat generated.program with
  | Error message when String.starts_with ~prefix:"after flat refs" message ->
      QCheck2.Test.fail_report message
  | Error _ | Ok _ -> true

let generated =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 61 |])
    (QCheck2.Test.make ~name:"accepted" ~count:300
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:true)
       accepted)

let () =
  Alcotest.run "flat refs"
    [
      ( "which refs",
        List.map
          (fun (name, text, expected) -> Alcotest.test_case name `Quick (check_flat text expected))
          decisions
        @ [ Alcotest.test_case "of a constructor beside another" `Quick with_a_tag ] );
      ("accesses", [ Alcotest.test_case "loads and stores" `Quick accesses ]);
      ("generator", [ generated ]);
    ]
