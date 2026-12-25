(* Tests of slot assignment: listings of small
   programs worked out by hand (a loop, a call whose arguments are
   computed in place, a nullable reference's root map); counting tests of
   moves and frame sizes against least figures derived by hand (no move
   for arguments already in place, one temporary for a swap, a while and a
   nested while keeping their caller's slots, the frame
   bound at 256 and its refusal at 257); Slots_check on assignments
   changed to break each invariant once, refused with that invariant; and
   every program of the generator (Program_gen), both ways a self tail call is
   built, assigned, accepted by Slots_check and the same each time. *)

(* The leaf computation of an instruction these tests build or read; none
   of them meets a region's entry or exit. *)
let leaf_of (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute computation -> computation
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      Alcotest.fail "an instruction that is no leaf computation of the core program"

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed = Ssa_pipeline.typed
let compiled = Ssa_pipeline.compiled

(* [basis] puts the Basis around [text], for the functions it provides,
   such as [:=]. *)
let compiled_exn ?basis text =
  match typed ?basis (parse_exn text) with
  | Error message -> Alcotest.fail message
  | Ok closed -> (
      match compiled Ssa_build.Jump_to_entry closed with
      | Ok (layout, _, checked) -> (layout, checked)
      | Error message -> Alcotest.fail message)

let describe_failure (failure : Slots_check.failure) =
  Printf.sprintf "%s: %s: %s"
    (Slots_check.invariant_name failure.invariant)
    (Core_name.func_text failure.func)
    failure.what

(* [checked] with its tests and branches fused as [branches] says. *)
let fused_exn branches layout checked =
  match Branch_fusion.program branches layout checked with
  | Ok fused -> fused
  | Error failure ->
      Alcotest.fail (Ssa_check.invariant_name failure.invariant ^ ": " ^ failure.what)

(* The slots of [checked] with a test and its branch, and an added constant,
   each a sequence. *)
let slots_of coalescing layout checked =
  Slots.program coalescing Compare_then_branch Load_constant Copy_operands layout checked

(* The slots of [text], checked.  An element access copies its array and index
   by default, so that the tests of a run have one. *)
let assigned_exn ?basis ?(coalescing = Slots.Coalesce)
    ?(branches = Slots_ir.Compare_then_branch) ?(additions = Slots.Load_constant) ?(elements = Slots.Copy_operands) text =
  let layout, checked = compiled_exn ?basis text in
  let checked = fused_exn branches layout checked in
  match Slots.program coalescing branches additions elements layout checked with
  | Error refusal -> Alcotest.fail (Slots.describe refusal)
  | Ok slots -> (
      match Slots_check.check layout checked slots with
      | Ok _ -> (layout, checked, slots)
      | Error failure ->
          Alcotest.fail
            (describe_failure failure ^ "\n"
            ^ Slots_print.program (Ssa_check.program checked) slots))

(* A function a test looks up, and each function it calls that the test
   is about, is called from two places in main that continue differently,
   so it has no one continuation and is built as a function of its own,
   not as blocks of its caller. *)
let function_named (slots : Slots_ir.program) name =
  match
    List.find_opt
      (fun (func : Slots_ir.func) ->
        String.starts_with ~prefix:(name ^ ".") (Core_name.func_text func.name))
      slots.functions
  with
  | Some func -> func
  | None ->
      Alcotest.failf "no function %s among %s" name
        (String.concat ", "
           (List.map (fun (func : Slots_ir.func) -> Core_name.func_text func.name) slots.functions))

let moves_of_block (block : Slots_ir.block) =
  let instruction_moves =
    List.concat_map
      (fun (instruction : Slots_ir.instruction) ->
        match instruction with
        | Call { moves; _ } -> moves
        | Compute _ -> [])
      block.instructions
  in
  let terminator_moves =
    match block.terminator with
    | Jump { moves } | Return { moves; _ } | Tail_call { moves; _ } -> moves
    | Switch _ | Compare_branch _ | Fault -> []
  in
  instruction_moves @ terminator_moves

let move_count (func : Slots_ir.func) =
  List.length (List.concat_map moves_of_block func.blocks)

(* What the computations of [func] place: the loads of constants, the
   copies of slots, and the scratch words of every computation and
   switch. *)
let compute_moves (func : Slots_ir.func) =
  List.concat_map
    (fun (block : Slots_ir.block) ->
      List.concat_map
        (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute { moves; _ } -> moves
          | Call _ -> [])
        block.instructions)
    func.blocks

let loads func =
  List.length
    (List.filter
       (fun (move : Slots_ir.move) ->
         match move.source with Constant_word _ -> true | Slot _ -> false)
       (compute_moves func))

let copies func = List.length (compute_moves func) - loads func

let scratch_words (func : Slots_ir.func) =
  let words (scratch : Slots_ir.scratch option) =
    match scratch with Some { words; _ } -> words | None -> 0
  in
  List.fold_left
    (fun total (block : Slots_ir.block) ->
      let total =
        List.fold_left
          (fun total (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute { scratch; _ } -> total + words scratch
            | Call _ -> total)
          total block.instructions
      in
      match block.terminator with
      | Switch { branches = _; scratch } | Compare_branch { scratch } -> total + words scratch
      | Jump _ | Return _ | Tail_call _ | Fault -> total)
    0 func.blocks

(* Loads, copies and scratch words of [f] in [text]. *)
let constant_figures ?coalescing text =
  let _, _, slots = assigned_exn ?coalescing text in
  let f = function_named slots "f" in
  (loads f, copies f, scratch_words f)

let figures = Alcotest.(triple int int int)

let check_listing name expected text =
  let _, checked, slots = assigned_exn text in
  Alcotest.(check string)
    name
    (String.concat "\n" expected ^ "\n")
    (Slots_print.program (Ssa_check.program checked) slots)

(* Listings *)

let loop_text =
  "fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)\n\
   fun main () = sum (3, 0) + sum (4, 0)\n"

let loop_listing_expected =
  [
    "fun main.0 : frame 5";
    "  block 0 ():";
    "    move 1 <- 3:int.0";
    "    move 2 <- 0:int.0";
    "    let t.2@1 = call sum.1 (3:int, 0:int) record 0 roots {}";
    "    move 3 <- 4:int.0";
    "    move 4 <- 0:int.0";
    "    let t.3@3 = call sum.1 (4:int, 0:int) record 2 roots {}";
    "    let t.4@1 = add@int t.2 t.3";
    "    return 1 x1";
    "fun sum.1 : frame 4";
    "  block 0 (n.5@0, acc.6@1):";
    "    move 2 <- 0:int.0";
    "    let t.7@2 = eq@int n.5 0:int";
    "    switch t.7";
    "  block 1 ():";
    "    return 1 x1";
    "  block 2 ():";
    "    move 2 <- 0";
    "    move 3 <- 1:int.0";
    "    let t.8@2 = sub@int n.5 1:int scratch 3 x1";
    "    let t.9@1 = add@int acc.6 n.5";
    "    move 0 <- 2";
    "    jump 0";
  ]

(* n and acc are in their slots.  n = 0 loads 0 into its result's place,
   EQ being commutative.  n - 1 cannot take n's slot, which acc + n still
   reads, so n is copied to its place and 1, SUB's second operand, is
   loaded into a scratch word above every live value: the frame is 4.
   acc + n takes acc's slot (two-address); the jump moves n - 1. *)
let loop_listing () =
  check_listing "listing" loop_listing_expected loop_text

(* x is live across the call, so the record is slot 1; a and b are
   computed in the window, so the call moves nothing; the result takes the
   window and the sum its slot. *)
let in_place_text =
  "fun g (a : int, b : int) = a * b\n\
   fun f (x : int) = let val a = x + 1 val b = x + 2 in g (a, b) + x end\n\
   fun main () = f 3 + f 4 + g (1, 2)\n"

let in_place () =
  let _, _, slots = assigned_exn in_place_text in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (0, 4) (move_count f, f.frame)

(* Counting tests *)

(* The tail call swaps its arguments: the span from slot 1 already holds
   b, so one move puts a after it. *)
let tail_swap () =
  let _, _, slots =
    assigned_exn
      "fun g (a : int, b : int) = a - b\n\
       fun f (a : int, b : int) = g (b, a)\n\
       fun main () = f (1, 2) + f (3, 4) + g (5, 6)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (1, 3) (move_count f, f.frame)

(* The tail call swaps two of three arguments and leaves the third in
   place: a span from slot 1 takes two moves and no temporary, where one
   from slot 0 would take three through a temporary that must not be the
   third word's slot. *)
let tail_swap_two_of_three () =
  let _, _, slots =
    assigned_exn
      "fun g (a : int, b : int, c : int) = a - b - c\n\
       fun f (a : int, b : int, c : int) = g (b, a, c)\n\
       fun main () = f (1, 2, 3) + f (4, 5, 6) + g (7, 8, 9)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (2, 4) (move_count f, f.frame)

(* The jump of the loop swaps a and b: three moves through one temporary
   slot, above the three values. *)
let jump_swap () =
  let _, _, slots =
    assigned_exn
      "fun loop (a : int, b : int, n : int) =\n\
      \  if n = 0 then a else loop (b, a, n - 1)\n\
       fun main () = loop (1, 2, 3) + loop (4, 5, 6)\n"
  in
  let loop = function_named slots "loop" in
  Alcotest.(check (pair int int))
    "moves and frame of loop" (3, 4) (move_count loop, loop.frame)

(* A loop that computes its new variables in their slots moves nothing. *)
let loop_in_place () =
  let _, _, slots =
    assigned_exn
      "fun sum (acc : int, n : int) = if n = 0 then acc else sum (acc + n, n - 1)\n\
       fun main () = sum (0, 3) + sum (0, 4)\n"
  in
  let sum = function_named slots "sum" in
  Alcotest.(check (pair int int)) "moves and frame of sum" (0, 3) (move_count sum, sum.frame)

(* A [while] that reads x, which is live after it: the loop's entry takes
   no parameter, so x and b keep their slots, one each, and nothing moves
   on entry, per iteration or on the return from slot 0.  The comparison
   takes the third slot; the [andalso]'s [false], which its join only
   tests, goes straight out of the loop (Switch_folding), so it moves
   nothing either.  The 0 of x < 0, LT's second operand, is loaded into
   a scratch word above those three: frame 4. *)
let while_keeps_slots () =
  let _, _, slots =
    assigned_exn
      "fun f (x : int, b : bool) = (while b andalso x < 0 do (); x)\n\
       fun main () = f (1, false) + f (2, true)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (0, 4) (move_count f, f.frame)

(* A [while] inside a [while]: the inner loop is entered once per outer
   iteration; both read b, and x is live across them: each takes one slot
   and never moves. *)
let nested_while_keeps_slots () =
  let _, _, slots =
    assigned_exn
      "fun f (x : int, b : bool) = (while b do (while b do (); ()); x)\n\
       fun main () = f (1, false) + f (2, false)\n"
  in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int)) "moves and frame of f" (0, 2) (move_count f, f.frame)

(* Two nested region blocks, each giving two leaves, one of them a heap
   ref: the inner body ends in a conditional, so its exit joins two
   edges, and the outer body gives the inner block's leaves on.  Each
   leave renames its block's parameters in place: the results take the
   slots of the parameters they rename, which die there, and no leave
   moves a word; the only moves at the region exits are the inner exits'
   swap into the inner join's slots, two words and a temporary's.  f
   moves 7 words in all (the two limits and the constants its
   computations load, the copy of x for the comparison, and that swap) in
   a frame of 3. *)
let nested_exits_text =
  "fun f (x : int, y : int) =\n\
  \  let\n\
  \    val (a, b) =\n\
  \      region r limit 64 in\n\
  \        let\n\
  \          val (c, d) =\n\
  \            region s limit 64 in\n\
  \              if x < y then (x + y, ref x) else (x - y, ref y)\n\
  \            end\n\
  \        in (c * 2, d) end\n\
  \      end\n\
  \  in a + !b end\n\
   fun main () = f (1, 2) + f (3, 4)\n"

(* The SSA function of [slots]' function [f], which [checked] holds. *)
let ssa_function checked (f : Slots_ir.func) =
  List.find
    (fun (func : Ssa_ir.func) -> Core_name.same_func func.name f.name)
    (Ssa_check.program checked).functions

(* [f] with [exit] applied to the moves of each exit, a jump that ends a
   region block's body, and [leave] to those of each leave. *)
let map_region_moves (ssa : Ssa_ir.func) ~exit ~leave (f : Slots_ir.func) =
  {
    f with
    blocks =
      List.map2
        (fun (block : Ssa_ir.block) (assigned : Slots_ir.block) : Slots_ir.block ->
          {
            terminator =
              (match (block.terminator, assigned.terminator) with
              | Exit _, Jump { moves } -> Jump { moves = exit moves }
              | ( ( Exit _ | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
                  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ),
                  (Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Fault) ) ->
                  assigned.terminator);
            instructions =
              List.map2
                (fun (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) ->
                  match (instruction.operation, slots) with
                  | Leave_region _, Compute compute ->
                      Slots_ir.Compute { compute with moves = leave compute.moves }
                  | (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _), (Compute _ | Call _) -> slots)
                block.instructions assigned.instructions;
          })
        ssa.blocks f.blocks;
  }

(* [f] with [change] applied to the moves of each region exit: those of
   its exits and of the leaves they enter. *)
let map_exit_moves ssa change f = map_region_moves ssa ~exit:change ~leave:change f

(* The moves of [f]'s exits and those of its leaves. *)
let exit_and_leave_moves ssa f =
  let exits = ref 0 and leaves = ref 0 in
  let counted count moves =
    count := !count + List.length moves;
    moves
  in
  ignore (map_region_moves ssa ~exit:(counted exits) ~leave:(counted leaves) f);
  (!exits, !leaves)

let nested_exits_keep_slots () =
  let _, checked, slots = assigned_exn ~basis:true nested_exits_text in
  let f = function_named slots "f" in
  let exits, leaves = exit_and_leave_moves (ssa_function checked f) f in
  Alcotest.(check (list int))
    ("moves, exit moves, leave moves and frame of f\n"
    ^ Slots_print.program (Ssa_check.program checked) slots)
    [ 7; 3; 0; 3 ]
    [ move_count f + List.length (compute_moves f); exits; leaves; f.frame ]

(* A region block giving x, which is live after it, and a constant: its one
   exit passes them to the block that leaves the region, which copies x,
   since x keeps its slot, and loads 1: two moves, both the exit's. *)
let copying_exit_text =
  "fun f (x : int) =\n\
  \  let val (a, b) = region r limit 64 in (x, 1) end in a + b + x end\n\
   fun main () = f 1 + f 2\n"

let copying_exit () =
  let _, checked, slots = assigned_exn copying_exit_text in
  let f = function_named slots "f" in
  Alcotest.(check (pair int int))
    ("exit and leave moves of f\n" ^ Slots_print.program (Ssa_check.program checked) slots)
    (2, 0)
    (exit_and_leave_moves (ssa_function checked f) f)

(* [count] values live at once and the scratch word each subtraction
   loads its constant into: a function of [count] + 1 slots, the last value
   taking x's slot as x dies, its constant a word above every live one. *)
let wide_text count =
  let names = List.init count (Printf.sprintf "a%d") in
  let values =
    String.concat "\n"
      (List.mapi (fun index name -> Printf.sprintf "  val %s = x - %d" name index) names)
  in
  Printf.sprintf "fun f (x : int) =\n let\n%s\n in\n  %s\n end\nfun main () = f 1 + f 2\n"
    values (String.concat " + " names)

let frame_at_bound () =
  let _, _, slots = assigned_exn (wide_text 255) in
  Alcotest.(check int) "frame of f" 256 (function_named slots "f").frame

let frame_over_bound () =
  let layout, checked = compiled_exn (wide_text 256) in
  match slots_of Coalesce layout checked with
  | Ok _ -> Alcotest.fail "a frame of 257 slots is assigned"
  | Error refusal ->
      Alcotest.(check string)
        "diagnostic" "f.1 needs more than the 256 slots a frame holds"
        (Slots.describe refusal)

(* A function of [count] calls, each to a sum with a constant, whose
   results all stay live to the end, where a sum of halves, no deeper than
   the parser takes, reads them. *)
let calls_text count =
  let rec sum first count =
    if count = 1 then Printf.sprintf "a%d" first
    else
      let half = count / 2 in
      Printf.sprintf "(%s + %s)" (sum first half) (sum (first + half) (count - half))
  in
  let values = List.init count (Printf.sprintf "  val a%d = g x + 1") in
  Printf.sprintf
    "fun g (x : int) = x\nfun f (x : int) =\n let\n%s\n in\n  %s\n end\nfun main () = f 1 + f 2\n"
    (String.concat "\n" values) (sum 0 count)

(* The words allocated in the minor heap while a function of [count] calls
   is refused, the same on every run: nearly all are nodes of the sets slot
   assignment builds. *)
let words_to_refuse count =
  let layout, checked = compiled_exn (calls_text count) in
  let before = Gc.minor_words () in
  match Slots.program Coalesce Compare_then_branch Add_constant Copy_operands layout checked with
  | Ok _ -> Alcotest.fail "a frame of more values than its slots is assigned"
  | Error { reason = Frame_full; func = _ } -> Gc.minor_words () -. before

let refusal_is_linear () =
  let once = words_to_refuse 1500 and fourfold = words_to_refuse 6000 in
  if fourfold > 5.0 *. once then
    Alcotest.failf "four times the calls took %.1f times the words: %.0f, %.0f"
      (fourfold /. once) once fourfold

(* Constant operands.  x stays live after each operation, so a variable
   first operand is copied to the result's place. *)

(* [put]'s append takes three slots from its result's on, above the writer it
   needs again, and nothing else lies as high. *)
let append_text =
  "fun put (w : Buffer.writer) = let val _ = Buffer.buildInto (w, <<>>) in 1 + put w end\n\
   fun lent (n : int) : Buffer.writer = case lent (n + 1) of w => if n = 0 then lent 7 else w\n\
   fun main () = put (lent 0)\n"

let subtract_text = "fun f (x : int) = (x - 1) * x\nfun main () = f 3 + f 4\n"

(* x - 1: x is copied to the result, and 1, SUB's second operand, is
   loaded into one scratch word. *)
let non_commutative_constant () =
  Alcotest.check figures "loads, copies, scratch words" (1, 1, 1)
    (constant_figures subtract_text)

(* x + 1 and 1 + x: ADD is commutative, so 1 is loaded into the result's
   place, one load and no scratch word.  x + y where only y dies: y is
   taken first, so the sum is made in its slot and nothing moves; with
   every move kept, x is copied. *)
let commutative_constant () =
  let sum = "fun f (x : int, y : int) = (x + y) * x\nfun main () = f (3, 4) + f (5, 6)\n" in
  Alcotest.check figures "x + y" (0, 0, 0) (constant_figures sum);
  Alcotest.check figures "x + y, its moves kept" (0, 1, 0)
    (constant_figures ~coalescing:Keep_moves sum);
  Alcotest.check figures "x + 1" (1, 0, 0)
    (constant_figures "fun f (x : int) = (x + 1) * x\nfun main () = f 3 + f 4\n");
  Alcotest.check figures "1 + x" (1, 0, 0)
    (constant_figures "fun f (x : int) = (1 + x) * x\nfun main () = f 3 + f 4\n")

(* x < 5: LT is not commutative, so 5 takes a scratch word; the switch on
   the bool it gives branches on its slot. *)
let comparison_constant () =
  Alcotest.check figures "loads, copies, scratch words" (1, 1, 1)
    (constant_figures "fun f (x : int) = if x < 5 then x else 2\nfun main () = f 3 + f 4\n")

(* A switch over several constants loads each into one scratch word. *)
let value_switch () =
  Alcotest.check figures "loads, copies, scratch words" (0, 0, 1)
    (constant_figures
       "fun f (x : int) = case x of 1 => 10 | 2 => 20 | 3 => 30 | _ => 0\n\
        fun main () = f 3 + f 4\n")

(* Constructors that allocate nothing, and switches by constructors.  t
   is flat: a tag word and the two payload words of B. *)
let flat_text =
  "datatype t = A of int | B of int * int\n\
   fun g (v : t) = case v of A n => n | B (_, m) => m\n\
   fun f (x : int) = g (A x) + x\n\
   fun main () = f 3 + f 4 + g (A 5)\n"

(* A x: the tag (A's number, 0) and the word B uses and A does not (0)
   loaded, x copied, since it is live after; no scratch word. *)
let flat_construction () =
  Alcotest.check figures "loads, copies, scratch words" (2, 1, 0) (constant_figures flat_text);
  (* In f, t.10 at slots 2 to 4, in the call's window: the tag in 2, x in
     3, the zero in 4. *)
  check_listing "listing"
    [
      "fun main.0 : frame 6";
      "  block 0 ():";
      "    move 1 <- 3:int.0";
      "    let t.3@1 = call f.1 (3:int) record 0 roots {}";
      "    move 3 <- 4:int.0";
      "    let t.4@3 = call f.1 (4:int) record 2 roots {}";
      "    let t.5@1 = add@int t.3 t.4";
      "    move 3 <- 0:u32.0";
      "    move 4 <- 5:int.0";
      "    move 5 <- 0:u32.0";
      "    let t.6@3 = A (5:int)";
      "    let t.7@3 = call g.2 (t.6) record 2 roots {}";
      "    let t.8@1 = add@int t.5 t.7";
      "    return 1 x1";
      "fun f.1 : frame 5";
      "  block 0 (x.9@0):";
      "    move 2 <- 0:u32.0";
      "    move 3 <- 0";
      "    move 4 <- 0:u32.0";
      "    let t.10@2 = A (x.9)";
      "    let t.11@2 = call g.2 (t.10) record 1 roots {}";
      "    let t.12@0 = add@int t.11 x.9 exchanged";
      "    return 0 x1";
      "fun g.2 : frame 4";
      "  block 0 (v.13@0):";
      "    switch v.13 scratch 3 x1";
      "  block 1 (n.14@1):";
      "    return 1 x1";
      "  block 2 (m.15@2):";
      "    return 2 x1";
    ]
    flat_text

(* The switch on v compares its tag word with each case's number, loaded
   into one scratch word. *)
let flat_switch () =
  let _, _, slots = assigned_exn flat_text in
  let g = function_named slots "g" in
  Alcotest.check figures "loads, copies, scratch words" (0, 0, 1)
    (loads g, copies g, scratch_words g)

(* An enumeration's switch compares its one word the same way. *)
let enumeration_switch () =
  Alcotest.check figures "loads, copies, scratch words" (0, 0, 1)
    (constant_figures
       "datatype c = R | G | B\n\
        fun f (c : c) = case c of R => 1 | G => 2 | B => 3\n\
        fun main () = f G + f B\n")

(* W x, W the one constructor of w: its word is x's, so the result takes
   x's slot where x dies and nothing moves; where x stays live, one copy. *)
let untagged_in_place () =
  let text use =
    Printf.sprintf
      "datatype w = W of int\n\
       fun g (v : w) = case v of W a => a\n\
       fun f (x : int) = g (W x)%s\n\
       fun main () = f 3 + f 4 + g (W 5)\n"
      use
  in
  Alcotest.check figures "x dies" (0, 0, 0) (constant_figures (text ""));
  Alcotest.check figures "x stays live" (0, 1, 0) (constant_figures (text " + x"))

(* Root maps.  x, of the boxed l whose N is null and so a nullable
   reference, is live across the call of h in slot 0: the call's root
   map.  Each N is the null word. *)
let nullable_text =
  "datatype l = N | C of int * l\n\
   fun h (y : int) = y + 1\n\
   fun g (x : l, y : int) = (h y, x)\n\
   fun main () = let val _ = g (N, 2) in g (N, h 3) end\n"

let root_maps () =
  let _, _, slots = assigned_exn nullable_text in
  let g = function_named slots "g" in
  let maps =
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute _ -> None
            | Call { roots; _ } -> Some roots)
          block.instructions)
      g.blocks
  in
  Alcotest.(check (list (list int))) "root maps of g" [ [ 0 ] ] maps

(* A reference passed only to a dead parameter: the join after the [if]
   takes a or b and nothing reads it, so b, the argument of the jump that
   follows the call of g, is not live across that call.  The call's map
   is empty, as is the map of the reservation of [ref 3] right after it,
   which the two must agree on below the call's record. *)
let dead_parameter_text =
  "fun main () =\n\
  \  let\n\
  \    val a = ref 0\n\
  \    val b = ref 1\n\
  \    val g = fn () => ()\n\
  \    val _ = if !a = 1 then a else (g (); b)\n\
  \  in\n\
  \    !(ref 3)\n\
  \  end\n"

let dead_parameter_roots () =
  let _, _, slots = assigned_exn ~basis:true dead_parameter_text in
  let main = function_named slots "main" in
  let maps =
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute _ -> None
            | Call { roots; _ } -> Some roots)
          block.instructions)
      main.blocks
  in
  Alcotest.(check (list (list int))) "root maps of main's calls" [ [] ] maps

(* Boxed datatypes *)

let list_text =
  "datatype l = N | C of int * l\n\
   fun len (x : l) = case x of N => 0 | C (_, t) => 1 + len t\n\
   fun f (n : int) = let val y = C (n, N) val z = C (n, y) in len z + len y end\n\
   fun main () = f 2 + f 3\n"

(* Each cons cell of f reserves its payload and header words, a
   collection point whose root map is the references live on entry: none
   at y's, y's slot at z's, since y is live across z's allocation. *)
let reservations () =
  let _, _, slots = assigned_exn list_text in
  let f = function_named slots "f" in
  let first name =
    match
      List.find_opt
        (fun (value : Slots_ir.value) ->
          String.starts_with ~prefix:(name ^ ".") (Core_name.var_text value.var))
        f.values
    with
    | Some value -> value.first
    | None -> Alcotest.fail ("no value " ^ name)
  in
  let found =
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute { reservation = Some { words; roots }; _ } -> Some (words, roots)
            | Compute { reservation = None; _ } | Call _ -> None)
          block.instructions)
      f.blocks
  in
  let cell = Image.object_header_words + 2 in
  Alcotest.(check (list (pair int (list int))))
    "reservations of f"
    [ (cell, []); (cell, [ first "y" ]) ]
    found

(* Forbidden samples *)

let map_function name change (slots : Slots_ir.program) =
  let named (func : Slots_ir.func) =
    String.starts_with ~prefix:(name ^ ".") (Core_name.func_text func.name)
  in
  if not (List.exists named slots.functions) then
    Alcotest.fail ("no function " ^ name ^ " to change: is it built in its caller?");
  {
    Slots_ir.functions =
      List.map
        (fun (func : Slots_ir.func) ->
          if named func then change func else func)
        slots.functions;
  }

let map_blocks change (func : Slots_ir.func) =
  { func with blocks = List.mapi change func.blocks }

let map_instructions change =
  map_blocks (fun _ (block : Slots_ir.block) ->
      { block with instructions = List.map change block.instructions })

let move_value var_name first (func : Slots_ir.func) =
  let named (value : Slots_ir.value) =
    String.starts_with ~prefix:(var_name ^ ".") (Core_name.var_text value.var)
  in
  if not (List.exists named func.values) then
    Alcotest.fail
      (Printf.sprintf "no value %s to move among %s" var_name
         (String.concat " " (List.map (fun (value : Slots_ir.value) -> Core_name.var_text value.var) func.values)));
  {
    func with
    values =
      List.map
        (fun (value : Slots_ir.value) ->
          if String.starts_with ~prefix:(var_name ^ ".") (Core_name.var_text value.var)
          then { value with first }
          else value)
        func.values;
  }

let refused_by ?basis invariant text name change () =
  let layout, checked, slots = assigned_exn ?basis text in
  match Slots_check.check layout checked (map_function name change slots) with
  | Ok _ -> Alcotest.fail "the changed assignment is accepted"
  | Error failure ->
      Alcotest.(check string)
        "invariant"
        (Slots_check.invariant_name invariant)
        (Slots_check.invariant_name failure.invariant)

(* The same exit without its moves leaves its results' slots holding
   other words. *)
let exit_without_moves () =
  let layout, checked, slots = assigned_exn copying_exit_text in
  let ssa = ssa_function checked (function_named slots "f") in
  match
    Slots_check.check layout checked
      (map_function "f" (map_exit_moves ssa (fun _ -> [])) slots)
  with
  | Ok _ -> Alcotest.fail "the changed assignment is accepted"
  | Error failure ->
      Alcotest.(check string)
        "invariant"
        (Slots_check.invariant_name Simultaneous)
        (Slots_check.invariant_name failure.invariant)

(* A comparison of two i64 values copies its first operand's pair to the
   result's slot before it compares, so the word above the result is
   written too: k, live after it, must not be there. *)
let compare64_text =
  "fun f (a : i64, x : int, k : int, b : i64) =\n\
  \  let val c = a < b in if c then k else (if a = b then k + 1 else 2) end\n\
   fun main () = f (1, 2, 3, 4) + f (5, 6, 7, 8)\n"

let first_of (func : Slots_ir.func) name =
  match
    List.find_map
      (fun (value : Slots_ir.value) ->
        if String.starts_with ~prefix:(name ^ ".") (Core_name.var_text value.var)
        then Some value.first
        else None)
      func.values
  with
  | Some first -> first
  | None -> Alcotest.fail ("no value " ^ name)

(* Puts [var_name] in the slot below [below_name]'s. *)
let move_below var_name below_name func = move_value var_name (first_of func below_name - 1) func

(* Puts [var_name] in [onto_name]'s first slot. *)
let move_onto var_name onto_name func = move_value var_name (first_of func onto_name) func

let jump_swap_text =
  "fun loop (a : int, b : int, n : int) = if n = 0 then a else loop (b, a, n - 1)\n\
   fun main () = loop (1, 2, 3) + loop (4, 5, 6)\n"

(* A read of a ref: the field load reads the ref's slot, so its result
   must not be there, though the ref is dead after it. *)
let load_text =
  "fun f (r : int ref, k : int) = let val x = !r in x + k end\n\
   fun main () = f (ref 1, 2) + f (ref 3, 4)\n"

(* An assignment of a constant: the field store reads the scratch word
   the constant is loaded into. *)
let store_text =
  "fun f (r : int ref, k : int) = (r := 5; k)\n\
   fun main () = f (ref 1, 2) + f (ref 3, 4)\n"

(* Changes the moves and scratch words of every computation that has
   scratch words: in subtract_text's [f] that is x - 1, in store_text's
   [f] the store of the constant. *)
let change_scratch change =
  map_instructions (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute { form; reservation; moves; scratch = Some scratch; step_roots } ->
          let moves, scratch = change moves scratch in
          Compute { form; reservation; moves; scratch = Some scratch; step_roots }
      | Compute { scratch = None; _ } | Call _ -> instruction)

let is_load (move : Slots_ir.move) =
  match move.source with Constant_word _ -> true | Slot _ -> false

(* Puts the scratch words, and the load into them, at [first]. *)
let scratch_at first =
  change_scratch (fun moves (scratch : Slots_ir.scratch) ->
      ( List.map
          (fun (move : Slots_ir.move) -> if is_load move then { move with destination = first } else move)
          moves,
        { scratch with first } ))

(* Values put where their one move would take them. *)

(* i + 1 is the loop's next i, which the constant in front would put in
   another slot: i is taken first, 1 loaded into a scratch word, and the
   sum is made in i's slot, so the jump back moves nothing. *)
let increment_text =
  "fun loop (i : int, n : int) : int = if i < n then loop (i + 1, n) else i\n\
   fun f (n : int) = loop (0, n)\n\
   fun main () = f 3 + f 4\n"

let increment_in_place () =
  let moved coalescing =
    let _, _, slots = assigned_exn ~coalescing increment_text in
    let f = function_named slots "f" in
    (move_count f + copies f, f.frame)
  in
  let kept, frame = moved Keep_moves in
  Alcotest.(check (pair int int)) "a move fewer, the frame the same" (kept - 1, frame)
    (moved Coalesce)

(* A test and its branch in one instruction. *)

(* x and y are read by the branch, after the product and the call, so they
   keep their slots up to it: z's result, made when both would else be dead,
   takes neither. *)
let fused_text =
  "fun g (n : int) = if n = 0 then 0 else 1 + g (n - 1)\n\
   fun f (x : int, y : int, k : int) =\n\
  \  let val below = x < y\n\
  \      val z = k * k\n\
  \      val w = g z\n\
  \  in if below then w else z end\n\
   fun main () = f (1, 2, 3) + f (4, 3, 2)\n"

(* The comparisons made one instruction with their branch, in a program. *)
let fused_tests checked =
  let fused (block : Ssa_ir.block) =
    match block.terminator with
    | Compare_branch _ -> true
    | Jump _ | Exit _ | Switch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        false
  in
  List.concat_map (fun (func : Ssa_ir.func) -> func.blocks) (Ssa_check.program checked).functions
  |> List.filter fused |> List.length

let fused_operands_live () =
  let _, checked, slots = assigned_exn ~branches:Compare_and_branch fused_text in
  let f = function_named slots "f" in
  Alcotest.(check bool) "the comparison has no value" false
    (List.exists
       (fun ({ var; _ } : Slots_ir.value) ->
         String.starts_with ~prefix:"below" (Core_name.var_text var))
       f.values);
  Alcotest.(check int) "comparisons made with their branch" 2 (fused_tests checked);
  List.iter
    (fun operand ->
      List.iter
        (fun later ->
          if first_of f operand = first_of f later then
            Alcotest.failf "%s takes the slot of %s, which the branch reads" later operand)
        [ "z"; "w" ])
    [ "x"; "y" ]

(* The checker refuses the same assignment with z in x's slot. *)
let fused_operand_reused () =
  let layout, checked, slots = assigned_exn ~branches:Compare_and_branch fused_text in
  let x = first_of (function_named slots "f") "x" in
  match Slots_check.check layout checked (map_function "f" (move_value "z" x) slots) with
  | Ok _ -> Alcotest.fail "a slot the branch reads was given to another value"
  | Error failure ->
      Alcotest.(check string) "invariant"
        (Slots_check.invariant_name No_clobber)
        (Slots_check.invariant_name failure.invariant)

(* A comparison whose result something else reads keeps its instruction. *)
let read_result_kept () =
  let _, checked, _ =
    assigned_exn ~branches:Compare_and_branch
      "fun f (x : int, y : int) =\n\
      \  let val below = x < y in (if below then x else y, below) end\n\
       fun main () = #1 (f (1, 2)) + #1 (f (4, 3))\n"
  in
  Alcotest.(check int) "comparisons made with their branch" 0 (fused_tests checked)

(* i + 1 is made in i's slot by one step that loads nothing: no move, no
   scratch word. *)
let constant_added_in_place () =
  let f_of additions =
    let _, _, slots = assigned_exn ~additions increment_text in
    function_named slots "f"
  in
  let f = f_of Add_constant in
  let forms =
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with
            | Compute { form; scratch; moves; _ } ->
                if form = Constant_added then Some (scratch = None && moves = []) else None
            | Call _ -> None)
          block.instructions)
      f.blocks
  in
  Alcotest.(check (list bool)) "one addition, with no move and no scratch word" [ true ] forms;
  let off = f_of Load_constant in
  Alcotest.(check int) "moves, as with the constant in a scratch word"
    (move_count off + copies off)
    (move_count f + copies f)

let add_constants =
  map_instructions (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute compute -> Compute { compute with form = Constant_added }
      | Call _ -> instruction)

(* The array and the index of an element's read lie side by side as the
   function's parameters, so the read copies neither, though both live on;
   with [i] after a [k] no one reads, the index alone is copied beside its
   array, over [k]. *)
let side_by_side_text =
  "fun f (a : int array, i : int, k : int) = Array.sub (a, i) + i + k + Array.length a\n\
   fun main () = let val a = Array.array (3, 0) in f (a, 1, 2) + f (a, 2, 1) end\n"

let index_apart_text =
  "fun f (a : int array, k : int, i : int) = Array.sub (a, i)\n\
   fun main () = let val a = Array.array (3, 0) in f (a, 1, 2) + f (a, 2, 1) end\n"

(* An element's write reads the array and the index from one run, here the
   function's own parameters, and the element from its own slot. *)
let write_text =
  "fun f (a : int array, i : int, x : int) = Array.update (a, i, x)\n\
   fun main () = let val a = Array.array (3, 0) in (f (a, 1, 2); f (a, 2, 1); 0) end\n"

(* The first two parameters exchanged in the run, both dying: a cycle, whose
   copies with a temporary are no fewer than a run apart takes. *)
let crossed_text =
  "fun f (i : int, a : int array) = Array.sub (a, i)\n\
   fun main () = let val a = Array.array (3, 0) in f (1, a) + f (2, a) end\n"

(* Two reads of one array at two indexes, none beside it: the second run
   finds the array where the first put it, unless a call or a collection
   came between, or its slot was taken. *)
let read_twice between =
  Printf.sprintf
    "fun g (x : int) = x + 1\n\
     fun f (i : int, a : int array, k : int, j : int) =\n\
    \  let val x = Array.sub (a, i) %s in x + Array.sub (a, j) + k end\n\
     fun main () = let val a = Array.array (3, 0) in f (1, a, 2, 0) + f (2, a, 1, 0) + g 1 end\n"
    between

(* The array of the first read dies there, and b is loaded after it. *)
let read_two_text =
  "fun f (i : int, a : int array, p : int array ref, j : int) =\n\
  \  let val x = Array.sub (a, i) val b = !p in x + Array.sub (b, j) + j end\n\
   fun main () = let val a = Array.array (3, 0) in f (1, a, ref a, 0) + f (2, a, ref a, 0) end\n"

(* Two arrays loaded one after the other and read in one loop at two
   indexes.  The copies are the off switch's, whose runs no slot is kept free
   for, so one index alone finds the slot beside its array. *)
let two_arrays_text =
  "fun f (n : int, p : int array ref, q : int array ref, u : int, v : int, w : int) =\n\
  \  let val a = !p val m = n * w val b = !q\n\
  \      fun go (i : int, j : int, s : int) =\n\
  \        if i < m then go (i + 1, j + 1, s + Array.sub (a, i) + Array.sub (b, j))\n\
  \        else s + n + w + Array.length (!p) + Array.length (!q)\n\
  \  in go (u, v, 0) end\n\
   fun main () =\n\
  \  let val a = Array.array (3, 0) in f (2, ref a, ref a, 0, 0, 1) + f (1, ref a, ref a, 0, 0, 1) end\n"

(* Two element accesses of one array, read where they lie, save every copy: the
   array and two indexes, as the second copy of the array is one that the
   first run left in its slot. *)
let element_operands_in_place () =
  let moves elements =
    let _, _, slots = assigned_exn ~basis:true ~elements (read_twice "") in
    let count = ref 0 in
    let counted moves scratch =
      count := !count + List.length (List.filter (fun move -> not (is_load move)) moves);
      (moves, scratch)
    in
    List.iter (fun func -> ignore (change_scratch counted func)) slots.functions;
    !count
  in
  Alcotest.(check int) "the copies that an access in its place saves" 3
    (moves Copy_operands - moves Access_in_place)

let operands_in_their_run () =
  let copied coalescing text =
    let _, _, slots = assigned_exn ~basis:true ~coalescing text in
    copies (function_named slots "f")
  in
  List.iter
    (fun (name, text, kept, coalesced) ->
      Alcotest.(check (pair int int))
        name (kept, coalesced)
        (copied Keep_moves text, copied Coalesce text))
    [
      ("side by side", side_by_side_text, 2, 0);
      ("the index apart", index_apart_text, 2, 1);
      ("a write", write_text, 2, 0);
      ("crossed", crossed_text, 2, 1);
      ("read twice", read_twice "", 4, 3);
      ("read twice with a call between", read_twice "val k = k + g i", 4, 4);
      ("read twice with a collection between", read_twice "val r = ref x val x = !r", 4, 4);
      ("two arrays in a loop", two_arrays_text, 6, 5);
    ]

(* The frame of [f] is near the bound with every move kept, and room for a
   run beside [count] live values would take it past: [f] is then assigned
   with every move kept, and refused no more than without coalescing. *)
let full_frame_text count =
  let names = List.init count (Printf.sprintf "v%d") in
  let lines =
    List.mapi (fun index name -> Printf.sprintf "val %s = x * %d" name (index + 2)) names
  in
  Printf.sprintf
    "fun f (a : (int * int * int * int) array, i : int, x : int) =\n\
     let\n%s\n\
     val (p, q, r, s) = Array.sub (a, i * 1) val _ = Array.update (a, i * 1, (s, r, q, p))\n\
     val (p, q, r, s) = Array.sub (a, i * 2) val _ = Array.update (a, i * 2, (s, r, q, p))\n\
     in %s end\n\
     fun main () =\n\
    \  let val a = Array.array (4, (0, 1, 2, 3)) in f (a, 0, 1) + f (a, 0, 2) end\n"
    (String.concat "\n" lines)
    (String.concat " + " names)

let full_frame_kept () =
  let frame coalescing count =
    let layout, checked = compiled_exn ~basis:true (full_frame_text count) in
    match slots_of coalescing layout checked with
    | Ok slots -> Some (function_named slots "f").frame
    | Error _ -> None
  in
  let frames =
    List.init 14 (fun index -> (frame Keep_moves (232 + index), frame Coalesce (232 + index)))
  in
  let some_count holds = List.exists holds frames in
  Alcotest.(check bool)
    "refused only with coalescing" false
    (some_count (fun (kept, coalesced) -> kept <> None && coalesced = None));
  Alcotest.(check bool)
    "wider with coalescing where there is room" true
    (some_count (fun (kept, coalesced) -> kept <> None && coalesced > kept));
  Alcotest.(check bool)
    "as with every move kept where there is none" true
    (some_count (fun (kept, coalesced) -> kept <> None && coalesced = kept))

(* t stays live in [f] beside its payload x and dies in [g], where x and y
   lie in t's own words. *)
let payload_text =
  "datatype t = T of int * int | U of int\n\
   fun h (t : t) = case t of T _ => 1 | U _ => 2\n\
   fun f (t : t) = case t of T (x, y) => h t + x + y | U z => z\n\
   fun g (t : t) = case t of T (x, y) => x - y | U z => z\n\
   fun main () = f (T (1, 2)) + f (U 3) + g (T (4, 5)) + g (U 6)\n"

let payload_in_place () =
  let slot coalescing name var =
    let _, _, slots = assigned_exn ~coalescing payload_text in
    first_of (function_named slots name) var
  in
  Alcotest.(check (list int)) "t, x and y where t dies" [ 0; 1; 2 ]
    (List.map (slot Coalesce "g") [ "t"; "x"; "y" ]);
  Alcotest.(check bool) "x apart from t where t lives on" true (slot Coalesce "f" "x" > 2);
  Alcotest.(check bool) "x apart from t with every move kept" true (slot Keep_moves "g" "x" > 2)

(* x, a reference, takes the slot of v, the option it was matched out of,
   and lives across a call, whose map must name the slot x shares. *)
let shared_root_text =
  "fun h (n : int) : int = if n = 0 then 0 else h (n - 1) + 1\n\
   fun f (k : int, v : int ref option) =\n\
  \  case v of SOME x => h k + h 1 + !x | NONE => k\n\
   fun main () = f (1, SOME (ref 2)) + f (3, NONE)\n"

(* The root maps the calls have when nothing shares a slot. *)
let maps_before_sharing (f : Slots_ir.func) =
  let _, _, apart = assigned_exn ~basis:true ~coalescing:Keep_moves shared_root_text in
  let before =
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with Call { roots; _ } -> Some roots | Compute _ -> None)
          block.instructions)
      (function_named apart "f").blocks
    |> ref
  in
  map_instructions
    (fun (instruction : Slots_ir.instruction) ->
      match (instruction, !before) with
      | Call call, roots :: rest ->
          before := rest;
          Call { call with roots }
      | (Call _ | Compute _), _ -> instruction)
    f

let exchange_all =
  map_instructions (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute compute -> Compute { compute with form = Exchanged }
      | Call _ -> instruction)

let forbidden_sharing =
  [
    ( "a case parameter in the words of a subject live on its edge",
      Slots_check.No_clobber,
      payload_text,
      "f",
      move_value "x" 1 );
    ("a case parameter in another word of its subject", Operand_overlap, payload_text, "g",
     fun f -> move_value "y" 1 (move_value "x" 2 f));
    ("a run over a live operand", No_clobber, side_by_side_text, "f", scratch_at 1);
    ("a root map from before the sharing", Root_maps, shared_root_text, "f", maps_before_sharing);
    ("a subtraction's operands exchanged", Shape, subtract_text, "f", exchange_all);
    ("a constant added by a comparison", Shape, increment_text, "f", add_constants);
  ]

(* Two datatypes whose constructors share their names, a constant of each
   passed to [f]: the constants print alike, but S.B is word 1 and T.B
   word 0. *)
let alike_constructors_text =
  "structure S = struct datatype t = A | B end\n\
   structure T = struct datatype t = B | A end\n\
   fun f (x : S.t, y : T.t, k : int) =\n\
  \  (case x of S.A => 0 | S.B => k) + (case y of T.A => 1 | T.B => k)\n\
   fun main () = f (S.B, T.B, 2) + f (S.A, T.A, 3)\n"

let constructed : Core_ir.constant -> bool = function
  | Constructed _ -> true
  | Integer _ | Float _ | Bool _ | Char _ | Object _ -> false

(* Exchanges the constants of the first two constructor loads of every
   call, each load keeping its word. *)
let swap_constructor_loads =
  map_instructions (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Call { record; moves; roots } ->
          let loaded =
            List.filter_map
              (fun (move : Slots_ir.move) ->
                match move.source with
                | Constant_word { constant; _ } when constructed constant -> Some constant
                | Constant_word _ | Slot _ -> None)
              moves
          in
          let swapped =
            ref
              (match loaded with
              | first :: second :: rest -> second :: first :: rest
              | _ -> Alcotest.fail "a call without two constructor loads")
          in
          let moves =
            List.map
              (fun (move : Slots_ir.move) ->
                match (move.source, !swapped) with
                | Constant_word { constant = old; word }, constant :: rest when constructed old ->
                    swapped := rest;
                    { move with source = Constant_word { constant; word } }
                | (Constant_word _ | Slot _), _ -> move)
              moves
          in
          Call { record; moves; roots }
      | Compute _ -> instruction)

let forbidden_constants =
  [
    ( "alike-named constructors of two datatypes exchanged",
      Slots_check.Simultaneous,
      alike_constructors_text,
      "main",
      swap_constructor_loads );
    ( "a constant operand not loaded",
      Slots_check.Simultaneous,
      subtract_text,
      "f",
      change_scratch (fun moves scratch ->
          (List.filter (fun move -> not (is_load move)) moves, scratch)) );
    ("a load over a live value", No_clobber, subtract_text, "f", scratch_at 0);
    ("a load outside the frame", Frame_bound, subtract_text, "f", scratch_at 3);
    ( "a two-address copy over the scratch word",
      Simultaneous,
      subtract_text,
      "f",
      change_scratch (fun moves (scratch : Slots_ir.scratch) ->
          ( List.map
              (fun (move : Slots_ir.move) ->
                if is_load move then move else { move with destination = scratch.first })
              moves,
            scratch )) );
  ]

(* Field loads and stores, typed with the Basis around them. *)
let forbidden_fields =
  [
    ("a loaded leaf over its ref", Slots_check.Operand_overlap, load_text, "f", move_onto "x" "r");
    ( "a stored constant not loaded",
      Simultaneous,
      store_text,
      "f",
      change_scratch (fun moves scratch ->
          (List.filter (fun move -> not (is_load move)) moves, scratch)) );
    ("a stored constant's scratch word over the ref", No_clobber, store_text, "f", scratch_at 0);
  ]

(* A read of a pair element: its one step writes both leaves, t.9 and
   t.10, which take one run of slots. *)
let element_read_text =
  "fun f (a : (int * int) array, i : int) = let val (x, y) = Array.sub (a, i) in x + y + i end\n\
   fun main () = f (Array.array (2, (1, 2)), 1) + f (Array.array (3, (4, 5)), 2)\n"

(* A write of an element: the array and the index are copied into scratch
   words, which the step reads, and the value stays where it was made; k is
   live across it. *)
let element_write_text =
  "fun f (i : int, a : int array, k : int) = (Array.update (a, i, k + 1); k)\n\
   fun main () = f (1, Array.array (2, 1), 3) + f (2, Array.array (3, 4), 5)\n"

(* Puts the value named exactly [var_text] in a new slot at the top of
   the frame. *)
let move_to_top var_text (func : Slots_ir.func) =
  if not (List.exists (fun (value : Slots_ir.value) -> Core_name.var_text value.var = var_text) func.values)
  then Alcotest.fail ("no value " ^ var_text);
  {
    func with
    frame = func.frame + 1;
    values =
      List.map
        (fun (value : Slots_ir.value) ->
          if Core_name.var_text value.var = var_text then { value with first = func.frame } else value)
        func.values;
  }

(* Moves the scratch words, and every move into them, onto [var_name]'s
   first slot. *)
let scratch_onto var_name func =
  let first = first_of func var_name in
  change_scratch
    (fun moves (scratch : Slots_ir.scratch) ->
      let shifted destination =
        if destination >= scratch.first && destination < scratch.first + scratch.words then
          destination - scratch.first + first
        else destination
      in
      ( List.map (fun (move : Slots_ir.move) -> { move with destination = shifted move.destination }) moves,
        { scratch with first } ))
    func

(* Every run but the first without the move that loads its first word. *)
let later_runs_not_loaded func =
  let seen = ref false in
  change_scratch
    (fun moves scratch ->
      let loads_first (move : Slots_ir.move) = move.destination = scratch.first in
      let kept =
        if !seen then List.filter (fun move -> not (loads_first move)) moves else moves
      in
      seen := true;
      (kept, scratch))
    func

(* The second run in the slots of the first, with only its index loaded,
   from [index]'s slot. *)
let second_run_in_first index func =
  let source = Slots_ir.Slot (first_of func index) in
  let first = ref None in
  change_scratch
    (fun moves (scratch : Slots_ir.scratch) ->
      match !first with
      | None ->
          first := Some scratch.first;
          (moves, scratch)
      | Some first -> ([ { Slots_ir.destination = first + 1; source } ], { scratch with first }))
    func

(* The first run in slots of its own at the top of the frame. *)
let first_run_to_top (func : Slots_ir.func) =
  let seen = ref false in
  let changed =
    change_scratch
      (fun moves (scratch : Slots_ir.scratch) ->
        if !seen then (moves, scratch)
        else begin
          seen := true;
          ( List.map
              (fun (move : Slots_ir.move) ->
                { move with destination = move.destination - scratch.first + func.frame })
              moves,
            { scratch with first = func.frame } )
        end)
      func
  in
  { changed with frame = func.frame + 2 }

(* A new array of refs: its ALLOCN collects once the length and the
   initial element are placed at the result's place, so its step's root
   map holds y, a reference live across it, and the copied element at
   a's second word; x, whose last use it is, is in no map. *)
let new_array_text =
  "fun f (n : int, x : int ref, y : int ref) =\n\
  \  let val a = Array.array (n, x) in Array.length a + !y end\n\
   fun main () = f (2, ref 1, ref 2) + f (3, ref 3, ref 4)\n"

(* A new array of pairs: the copied element's reference is its second
   word, at a's third. *)
let new_array_pair_text =
  "fun f (n : int, k : int, r : int ref) =\n\
  \  let val a = Array.array (n, (k, r)) in Array.length a end\n\
   fun main () = f (2, 1, ref 1) + f (3, 2, ref 2)\n"

let step_roots_of (func : Slots_ir.func) =
  List.concat_map
    (fun (block : Slots_ir.block) ->
      List.filter_map
        (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute { step_roots; _ } -> step_roots
          | Call _ -> None)
        block.instructions)
    func.blocks

let new_array_roots () =
  let _, _, slots = assigned_exn ~basis:true new_array_text in
  let f = function_named slots "f" in
  Alcotest.(check (list (list int)))
    "step root maps of f"
    [ List.sort Int.compare [ first_of f "y"; first_of f "a" + 1 ] ]
    (step_roots_of f)

let new_array_pair_roots () =
  let _, _, slots = assigned_exn ~basis:true new_array_pair_text in
  let f = function_named slots "f" in
  Alcotest.(check (list (list int)))
    "step root maps of f"
    [ [ first_of f "a" + 2 ] ]
    (step_roots_of f)

(* A builder's array of zeros, made by the body of Vector.fromList at an
   element of refs: its ALLOCN collects once the length and the zero
   element are placed at the result's place, so its step's root map holds
   xs, the list the body still walks after it, and none of the zeros at
   a's second word, which are no reference.  Two calls of each keep the
   body and f functions of their own. *)
let zeroed_array_text =
  "fun f (xs : int ref list, ys : int ref list) =\n\
  \  Vector.length (Vector.fromList xs) + Vector.length (Vector.fromList ys)\n\
   fun main () = f ([ref 1, ref 2], []) + f ([ref 3], [ref 4])\n"

let zeroed_array_roots () =
  let _, _, slots = assigned_exn ~basis:true zeroed_array_text in
  let body = function_named slots "vectorFromList" in
  Alcotest.(check (list (list int)))
    "step root maps of the body"
    [ [ first_of body "xs" ] ]
    (step_roots_of body)

(* The array of zeros of [Vector.concat]'s body: its step's root map holds
   vs, the list whose vectors the body still copies after it. *)
let concat_text =
  "fun f (vs : int ref vector list, ws : int ref vector list) =\n\
  \  Vector.length (Vector.concat vs) + Vector.length (Vector.concat ws)\n\
   fun main () = let val v = Vector.fromList [ref 1] in f ([v, v], []) + f ([v], [v]) end\n"

let concat_roots () =
  let _, _, slots = assigned_exn ~basis:true concat_text in
  let body = function_named slots "vectorConcat" in
  Alcotest.(check (list (list int)))
    "step root maps of the body"
    [ [ first_of body "vs" ] ]
    (step_roots_of body)

(* Changes the root map of each step that collects by [change], given the
   function. *)
(* A heap build between a ref's parameter and its read. *)
let build_text =
  "fun f (x : u8, y : int ref) =\n\
  \  let val b = Bytes.buildHeap <<x:u8, 1:u8>> in\n\
  \  (case b of <<_:u8, z:u8>> => U8.toInt z | _ => 0) + !y end\n\
   fun main () = f (0w2, ref 1) + f (0w3, ref 3)\n"

(* A heap build that copies a view no one reads after it. *)
let copying_build_text =
  "fun f (x : u8, a : bytes, y : int ref) =\n\
  \  let val b = Bytes.buildHeap <<a:bytes, x:u8>> in\n\
  \  (case b of <<_:u8, z:u8, _:bytes>> => U8.toInt z | _ => 0) + !y end\n\
   fun main () = let val a = Bytes.buildHeap <<1:u8>> in f (0w2, a, ref 1) + f (0w3, a, ref 3) end\n"

(* Leaves out of the root map of each step that collects the first of the
   scratch words, the owner of the first view a build copies. *)
let without_copied_owner func =
  map_instructions
    (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute ({ step_roots = Some roots; scratch = Some { first; words = _ }; _ } as compute) ->
          Compute { compute with step_roots = Some (List.filter (fun root -> root <> first) roots) }
      | Compute _ | Call _ -> instruction)
    func

let change_step_roots change func =
  map_instructions
    (fun (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute compute when Option.is_some compute.step_roots ->
          Compute { compute with step_roots = change func compute.step_roots }
      | Compute _ | Call _ -> instruction)
    func

let without_slot slot = Option.map (List.filter (fun root -> root <> slot))

(* Element reads and writes, typed with the Basis around them. *)
let forbidden_elements =
  [
    ( "a new array's root map missing a reference live across it",
      Slots_check.Root_maps,
      new_array_text,
      "f",
      change_step_roots (fun func -> without_slot (first_of func "y")) );
    ( "a new array's root map missing its copied initial element",
      Root_maps,
      new_array_text,
      "f",
      change_step_roots (fun func -> without_slot (first_of func "a" + 1)) );
    ( "a new array without its step's root map",
      Root_maps,
      new_array_text,
      "f",
      change_step_roots (fun _ _ -> None) );
    ( "a new array's root map holding its length",
      Root_maps,
      new_array_text,
      "f",
      change_step_roots (fun func roots ->
          Option.map (fun roots -> List.sort Int.compare (first_of func "a" :: roots)) roots) );
    ( "an array of zeros' root map missing the list live across it",
      Root_maps,
      zeroed_array_text,
      "vectorFromList",
      change_step_roots (fun func -> without_slot (first_of func "xs")) );
    ( "a concatenation's root map missing the list of its vectors",
      Root_maps,
      concat_text,
      "vectorConcat",
      change_step_roots (fun func -> without_slot (first_of func "vs")) );
    ( "an array of zeros' root map holding its zero element",
      Root_maps,
      zeroed_array_text,
      "vectorFromList",
      change_step_roots (fun func roots ->
          Option.map (fun roots -> List.sort Int.compare ((first_of func "a" + 1) :: roots)) roots) );
    ( "a build's root map missing the ref live across it",
      Root_maps,
      build_text,
      "f",
      change_step_roots (fun func -> without_slot (first_of func "y")) );
    ( "a build's root map missing the owner of a view it copies",
      Root_maps,
      copying_build_text,
      "f",
      without_copied_owner );
    ( "a build's root map holding a field",
      Root_maps,
      build_text,
      "f",
      change_step_roots (fun func roots ->
          Option.map (fun roots -> List.sort Int.compare (first_of func "x" :: roots)) roots) );
    ( "a build without its reserve's root map",
      Root_maps,
      build_text,
      "f",
      change_step_roots (fun _ _ -> None) );
    ("an element read's leaves apart", Slots_check.Result_run, element_read_text, "f", move_to_top "t.10");
    ( "an element write's scratch words over a live value",
      No_clobber,
      element_write_text,
      "f",
      scratch_onto "k" );
    ( "a run's word left out though its slot does not hold it",
      Simultaneous,
      read_twice "",
      "f",
      first_run_to_top );
    ( "a run's word left out where a dead value's word in the same slot stays",
      Simultaneous,
      read_two_text,
      "f",
      fun func -> second_run_in_first "j" (move_onto "b" "a" func) );
    ( "a run not loaded after a call",
      Simultaneous,
      read_twice "val k = k + g i",
      "f",
      later_runs_not_loaded );
    ( "a run not loaded after a collection",
      Simultaneous,
      read_twice "val r = ref x val x = !r",
      "f",
      later_runs_not_loaded );
    ( "an element write's scratch words over the element",
      No_clobber,
      element_write_text,
      "f",
      scratch_onto "t" );
    ( "an element write's array not copied to scratch",
      Simultaneous,
      element_write_text,
      "f",
      change_scratch (fun moves (scratch : Slots_ir.scratch) ->
          ( List.filter
              (fun (move : Slots_ir.move) ->
                match move.source with
                | Slot _ -> move.destination <> scratch.first
                | Constant_word _ -> true)
              moves,
            scratch )) );
  ]

(* Closure code [g], entered with its closure in slot 0, loads its
   capture [k] from that closure on entry. *)
let closure_text =
  "fun main () =\n\
  \  let val k = 5\n\
  \      fun g (x : int) = x + k\n\
  \      fun app (h : int -> int) = h 1 + h 2\n\
  \  in app g end\n"

let forbidden =
  forbidden_constants
  @ [
    ( "a capture loaded over its closure",
      Slots_check.Entry_parameters,
      closure_text,
      "g",
      move_value "k" 0 );
    ( "overlapping live values",
      Slots_check.No_clobber,
      loop_text,
      "sum",
      move_value "t" 0 );
    ( "an entry parameter moved",
      Entry_parameters,
      loop_text,
      "sum",
      fun func -> move_value "acc" 3 { func with frame = 4 } );
    ("a frame over the bound", Frame_bound, loop_text, "sum", fun func -> { func with frame = 257 });
    ( "a value without a slot",
      Value_slots,
      loop_text,
      "sum",
      fun func ->
        match func.values with
        | [] -> func
        | _ :: values -> { func with values } );
    ( "a result on its second operand",
      Operand_overlap,
      in_place_text,
      "g",
      fun func -> move_value "t" 1 func );
    ( "moves run in order, not simultaneously",
      Simultaneous,
      jump_swap_text,
      "loop",
      map_blocks (fun _ (block : Slots_ir.block) ->
          match block.terminator with
          | Jump _ ->
              {
                block with
                terminator =
                  Jump
                    {
                      moves =
                        [
                          { destination = 0; source = Slot 1 };
                          { destination = 1; source = Slot 0 };
                        ];
                    };
              }
          | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Fault -> block) );
    ( "a call's move clobbers a value live across it",
      Simultaneous,
      in_place_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Call call ->
              Call
                { call with moves = { destination = 0; source = Slot 2 } :: call.moves }
          | Compute _ -> instruction) );
    ( "a value live across a call at its record slot",
      Call_window,
      in_place_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Call call -> Call { call with record = 0 }
          | Compute _ -> instruction) );
    ( "an allocation without its reservation",
      Shape,
      list_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute compute -> Compute { compute with reservation = None }
          | Call _ -> instruction) );
    ( "a reservation of a word too few",
      Shape,
      list_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute ({ reservation = Some reservation; _ } as compute) ->
              Compute { compute with reservation = Some { reservation with words = reservation.words - 1 } }
          | Compute { reservation = None; _ } | Call _ -> instruction) );
    ( "a reservation's root map missing a live reference",
      Root_maps,
      list_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute ({ reservation = Some reservation; _ } as compute) ->
              Compute { compute with reservation = Some { reservation with roots = [] } }
          | Compute { reservation = None; _ } | Call _ -> instruction) );
    ( "a root map missing a live reference",
      Root_maps,
      nullable_text,
      "g",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Call call -> Call { call with roots = [] }
          | Compute _ -> instruction) );
    ( "a constructor's tag not loaded",
      Simultaneous,
      flat_text,
      "f",
      map_instructions (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute { form; reservation; moves; scratch; step_roots } ->
              let loads = List.filter is_load moves in
              let lowest =
                List.fold_left
                  (fun lowest (move : Slots_ir.move) -> min lowest move.destination)
                  max_int loads
              in
              Compute
                {
                  form;
                  reservation;
                  moves =
                    List.filter
                      (fun (move : Slots_ir.move) ->
                        not (is_load move && move.destination = lowest))
                      moves;
                  scratch;
                  step_roots;
                }
          | Call _ -> instruction) );
    ( "a tag's scratch word over a live value",
      No_clobber,
      flat_text,
      "g",
      map_blocks (fun _ (block : Slots_ir.block) ->
          match block.terminator with
          | Switch { branches; scratch = Some scratch } ->
              let scratch = Some { scratch with first = 0 } in
              { block with terminator = Switch { branches; scratch } }
          | Switch { branches = _; scratch = None }
          | Compare_branch _ | Jump _ | Return _ | Tail_call _ | Fault ->
              block) );
    ( "a 64-bit comparison writing over a live value",
      No_clobber,
      compare64_text,
      "f",
      move_below "c" "k" );
  ]

(* The generator *)

let functions_assigned = ref 0

(* Constructors of flat, enumerated or nullable datatypes assigned. *)
let constructors_assigned = ref 0

let constructors (ssa : Ssa_ir.program) =
  List.fold_left
    (fun count (func : Ssa_ir.func) ->
      List.fold_left
        (fun count (block : Ssa_ir.block) ->
          List.fold_left
            (fun count (instruction : Ssa_ir.instruction) ->
              match leaf_of instruction with
              | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
              | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
              | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ->
                  count + 1
              | Fn _ | Call_value _ | Call_with_environment _ ->
                  invalid_arg
                    "Test_slots: the generator's programs make no function \
                     value"
              | Operation _ | Integer_operation _ | Convert _ | Call _ | Fault _ | Match _
              | Decide _ | Region_block _ | Scoped_call _ ->
                  count)
            count block.instructions)
        count func.blocks)
    0 ssa.functions

let assigns_and_checks self (generated : Program_gen.t) =
  match typed generated.program with
  | Error message -> QCheck2.Test.fail_report message
  | Ok closed
    when Option.is_some
           (Eval.program (Match_check.closed_program closed).typed).stopped ->
      true
  | Ok closed -> (
      match compiled self closed with
      | Error message when String.starts_with ~prefix:"Ssa_check" message ->
          QCheck2.Test.fail_report message
      | Error _ -> true
      | Ok (layout, _, checked) -> (
          let ssa = Ssa_check.program checked in
          match (slots_of Coalesce layout checked, slots_of Coalesce layout checked) with
          | Error refusal, Error _ ->
              QCheck2.Test.fail_report (Slots.describe refusal)
          | Error refusal, Ok _ | Ok _, Error refusal ->
              QCheck2.Test.fail_report ("one of two assignments refused: " ^ Slots.describe refusal)
          | Ok slots, Ok again -> (
              if Slots_print.program ssa slots <> Slots_print.program ssa again then
                QCheck2.Test.fail_report "two assignments differ"
              else
                match
                  Result.bind (Slots_check.check layout checked slots) (fun _ ->
                      match slots_of Keep_moves layout checked with
                      | Ok kept -> Slots_check.check layout checked kept
                      | Error refusal -> QCheck2.Test.fail_report (Slots.describe refusal))
                with
                | Ok _ ->
                    functions_assigned :=
                      !functions_assigned + List.length slots.functions;
                    constructors_assigned := !constructors_assigned + constructors ssa;
                    true
                | Error failure ->
                    QCheck2.Test.fail_reportf "%s\n%s" (describe_failure failure)
                      (Slots_print.program ssa slots))))

let generated name self =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 46 |])
    (QCheck2.Test.make ~name ~count:2_000
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:false) (assigns_and_checks self))

let generator_reaches () =
  Alcotest.(check bool)
    "functions assigned from the generator's programs" true (!functions_assigned > 1_000);
  Alcotest.(check bool)
    "constructors assigned from the generator's programs" true (!constructors_assigned > 500)

(* y takes a constant's sum and lives across a call.  A later call wants it
   fifth of its arguments, or an element's load wants it beside the array:
   the record stays where the two steps leave it. *)
let added_constant_across_a_call () =
  let record additions text =
    let _, _, slots = assigned_exn ~basis:true ~additions text in
    let deep = function_named slots "deep" in
    List.concat_map
      (fun (block : Slots_ir.block) ->
        List.filter_map
          (fun (instruction : Slots_ir.instruction) ->
            match instruction with Call { record; _ } -> Some record | Compute _ -> None)
          block.instructions)
      deep.blocks
    |> List.fold_left max 0
  in
  List.iter
    (fun (use, text) ->
      Alcotest.(check int) use (record Load_constant text) (record Add_constant text))
    [
      ( "a later call's argument",
        "fun g (n : int) : int = if n = 0 then 1 else 1 + g (n - 1)\n\
         fun h (a : int, b : int, c : int, d : int, e : int) : int =\n\
        \  if a = 0 then b else 1 + h (a - 1, c, d, e, b)\n\
         fun deep (n : int, x : int) : int =\n\
        \  if n = 0 then x else\n\
        \  let val y = x - 1 val _ = deep (n - 1, y) in h (1, 2, 3, 4, y) end\n\
         fun main () = deep (3, 0) + g 2\n" );
      ( "an element's index",
        "fun deep (n : int, x : int, a : int array) : int =\n\
        \  if n = 0 then x else\n\
        \  let val y = x - 1 val r = deep (n - 1, y, a) in r + Array.sub (a, y) end\n\
         fun main () = let val a = Array.array (16, 1) in deep (8, 9, a) end\n" );
    ]

(* The results of a receive with a deadline are the words its step writes: an
   option that is one reference has no word for whether a message came, so it is
   made after the receive and never is its result. *)
let receive_span () =
  let layout, _ =
    compiled_exn
      "datatype word = Said of int * int | Counted of int ref\n\
       datatype 'a found = Nothing | Found of 'a\n\
       fun main () = (Found (Said (1, 2)), Found 3)"
  in
  let names, authority = Core_name.program_names () in
  let span = Span.of_lexing (Lexing.dummy_pos, Lexing.dummy_pos) in
  let var leaf = Core_name.var names "x" leaf span in
  let place = Place.v span ~written_in:(Core_name.func names "f" span) ~entered_at:None in
  let options =
    List.filter_map
      (fun ({ declared; constructors; exemption = _ } : Core_ir.datatype_declaration) ->
        match constructors with
        | [ { payload_types = []; _ }; { payload_types = _ :: _ as leaves; _ } ] ->
            Some (declared, leaves)
        | _ -> None)
      (Layout.declarations layout)
  in
  let fills given (option, leaves) =
    let defined =
      match (given : Core_ir.given) with
      | Whole_option -> [ Core_type.Datatype option ]
      | Beside_message -> Core_type.Integer U32 :: leaves
    in
    let message : Core_ir.message = { descriptor = 0; leaves; words = 0 } in
    let deadline = Core_ir.Var (var (Core_type.Integer U64)) in
    Select.results_fill_span layout
      { defined = List.map var (defined @ Core_ir.origin_words);
        operation = Compute (Core_ir.receive_by authority ~deadline ~closes:None ~message ~origin:None ~given);
        place }
  in
  let in_slots, references =
    List.partition (fun (option, _) -> Layout.count layout [ Core_type.Datatype option ] > 1) options
  in
  let all name expected given options =
    Alcotest.(check (list bool)) name [ expected ] (List.map (fills given) options)
  in
  all "an option in slots" true Whole_option in_slots;
  all "an option that is a reference" false Whole_option references;
  all "a message beside its arrival" true Beside_message references

let () =
  Alcotest.run "slots"
    [
      ( "assign",
        [
          Alcotest.test_case "listing of a loop" `Quick loop_listing;
          Alcotest.test_case "a call's arguments computed in place" `Quick in_place;
          Alcotest.test_case "reservations" `Quick reservations;
          Alcotest.test_case "a new array's step root map" `Quick new_array_roots;
          Alcotest.test_case "a new array of pairs' step root map" `Quick new_array_pair_roots;
          Alcotest.test_case "an array of zeros' step root map" `Quick zeroed_array_roots;
          Alcotest.test_case "a concatenation's step root map" `Quick concat_roots;
          Alcotest.test_case "root maps" `Quick root_maps;
          Alcotest.test_case "an argument of a dead parameter is no root" `Quick
            dead_parameter_roots;
        ] );
      ( "count",
        [
          Alcotest.test_case "a tail call that swaps" `Quick tail_swap;
          Alcotest.test_case "a tail call that swaps two of three" `Quick
            tail_swap_two_of_three;
          Alcotest.test_case "a jump that swaps" `Quick jump_swap;
          Alcotest.test_case "a loop in place" `Quick loop_in_place;
          Alcotest.test_case "a while keeps its caller's slots" `Quick
            while_keeps_slots;
          Alcotest.test_case "a nested while keeps its caller's slots" `Quick
            nested_while_keeps_slots;
          Alcotest.test_case "nested region leaves move nothing" `Quick
            nested_exits_keep_slots;
          Alcotest.test_case "an exit copying a live value and a constant" `Quick
            copying_exit;
          Alcotest.test_case "a constant second operand of a subtraction" `Quick
            non_commutative_constant;
          Alcotest.test_case "a constant operand of an addition" `Quick commutative_constant;
          Alcotest.test_case "a loop's increment in place" `Quick increment_in_place;
          Alcotest.test_case "an element's operands in place" `Quick element_operands_in_place;
          Alcotest.test_case "an element's operands in their run" `Quick operands_in_their_run;
          Alcotest.test_case "a frame too full for a run's room" `Quick full_frame_kept;
          Alcotest.test_case "a payload in its subject's words" `Quick payload_in_place;
          Alcotest.test_case "a constant second operand of a comparison" `Quick
            comparison_constant;
          Alcotest.test_case "a switch over several constants" `Quick value_switch;
          Alcotest.test_case "a flat construction" `Quick flat_construction;
          Alcotest.test_case "a switch on a flat datatype" `Quick flat_switch;
          Alcotest.test_case "a switch on an enumeration" `Quick enumeration_switch;
          Alcotest.test_case "a constructor without a tag in place" `Quick untagged_in_place;
          Alcotest.test_case "a frame of 256 slots" `Quick frame_at_bound;
          Alcotest.test_case "a frame of 257 slots is refused" `Quick frame_over_bound;
          Alcotest.test_case "a branch's operands live up to it" `Quick fused_operands_live;
          Alcotest.test_case "a branch's operand reused before it" `Quick fused_operand_reused;
          Alcotest.test_case "a comparison read twice is kept" `Quick read_result_kept;
          Alcotest.test_case "a constant added in place" `Quick constant_added_in_place;
          Alcotest.test_case "a constant's sum across a call" `Quick added_constant_across_a_call;
          Alcotest.test_case "many calls refused in linear work" `Quick refusal_is_linear;
          Alcotest.test_case "the results of a receive with a deadline" `Quick receive_span;
        ] );
      ( "check",
        List.map
          (fun (name, invariant, text, func, change) ->
            Alcotest.test_case name `Quick (refused_by invariant text func change))
          forbidden
        @ List.map
            (fun (name, invariant, text, func, change) ->
              Alcotest.test_case name `Quick (refused_by ~basis:true invariant text func change))
            (forbidden_fields @ forbidden_elements @ forbidden_sharing)
        @ [ Alcotest.test_case "an exit without its moves" `Quick exit_without_moves;
            Alcotest.test_case "a frame short of a slot that only a seal writes" `Quick
              (refused_by ~basis:true Frame_bound append_text "put" (fun func ->
                   { func with frame = func.frame - 1 })) ] );
      ( "generator",
        [
          generated "jump to entry" Ssa_build.Jump_to_entry;
          generated "tail call" Ssa_build.Tail_call;
          Alcotest.test_case "the generator reaches slot assignment" `Quick
            generator_reaches;
        ] );
    ]
