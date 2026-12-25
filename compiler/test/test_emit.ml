(* Tests of emission:
   listings of fixed programs, each instruction derived by hand from the
   slot listing of compiler/test/test_slots.ml or from the program's slots
   as the comment beside it states them (a loop both ways a self tail
   call is built, a call chain, a value switch, a flat constructor and its
   switch, a switch on a null constructor, the conversion kinds) and two
   language faults in SSA built by hand; the refusal of a branch out
   of reach (a table's count of functions is not reached by any test: see
   Emit.reason); and every program of the generator (Program_gen), both ways a
   self tail call is built, emitted twice the same, decoded back by the
   generated decoder to the bytes it was encoded as, every branch landing
   on an instruction start of its own function and no function's code
   running off its end. *)


let no_choices : Listing.choices =
  {
    report = None;
    in_guards = { callees = []; copies = 0; in_guards = 0 };
    instances = None;
    refused = [];
  }

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

(* The checked slots of a checked SSA program, or the stage that refused
   it. *)
let slotted ?(branches = Slots_ir.Compare_then_branch) ?(additions = Slots.Load_constant) layout
    shapes checked =
  let checked =
    match Branch_fusion.program branches layout checked with
    | Ok fused -> fused
    | Error failure ->
        Alcotest.fail (Ssa_check.invariant_name failure.invariant ^ ": " ^ failure.what)
  in
  match Slots.program Coalesce branches additions Access_in_place layout checked with
  | Error refusal -> Error (Slots.describe refusal)
  | Ok slots -> (
      match Slots_check.check layout checked slots with
      | Ok checked -> Ok (layout, shapes, checked)
      | Error failure ->
          Error ("Slots_check: " ^ Slots_check.invariant_name failure.invariant))

(* The checked slots of [program], or the stage that refused it. *)
let assigned ?basis ?switches ?branches ?additions self program =
  match Ssa_pipeline.typed ?basis program with
  | Error message -> Error message
  | Ok closed -> (
      match Ssa_pipeline.compiled ?switches self closed with
      | Error message -> Error message
      | Ok (layout, shapes, checked) -> slotted ?branches ?additions layout shapes checked)

let assigned_exn ?basis ?switches ?branches ?additions ?(self = Ssa_build.Jump_to_entry) text =
  match assigned ?basis ?switches ?branches ?additions self (parse_exn text) with
  | Ok pair -> pair
  | Error message -> Alcotest.fail message

(* The program's constant objects placed in their section, as the driver
   places them, so that a function reading a top-level vector emits a
   reference into the section. *)
let placed_constants shapes checked =
  match Constant_section.place shapes (Slots_check.program checked).objects with
  | Ok placed -> placed
  | Error refusal -> Alcotest.fail (Constant_section.describe refusal)

(* [checked] emitted with every function kept, its constants placed, and
   with a step for each field, which the listings of these tests name one by
   one, unless [fields] says otherwise. *)
let emit_every ?(search = Emit.Search_tree) ?(order = Emit.Tests_last)
    ?(jumps = Emit.Jump_past_jumps) ?(fields = Emit.Fields_apart)
    ?(additions = Emit.Add_apart) layout shapes checked =
  Emit.program search order jumps Emit_every fields additions layout shapes
    (placed_constants shapes checked)
    checked

(* The code and last slot of each emitted function. *)
let codes functions = List.map (fun (func : Emit.func) -> func.code) functions

let emitted_exn ?basis ?switches ?self ?(search = Emit.Search_tree) ?order ?jumps ?fields
    ?constants ?additions text =
  let layout, shapes, checked =
    assigned_exn ?basis ?switches ?additions:constants ?self text
  in
  match emit_every ~search ?order ?jumps ?fields ?additions layout shapes checked with
  | Ok emitted -> (checked, codes emitted.functions)
  | Error refusal -> Alcotest.fail (Emit.describe refusal)

(* The code of the function whose name is [name], with its last slot. *)
let function_named (checked, functions) name =
  let names =
    List.map
      (fun (func : Ssa_ir.func) -> func.name)
      (Slots_check.program checked).functions
  in
  let found =
    List.find_opt
      (fun (func_name, _) ->
        String.starts_with ~prefix:(name ^ ".")
          (Core_name.func_text func_name))
      (List.combine names functions)
  in
  match found with
  | Some (_, func) -> func
  | None -> Alcotest.fail ("no function " ^ name)

let text_of (func : Code_sections.func) =
  match Dis.disassemble func.code with
  | Ok text -> text
  | Error refusal -> Alcotest.fail (Dis.describe refusal)

(* The instruction starts of [code] and the instructions there, decoded
   back, or the first PC that does not decode. *)
let decoded code =
  let rec walk pc found =
    if pc >= String.length code then Ok (List.rev found)
    else
      match Instruction.decode code ~pc with
      | Ok decoded -> walk (pc + Instruction.length decoded) ((pc, decoded) :: found)
      | Error reason ->
          Error (Printf.sprintf "pc %d: %s" pc (Isa.reason_info reason).name)
  in
  walk 0 []

(* [expected] is the function's last slot, then its instructions. *)
let check_function emitted name expected =
  let (func : Code_sections.func) = function_named emitted name in
  Alcotest.(check string)
    name
    (String.concat "\n" expected ^ "\n")
    (Printf.sprintf "last slot %d\n%s" func.last_slot (text_of func))

(* Listings *)

(* Each function a listing shows is called at two places that continue
   differently (twice by main, or once by main and once by another
   function), so it has no one continuation and is built as a function of
   its own, not as blocks of its caller. *)
let loop_text =
  "fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)\n\
   fun main () = sum (3, 0) + sum (4, 0)\n"

(* The slots of test_slots.ml's loop listing.  Block 0: 0 loaded into the
   comparison's place, EQ with n; the branch on it is one JNZ to block 1
   (acc, the then arm) when it holds, and falls into block 2, which the
   block order places next because the branch's code goes on to it.
   Block 2: n copied to slot 2, 1 into the scratch word 3, SUB, ADD into
   acc's slot, the jump's move of n - 1 to n's slot, and the jump to the
   entry, 27 bytes back from its own first byte.  Block 1 comes last.  An
   iteration runs 9 instructions. *)
let loop_listing () =
  let emitted = emitted_exn loop_text in
  check_function emitted "main"
    [
      "last slot 4";
      "LI r1,3";
      "LI r2,0";
      "CALL r0,1";
      "LI r3,4";
      "LI r4,0";
      "CALL r2,1";
      "ADDO r1,r3";
      "RET r1,1";
    ];
  check_function emitted "sum"
    [
      "last slot 3";
      "LI r2,0";
      "EQ r2,r0";
      "JNZ r2,+23";
      "MOV r2,r0";
      "LI r3,1";
      "SUBO r2,r3";
      "ADDO r1,r0";
      "MOV r0,r2";
      "JMP -27";
      "RET r1,1";
    ]

(* The off switch of the block order: the blocks in SSA order, so the
   branch is a JNZ over block 0's jump to block 2, past block 1, and an
   iteration runs 10 instructions. *)
let loop_in_ssa_order () =
  check_function (emitted_exn ~order:Ssa_order loop_text) "sum"
    [
      "last slot 3";
      "LI r2,0";
      "EQ r2,r0";
      "JNZ r2,+7";
      "JMP +6";
      "RET r1,1";
      "MOV r2,r0";
      "LI r3,1";
      "SUBO r2,r3";
      "ADDO r1,r0";
      "MOV r0,r2";
      "JMP -33";
    ]

(* A loop inside its function.  Its JNZ is taken while i < n, so its test follows
   the loop, which is entered by a JMP to it: a pass is 7
   instructions.  With each loop's test above it the same instructions stand
   in another order, and a pass takes the JMP back besides. *)
let inner_loop_text =
  "fun f (n : int, a : int) = let fun go (i : int, a : int) = if i < n then \
   go (i + 1, a + i) else a in go (0, a) end\n\
   fun main () = f (3, 1) + f (4, 2)\n"

let inner_loop_listing () =
  check_function (emitted_exn inner_loop_text) "f"
    [
      "last slot 3";
      "MOV r2,r1";
      "LI r1,0";
      "JMP +16";
      "LI r3,1";
      "ADDO r3,r1";
      "ADDO r2,r1";
      "MOV r1,r3";
      "MOV r3,r1";
      "LT r3,r0";
      "JNZ r3,-19";
      "RET r2,1";
    ]

let inner_loop_with_its_test_above () =
  check_function (emitted_exn ~order:Chained inner_loop_text) "f"
    [
      "last slot 3";
      "MOV r2,r1";
      "LI r1,0";
      "MOV r3,r1";
      "LT r3,r0";
      "JNZ r3,+7";
      "RET r2,1";
      "LI r3,1";
      "ADDO r3,r1";
      "ADDO r2,r1";
      "MOV r1,r3";
      "JMP -26";
    ]

(* A branch on a negation.  [not], called once, is built as blocks of f
   that give true or false to a block switching on it; switch folding sends
   each straight to that switch's case, so f is the comparison and one JNZ,
   to b's return where a < b, falling into a's.  [a >= b] is the same: the
   switch on it tests a < b with its cases exchanged. *)
let negation_text condition =
  Printf.sprintf
    "fun f (a : int, b : int) = if %s then a else b\n\
     fun main () = f (1, 2) + f (3, 4)\n"
    condition

let folded_branch =
  [ "last slot 2"; "MOV r2,r0"; "LT r2,r1"; "JNZ r2,+7"; "RET r0,1"; "RET r1,1" ]

let negated_branch_listing () =
  check_function (emitted_exn ~basis:true (negation_text "not (a < b)")) "f" folded_branch

let greater_or_equal_listing () =
  check_function (emitted_exn (negation_text "a >= b")) "f" folded_branch

(* A test and its branch in one instruction: it is taken to the arm its
   relation holds on, and the other arm follows it with no jump, so a test
   whose arms the source has the other way about costs no step more. *)
let one_step_branches () =
  let listing condition =
    let layout, shapes, checked =
      assigned_exn ~basis:true ~branches:Compare_and_branch (negation_text condition)
    in
    match emit_every layout shapes checked with
    | Ok emitted -> (checked, codes emitted.functions)
    | Error refusal -> Alcotest.fail (Emit.describe refusal)
  in
  let a = "RET r0,1" and b = "RET r1,1" in
  List.iter
    (fun (condition, code) -> check_function (listing condition) "f" ("last slot 1" :: code))
    [
      ("a < b", [ "JLT r0,r1,+8"; b; a ]);
      ("a >= b", [ "JLT r0,r1,+8"; a; b ]);
      ("a > b", [ "JLT r1,r0,+8"; b; a ]);
      ("a <= b", [ "JLT r1,r0,+8"; a; b ]);
      ("a = b", [ "JEQ r0,r1,+8"; b; a ]);
      ("a <> b", [ "JEQ r0,r1,+8"; a; b ]);
      ("a < 8", [ "JLTI r0,8,+8"; b; a ]);
      ("a > 8", [ "JLTI r0,9,+8"; a; b ]);
      ("a <= 8", [ "JLTI r0,9,+8"; b; a ]);
      ("a = 200", [ "JEQI r0,200,+8"; b; a ]);
      ("not (a < b)", [ "JLT r0,r1,+8"; a; b ]);
      ("not (a <> 8)", [ "JEQI r0,8,+8"; b; a ]);
    ];
  check_function (listing "a < 256") "f"
    [ "last slot 2"; "LI r2,256"; "JLT r0,r2,+8"; b; a ]

(* The one instruction that adds a constant has the source place of the
   addition or subtraction it is, as the operation it stands for has. *)
let added_constant_origin () =
  let origins additions opcode =
    let layout, shapes, checked =
      assigned_exn ~additions
        "fun f (x : int, y : int) =\n\
        \  (x * y)\n\
        \    - 5\n\
         fun main () = f (1, 2) + f (3, 4)\n"
    in
    match emit_every layout shapes checked with
    | Error refusal -> Alcotest.fail (Emit.describe refusal)
    | Ok emitted ->
        List.concat_map
          (fun (func : Emit.func) ->
            List.filter_map
              (fun (at, origin) ->
                match Instruction.decode func.code.code ~pc:at with
                | Ok instruction when instruction.opcode = opcode ->
                    Some (Place.describe origin)
                | Ok _ -> None
                | Error _ -> Alcotest.fail "an origin at no instruction")
              func.origins)
          emitted.functions
  in
  let subtraction = origins Load_constant Isa_types.Opcode_subo in
  Alcotest.(check int) "one subtraction" 1 (List.length subtraction);
  Alcotest.(check (list string)) "its place" subtraction (origins Add_constant Opcode_addoi)

(* The off switch keeps the SSA program as its construction made it: the
   bool of [not] built in two blocks (LI 1 or LI 0, the second with a JMP
   back) and tested again, and [>=] as LT and an exclusive or with 1. *)
let negations_unfolded () =
  check_function
    (emitted_exn ~basis:true ~switches:Keep_switches (negation_text "not (a < b)"))
    "f"
    [
      "last slot 2";
      "MOV r2,r0";
      "LT r2,r1";
      "JNZ r2,+15";
      "LI r2,1";
      "JNZ r2,+14";
      "RET r1,1";
      "LI r2,0";
      "JMP -11";
      "RET r0,1";
    ];
  check_function
    (emitted_exn ~switches:Keep_switches (negation_text "a >= b"))
    "f"
    [
      "last slot 3";
      "MOV r2,r0";
      "LI r3,1";
      "LT r2,r1";
      "XOR r2,r3";
      "JNZ r2,+7";
      "RET r1,1";
      "RET r0,1";
    ]

(* The cost of a negation before a branch: a function branching on each
   negated condition has no more instructions than the same function
   branching on the plain condition with its arms exchanged; it fails
   above that figure.  A float [>=] keeps its FLE, which a NaN operand
   tells apart from the negation of FLT. *)
let negated_branch_counts () =
  let count condition ~then_ ~else_ =
    let text =
      Printf.sprintf
        "fun f (a : int, b : int) = if %s then %s else %s\n\
         fun main () = f (1, 2) + f (3, 4)\n"
        condition then_ else_
    in
    let code = text_of (function_named (emitted_exn ~basis:true text) "f") in
    List.length (String.split_on_char '\n' (String.trim code))
  in
  let above_figure (negated, plain) =
    let steps = count negated ~then_:"a" ~else_:"b"
    and figure = count plain ~then_:"b" ~else_:"a" in
    if steps <= figure then None
    else Some (Printf.sprintf "%s: %d instructions, figure %d" negated steps figure)
  in
  Alcotest.(check (list string))
    "negations above their figure" []
    (List.filter_map above_figure
       [
         ("not (a < b)", "a < b");
         ("a >= b", "a < b");
         ("a <= b", "a > b");
         ("a <> b", "a = b");
         ("not (a = b)", "a = b");
       ]);
  let real_ge =
    text_of
      (function_named
         (emitted_exn
            "fun f (a : real, b : real) = if a >= b then a else b\n\
             fun main () = f (1.0, 2.0) + f (3.0, 4.0)\n")
         "f")
  in
  Alcotest.(check bool) "a float >= keeps FLE" true
    (List.exists (String.starts_with ~prefix:"FLE") (String.split_on_char '\n' real_ge))

(* What switch folding must leave alone.  A [>=] whose bool is also the
   result is read twice: it keeps its LT and exclusive or.  A datatype
   constant passed to a switch whose case for it takes a payload leaf keeps
   that switch, and so does a constant passed to a block whose parameter
   something besides its switch reads: f's code is the same with the pass on
   and off. *)
let folding_left_alone () =
  let read_twice =
    "fun f (a : int, b : int) = let val c = a >= b in if c then c else false end\n\
     fun main () = if f (1, 2) then f (3, 4) else false\n"
  in
  let text = text_of (function_named (emitted_exn read_twice) "f") in
  Alcotest.(check bool) "a >= b read twice keeps XOR" true
    (List.exists (String.starts_with ~prefix:"XOR") (String.split_on_char '\n' text));
  let boxed =
    "datatype t = A of int | B of int | C\n\
     val a = A 1 val b = B 2\n\
     fun f (c : bool) = case (if c then a else b) of A n => n | B n => n + 5 | C => 0\n\
     fun main () = f true + f false\n"
  in
  let code text switches = text_of (function_named (emitted_exn ~switches text) "f") in
  Alcotest.(check string) "a switch whose cases take leaves" (code boxed Keep_switches) (code boxed Fold);
  (* f's self tail call passes false to its entry, which switches on b, but
     the return of the else arm reads b too: sent straight to that arm it
     would return the b f was entered with, true for f true. *)
  let entry_read_twice =
    "fun f b = if b then f false else b\n\
     fun main () = if f true then 1 else if f false then 2 else 3\n"
  in
  Alcotest.(check string) "an entry whose parameter is read twice"
    (code entry_read_twice Keep_switches) (code entry_read_twice Fold)

(* A datatype constant passed to a switch on its constructor is decided where
   it is passed, held in slots or as an object of the image: the code is that
   of the arms alone. *)
let constructors_known () =
  let code body =
    text_of
      (function_named
         (emitted_exn
            ("datatype t = A of int | B of int | C\n\
              datatype tree = Leaf of int | Node of tree * tree\n\
              val a = A 1 val b = B 2 val leaf = Leaf 3 val node = Node (leaf, leaf)\n\
              datatype color = Red | Green | Blue\n\
              fun f (c : bool) = " ^ body ^ "\nfun main () = f true + f false\n"))
         "f")
  in
  let arms = code "if c then 5 else 7" in
  let same name body = Alcotest.(check string) name arms (code body) in
  same "constants held in slots" "case (if c then a else b) of A _ => 5 | B _ => 7 | C => 9";
  same "constants held as objects" "case (if c then node else leaf) of Leaf _ => 7 | Node _ => 5";
  same "a constant that no case names" "case (if c then a else C) of A _ => 5 | _ => 7";
  same "constants of an enumeration"
    "case (if c then Blue else Green) of Red => 9 | Green => 7 | Blue => 5"

(* With the self tail call kept a TAILCALL, block 2 computes n - 1 and
   acc + n in place and moves both words to slot 0 itself: no jump back. *)
let loop_as_tail_call () =
  let emitted = emitted_exn ~self:Ssa_build.Tail_call loop_text in
  check_function emitted "sum"
    [
      "last slot 3";
      "LI r2,0";
      "EQ r2,r0";
      "JNZ r2,+25";
      "MOV r2,r0";
      "LI r3,1";
      "SUBO r2,r3";
      "ADDO r1,r0";
      "MOV r0,r2";
      "TAILCALL r0,2,1";
      "RET r1,1";
    ]

(* A nested match whose inner switch reaches blocks that come before its
   own in SSA order: block 0 switches on the tree (Empty falls into block
   3, which returns 0), block 4 on its left subtree (Empty falls into
   block 1, which returns 1; Node branches to block 5, which only goes on
   to block 2, the recursive case).  After the chain of blocks 0 and 3,
   the next starts at block 4, the first block no block goes on to, so
   block 1 follows it; block 5, the other, starts the last chain and block
   2 follows it, and block 5 writes nothing: no JMP but the Node payload
   stub's. *)
let nested_match_text =
  "datatype tree = Empty | Node of tree * tree\n\
   fun check (Node (Empty, _)) = 1\n\
  \  | check (Node (left, right)) = 1 + check left + check right\n\
  \  | check Empty = 0\n\
   fun main () = check (Node (Node (Empty, Empty), Node (Empty, Empty))) + \
   check (Node (Empty, Empty))\n"

let nested_match_listing () =
  check_function (emitted_exn nested_match_text) "check"
    [
      "last slot 4";
      "JNZ r0,+46";
      "LI r0,0";
      "RET r0,1";
      "JNZ r1,+11";
      "LI r0,1";
      "RET r0,1";
      "MOV r4,r1";
      "CALL r3,1";
      "LI r0,1";
      "ADDO r0,r4";
      "CALL r1,1";
      "ADDO r0,r2";
      "RET r0,1";
      "LDF r1,r0,4,0";
      "LDF r2,r0,4,1";
      "JMP -47";
    ]

(* The field steps of [text]'s functions under [fields], by opcode, with the
   words they move. *)
let field_steps fields text =
  let _, functions = emitted_exn ~basis:true ~fields text in
  let steps =
    List.concat_map
      (fun (func : Code_sections.func) ->
        match decoded func.code with
        | Ok instructions -> List.map (fun (_, (i : Instruction.t)) -> i.opcode) instructions
        | Error why -> Alcotest.fail why)
      functions
  in
  let count opcode = List.length (List.filter (fun other -> other = opcode) steps) in
  List.map count
    [ Isa_types.Opcode_ldf; Opcode_ldf2; Opcode_ldf3; Opcode_stf; Opcode_stf2; Opcode_stf3 ]

(* Neighboring fields of one object move in steps of up to three words: the
   five words a case reads as three and two, a cell's three as three each way,
   and two objects' fields never in one step. *)
let field_runs () =
  List.iter
    (fun (what, text, apart, together) ->
      Alcotest.(check (list int)) (what ^ ", apart") apart (field_steps Fields_apart text);
      Alcotest.(check (list int)) (what ^ ", together") together (field_steps Fields_together text))
    [ ( "a case of five fields",
        {|datatype t = Empty | Node of int * int * int * int * int
fun sum t = case t of Empty => 0 | Node (a, b, c, d, e) => a + b * c - d * e
fun make n = if n = 0 then Empty else Node (n, n + 1, n + 2, n + 3, n + 4)
fun main () = sum (make 1) + sum (make 2)|},
        [ 5; 0; 0; 0; 0; 0 ],
        [ 0; 1; 1; 0; 0; 0 ] );
      ( "a cell of three words",
        {|fun copy (r : (int * int * int) ref, s : (int * int * int) ref) = r := !s
fun main () = let val r = ref (1, 2, 3) val s = ref (4, 5, 6) in copy (r, s); #1 (!r) end|},
        [ 6; 0; 0; 3; 0; 0 ],
        [ 1; 1; 1; 0; 0; 1 ] );
      ( "two cells",
        {|fun swap (r : int ref, s : int ref) = let val a = !r in r := !s; s := a end
fun main () = let val r = ref 1 val s = ref 2 in swap (r, s); swap (s, r); !r end|},
        [ 3; 0; 0; 2; 0; 0 ],
        [ 3; 0; 0; 2; 0; 0 ] ) ]

(* How often [text] adds to a field in one step, and how often it stores one. *)
let sums_and_stores additions text =
  let _, functions = emitted_exn ~basis:true ~constants:Slots.Add_constant ~additions text in
  let steps =
    List.concat_map
      (fun (func : Code_sections.func) ->
        match decoded func.code with
        | Ok instructions -> List.map (fun (_, (i : Instruction.t)) -> i.opcode) instructions
        | Error why -> Alcotest.fail why)
      functions
  in
  let count opcode = List.length (List.filter (fun other -> other = opcode) steps) in
  (count Isa_types.Opcode_addof, count Opcode_stf)

(* A constant of one byte is added to a field in one step; one that is wider,
   a value and a sum that goes to another cell are not. *)
let field_sums () =
  List.iter
    (fun (body, together) ->
      let text =
        "fun add (r : int ref, s : int ref, n : int) =\n  if n = 0 then () else (" ^ body
        ^ "; add (r, s, n - 1))\n\
           fun main () = let val r = ref 1 val s = ref 2 in add (r, s, 3); !r + !s end"
      in
      Alcotest.(check (pair int int)) (body ^ ", apart") (0, 1) (sums_and_stores Add_apart text);
      Alcotest.(check (pair int int)) body together (sums_and_stores Add_in_place text))
    [ ("r := !r + 1", (1, 0)); ("r := !r - 1", (1, 0)); ("r := !r + 127", (1, 0));
      ("r := !r - 128", (1, 0)); ("r := !r + 128", (0, 1)); ("r := !r - 129", (0, 1));
      ("r := !r + n", (0, 1)); ("r := !s + 1", (0, 1)) ]

(* Three instructions that differ from a field addition in one operand stay
   three, among them a load that overwrites its reference. *)
let field_sums_apart () =
  let step ?(shape = 4) opcode slot base index constant =
    match
      Instruction.make opcode (function
        | Slot_a -> slot
        | Slot_b -> base
        | Shape -> shape
        | Word_index -> index
        | Constant -> constant
        | Immediate | Addend | Delta | Function | Descriptor | Need | Index_slot | Operation
        | Width | Displacement ->
            Alcotest.fail "a step of a field addition has no other operand")
    with
    | Ok instruction -> (opcode, instruction)
    | Error _ -> Alcotest.fail "a step of a field addition does not encode"
  in
  let load = Isa_types.Opcode_ldf and add = Isa_types.Opcode_addoi and store = Isa_types.Opcode_stf in
  let opcodes steps =
    List.map (fun (given, (i : Instruction.t)) -> (given, i.opcode)) (Field_additions.together steps)
  in
  Alcotest.(check bool) "one step, with what the addition had" true
    (opcodes [ step load 1 0 2 0; step add 1 1 0 1; step store 1 0 2 0 ] = [ (add, Isa_types.Opcode_addof) ]);
  List.iter
    (fun (what, steps) ->
      Alcotest.(check bool) what true (opcodes steps = List.map (fun (o, _) -> (o, o)) steps))
    [ ("the reference overwritten", [ step load 0 0 2 0; step add 0 0 0 1; step store 0 0 2 0 ]);
      ("another word", [ step load 1 0 2 0; step add 1 1 0 1; step store 1 0 3 0 ]);
      ("another shape", [ step load 1 0 2 0; step add 1 1 0 1; step ~shape:5 store 1 0 2 0 ]);
      ("another cell", [ step load 1 0 2 0; step add 1 1 0 1; step store 1 3 2 0 ]);
      ("a sum in another slot", [ step load 1 0 2 0; step add 4 1 0 1; step store 4 0 2 0 ]);
      ("another value added to", [ step load 1 0 2 0; step add 1 4 0 1; step store 1 0 2 0 ]);
      ("no store", [ step load 1 0 2 0; step add 1 1 0 1 ]) ]

(* What field steps leave: the slots and the words stored.  A word loaded is a
   number that its object and its index give, so a load through a slot already
   overwritten shows. *)
let run_fields instructions =
  let slots = Array.init 8 (fun slot -> slot + 1) in
  let stored = Hashtbl.create 8 in
  let step (instruction : Instruction.t) =
    let value = Instruction.value instruction in
    let a = value Slot_a and index = value Word_index and base = slots.(value Slot_b) in
    let word i =
      Option.value (Hashtbl.find_opt stored (base, index + i))
        ~default:((base * 1009) + ((index + i) * 13) + 100)
    in
    let load words = Array.iteri (fun i word -> slots.(a + i) <- word) (Array.init words word) in
    let store words =
      for i = 0 to words - 1 do
        Hashtbl.replace stored (base, index + i) slots.(a + i)
      done
    in
    let words = [ (Isa_types.Opcode_ldf, load, 1); (Opcode_ldf2, load, 2); (Opcode_ldf3, load, 3);
                  (Opcode_stf, store, 1); (Opcode_stf2, store, 2); (Opcode_stf3, store, 3) ] in
    let _, move, count = List.find (fun (opcode, _, _) -> opcode = instruction.opcode) words in
    move count
  in
  List.iter step instructions;
  (Array.to_list slots, List.sort compare (List.of_seq (Hashtbl.to_seq stored)))

(* Lists of single field steps over few slots and words, so that words and
   slots repeat, loads overwrite the reference and the order is any: together
   they leave what the steps leave one by one, and some are fused. *)
let field_run_meaning () =
  let random = Random.State.make [| 20 |] in
  let below n = Random.State.int random n in
  let fused = ref 0 in
  for _ = 1 to 20_000 do
    let opcode : Isa.opcode = if below 2 = 0 then Opcode_ldf else Opcode_stf in
    let base = below 6 in
    let single _ =
      let opcode = if below 12 = 0 then Isa_types.Opcode_ldf else opcode in
      let base = if below 12 = 0 then below 6 else base in
      let index = below 5 in
      let slot = if below 3 = 0 then below 6 else index in
      match
        Instruction.make opcode (function
          | Slot_a -> slot
          | Slot_b -> base
          | Shape -> 4
          | Word_index -> index
          | Immediate | Constant | Addend | Delta | Function | Descriptor | Need | Index_slot | Operation
          | Width | Displacement ->
              Alcotest.fail "a field step has no other operand")
      with
      | Ok instruction -> ((), instruction)
      | Error _ -> Alcotest.fail "a field step does not encode"
    in
    let steps = List.init (1 + below 6) single in
    let together = Field_runs.together steps in
    if List.compare_lengths together steps < 0 then incr fused;
    let left = run_fields (List.map snd steps) in
    if run_fields (List.map snd together) <> left then
      Alcotest.fail
        (String.concat "\n"
           (List.map (fun (_, i) -> text_of { code = Instruction.encode i; last_slot = 7; root_maps = [] })
              steps))
  done;
  Alcotest.(check bool) "many runs are fused" true (!fused > 2_000)

(* The off switch keeps SSA order: block 0 jumps over blocks 1 and 2 to
   block 3, and blocks 1 and 2 come before block 4, so block 4's Empty
   case jumps back to block 1 and its Node case branches to block 5,
   which jumps back to block 2. *)
let nested_match_in_ssa_order () =
  check_function (emitted_exn ~order:Ssa_order nested_match_text) "check"
    [
      "last slot 4";
      "JNZ r0,+52";
      "JMP +34";
      "LI r0,1";
      "RET r0,1";
      "MOV r4,r1";
      "CALL r3,1";
      "LI r0,1";
      "ADDO r0,r4";
      "CALL r1,1";
      "ADDO r0,r2";
      "RET r0,1";
      "LI r0,0";
      "RET r0,1";
      "JNZ r1,-31";
      "JMP -42";
      "LDF r1,r0,4,0";
      "LDF r2,r0,4,1";
      "JMP -19";
    ]

(* A jump to itself has no end to go to, and a branch comes to it. *)
let endless_loop () =
  check_function
    (emitted_exn
       "fun f (n : int) = let fun go () : int = go () in if n = 0 then go () else 1 end\n\
        fun main () = f 3 + f 4")
    "f"
    [
      "last slot 1";
      "LI r1,0";
      "EQ r1,r0";
      "JNZ r1,+11";
      "LI r0,1";
      "RET r0,1";
      "JMP +0";
    ]

(* The same with the jump that the inner test's case is, which the test goes
   past above. *)
let nested_match_jumps_as_written () =
  check_function
    (emitted_exn ~order:Ssa_order ~jumps:Jump_as_written nested_match_text)
    "check"
    [
      "last slot 4";
      "JNZ r0,+55";
      "JMP +34";
      "LI r0,1";
      "RET r0,1";
      "MOV r4,r1";
      "CALL r3,1";
      "LI r0,1";
      "ADDO r0,r4";
      "CALL r1,1";
      "ADDO r0,r2";
      "RET r0,1";
      "LI r0,0";
      "RET r0,1";
      "JNZ r1,+7";
      "JMP -42";
      "JMP -38";
      "LDF r1,r0,4,0";
      "LDF r2,r0,4,1";
      "JMP -22";
    ]

(* x is live across the call, so the record is slot 1; a = x + 1 and
   b = x + 2 load their constants into their places in the window (2 and
   3), the commutative constant first, and add x; the call moves nothing;
   its result comes back in slot 2, which g (a, b) + x adds x to in
   place, and the return moves it to slot 0. *)
let call_chain () =
  let emitted =
    emitted_exn
      "fun g (a : int, b : int) = a * b\n\
       fun f (x : int) = let val a = x + 1 val b = x + 2 in g (a, b) + x end\n\
       fun main () = f 3 + f 4 + g (5, 6)\n"
  in
  check_function emitted "g" [ "last slot 1"; "MULO r0,r1"; "RET r0,1" ];
  check_function emitted "f"
    [
      "last slot 3";
      "LI r2,1";
      "ADDO r2,r0";
      "LI r3,2";
      "ADDO r3,r0";
      "CALL r1,2";
      "ADDO r0,r2";
      "RET r0,1";
    ]

(* Each case's constant into the scratch word, EQ with x, a branch to
   its block; the default where the code goes on.  The switch listings
   lay the blocks out in SSA order, the cases' blocks after the tests in
   the order the source writes them, the default last. *)
let value_switch () =
  let emitted =
    emitted_exn ~order:Ssa_order
      "fun f (x : int) = case x of 1 => 10 | 2 => 20 | 3 => 30 | _ => 0\n\
       fun main () = f 3 + f 4\n"
  in
  check_function emitted "f"
    [
      "last slot 1";
      "LI r1,1";
      "EQ r1,r0";
      "JNZ r1,+29";
      "LI r1,2";
      "EQ r1,r0";
      "JNZ r1,+25";
      "LI r1,3";
      "EQ r1,r0";
      "JNZ r1,+21";
      "JMP +24";
      "LI r0,10";
      "RET r0,1";
      "LI r0,20";
      "RET r0,1";
      "LI r0,30";
      "RET r0,1";
      "LI r0,0";
      "RET r0,1";
    ]

(* The search over a switch's keys.  Five signed keys: the run of five splits
   after its first three by LT against 0, the third key, branching to the upper
   run (7, 900), written after the lower one (~40, ~3, 0), which tests
   each key for equality and jumps to the default.  ~40 and ~3 are loaded
   as LI of the low half and LIH of the high half of their 32-bit
   words. *)
let five_signed_keys () =
  let emitted =
    emitted_exn ~order:Ssa_order
      "fun f (x : int) = case x of 7 => 4 | ~40 => 1 | 900 => 5 | ~3 => 2 | 0 => 3 | _ => 0\n\
       fun main () = f 3 + f 4\n"
  in
  check_function emitted "f"
    [
      "last slot 1";
      "LI r1,0";
      "LT r1,r0";
      "JNZ r1,+48";
      "LI r1,65496";
      "LIH r1,65535";
      "EQ r1,r0";
      "JNZ r1,+65";
      "LI r1,65533";
      "LIH r1,65535";
      "EQ r1,r0";
      "JNZ r1,+64";
      "LI r1,0";
      "EQ r1,r0";
      "JNZ r1,+60";
      "JMP +63";
      (* the upper run *)
      "LI r1,7";
      "EQ r1,r0";
      "JNZ r1,+18";
      "LI r1,900";
      "EQ r1,r0";
      "JNZ r1,+21";
      "JMP +38";
      (* the cases' blocks in source order (7, ~40, 900, ~3, 0), then the
         default's *)
      "LI r0,4";
      "RET r0,1";
      "LI r0,1";
      "RET r0,1";
      "LI r0,5";
      "RET r0,1";
      "LI r0,2";
      "RET r0,1";
      "LI r0,3";
      "RET r0,1";
      "LI r0,0";
      "RET r0,1";
    ]

(* Eight unsigned keys, two of them above 2^31, which a signed order
   would put first: the run splits after 0w100 by LTU, each half of four
   splits again, and the runs of two test each key. *)
let eight_unsigned_keys () =
  let emitted =
    emitted_exn ~order:Ssa_order
      "fun g (x : word) = case x of 0w1 => 1 | 0w5 => 2 | 0w9 => 3 | 0w100 => 4\n\
      \  | 0w1000 => 5 | 0w70000 => 6 | 0wx80000000 => 7 | 0wxFFFFFFFF => 8 | _ => 0\n\
       fun main () = g 0w3 + g 0w4\n"
  in
  check_function emitted "g"
    [
      "last slot 1";
      "LI r1,100";
      "LTU r1,r0";
      "JNZ r1,+65";
      "LI r1,5";
      "LTU r1,r0";
      "JNZ r1,+29";
      "LI r1,1";
      "EQ r1,r0";
      "JNZ r1,+120";
      "LI r1,5";
      "EQ r1,r0";
      "JNZ r1,+116";
      "JMP +161";
      (* 9, 100 *)
      "LI r1,9";
      "EQ r1,r0";
      "JNZ r1,+109";
      "LI r1,100";
      "EQ r1,r0";
      "JNZ r1,+105";
      "JMP +136";
      (* the upper half, split by 70000 *)
      "LI r1,4464";
      "LIH r1,1";
      "LTU r1,r0";
      "JNZ r1,+33";
      "LI r1,1000";
      "EQ r1,r0";
      "JNZ r1,+83";
      "LI r1,4464";
      "LIH r1,1";
      "EQ r1,r0";
      "JNZ r1,+75";
      "JMP +92";
      (* 0wx80000000, 0wxFFFFFFFF *)
      "LI r1,0";
      "LIH r1,32768";
      "EQ r1,r0";
      "JNZ r1,+64";
      "LI r1,65535";
      "LIH r1,65535";
      "EQ r1,r0";
      "JNZ r1,+56";
      "JMP +59";
      "LI r0,1";
      "RET r0,1";
      "LI r0,2";
      "RET r0,1";
      "LI r0,3";
      "RET r0,1";
      "LI r0,4";
      "RET r0,1";
      "LI r0,5";
      "RET r0,1";
      "LI r0,6";
      "RET r0,1";
      "LI r0,7";
      "RET r0,1";
      "LI r0,8";
      "RET r0,1";
      "LI r0,0";
      "RET r0,1";
    ]

(* Counting: the steps a switch takes to decide, per lookup.  [decide]
   runs a function's code from its entry, with its parameter words
   [words] in r0 upward, through the instructions a switch's decision,
   its edges and its cases' bodies use (LI, LIH, MOV, EQ, LT, LTU, JNZ,
   JMP, RET), and gives the word it returns, the steps it ran and the
   tests among them, one JNZ each.  Every case body of the counted
   programs below is LI and RET, two steps, which [decide] leaves out. *)
type lookup = { result : int; steps : int; tests : int }

let decide_words (func : Code_sections.func) words =
  let mask = 0xFFFF_FFFF in
  let signed value = if value land 0x8000_0000 <> 0 then value - (mask + 1) else value in
  let slots = Array.make (func.last_slot + 1) 0 in
  List.iteri (fun slot word -> slots.(slot) <- word land mask) words;
  let flag holds = if holds then 1 else 0 in
  let rec step pc steps tests =
    if steps > 1000 then Alcotest.fail "the decision does not end";
    match Instruction.decode func.code ~pc with
    | Error _ -> Alcotest.fail (Printf.sprintf "no instruction at %d" pc)
    | Ok instruction -> (
        let next = pc + Instruction.length instruction in
        let value = Instruction.value instruction in
        let steps = steps + 1 in
        match (Isa.opcode_info instruction.opcode).mnemonic with
        | "LI" ->
            slots.(value Slot_a) <- value Constant;
            step next steps tests
        | "LIH" ->
            slots.(value Slot_a) <- (slots.(value Slot_a) land 0xFFFF) lor (value Constant lsl 16);
            step next steps tests
        | "MOV" ->
            slots.(value Slot_a) <- slots.(value Slot_b);
            step next steps tests
        | "EQ" ->
            slots.(value Slot_a) <- flag (slots.(value Slot_a) = slots.(value Slot_b));
            step next steps tests
        | "LT" ->
            slots.(value Slot_a) <-
              flag (signed slots.(value Slot_a) < signed slots.(value Slot_b));
            step next steps tests
        | "LTU" ->
            slots.(value Slot_a) <- flag (slots.(value Slot_a) < slots.(value Slot_b));
            step next steps tests
        | "JNZ" -> 
            step (if slots.(value Slot_a) <> 0 then pc + value Delta else next) steps (tests + 1)
        | "JMP" -> step (pc + value Delta) steps tests
        | "RET" -> { result = slots.(value Slot_a); steps = steps - 2; tests }
        | mnemonic -> Alcotest.fail ("the decision met " ^ mnemonic))
  in
  step 0 0 0

let decide func word = decide_words func [ word ]

let ceil_log2 n =
  let rec go bits = if 1 lsl bits >= n then bits else go (bits + 1) in
  go 0

(* [keys] as a switch of [ty] returning the case's position from 1, and
   with [default] 0 for any other value; without, [ty] is a datatype of
   as many constructors, each of which the switch names. *)
let switch_text ~ty ~literal ~default keys =
  let cases =
    List.mapi (fun index key -> Printf.sprintf "%s => %d" (literal key) (index + 1)) keys
    @ if default then [ "_ => 0" ] else []
  in
  match keys with
  | first :: second :: _ ->
      Printf.sprintf "fun f (x : %s) = case x of %s\nfun main () = f %s + f %s\n" ty
        (String.concat " | " cases) (literal first) (literal second)
  | [] | [ _ ] -> Alcotest.fail "a switch of fewer than two keys"

(* Every key reaches its case and every value between, below and above
   the keys reaches the default, both ways; the search takes at most
   ceil(log2 n) + 1 tests, ceil(log2 n) with no default (no [misses]),
   and, its keys all loaded alike, no more steps than the chain at its
   worst or on average over the keys.
   [values] are the subject words of the keys, and [misses] those of
   values no key names. *)
let count_both ~name text ~values ~misses =
  let lookups search =
    let func = function_named (emitted_exn ~search text) "f" in
    let hits = List.map (decide func) values in
    List.iteri
      (fun index (lookup : lookup) ->
        Alcotest.(check int) (Printf.sprintf "%s: key %d" name index) (index + 1) lookup.result)
      hits;
    let missed = List.map (decide func) misses in
    List.iter (fun (lookup : lookup) -> Alcotest.(check int) (name ^ ": a miss") 0 lookup.result) missed;
    (hits, missed)
  in
  let figures (hits, missed) =
    let all = hits @ missed in
    let worst = List.fold_left (fun worst (lookup : lookup) -> max worst lookup.steps) 0 all in
    let sum = List.fold_left (fun sum (lookup : lookup) -> sum + lookup.steps) 0 hits in
    let tests = List.fold_left (fun most (lookup : lookup) -> max most lookup.tests) 0 all in
    (worst, float_of_int sum /. float_of_int (List.length hits), tests)
  in
  let tree_worst, tree_mean, tree_tests = figures (lookups Emit.Search_tree) in
  let chain_worst, chain_mean, _ = figures (lookups Emit.Compare_chain) in
  let n = List.length values in
  Printf.printf "%s: %d keys, search worst %d steps (%d tests) mean %.2f; chain worst %d mean %.2f\n"
    name n tree_worst tree_tests tree_mean chain_worst chain_mean;
  let most_tests = if misses = [] then ceil_log2 n else ceil_log2 n + 1 in
  if tree_tests > most_tests then
    Alcotest.failf "%s: the search took %d tests" name tree_tests;
  if tree_worst > chain_worst || tree_mean > chain_mean then
    Alcotest.failf "%s: the search took more steps than the chain" name

let sparse n = List.init n (fun index -> (index * 37) - 300)

let search_counts () =
  List.iter
    (fun n ->
      let keys = sparse n in
      let literal key = if key < 0 then Printf.sprintf "~%d" (-key) else string_of_int key in
      let misses = List.concat_map (fun key -> [ key - 1; key + 1 ]) keys in
      count_both ~name:"int"
        (switch_text ~ty:"int" ~literal ~default:true keys)
        ~values:keys ~misses)
    [ 3; 5; 8; 17 ];
  List.iter
    (fun n ->
      (* Keys on both sides of 2^31, where a signed order would put the
         upper ones first. *)
      let keys = List.init n (fun index -> 0x7FFF_FFF0 + (index * 5)) in
      let literal key = Printf.sprintf "0wx%X" key in
      let misses = List.concat_map (fun key -> [ key - 1; key + 1 ]) keys in
      count_both ~name:"word"
        (switch_text ~ty:"word" ~literal ~default:true keys)
        ~values:keys ~misses)
    [ 3; 5; 8; 17 ]

(* An enumeration's switch names every constructor and has no default:
   the search takes ceil(log2 n) tests, the last key of each run none. *)
let search_counts_no_default () =
  List.iter
    (fun n ->
      let names = List.init n (fun index -> Printf.sprintf "C%d" index) in
      let text =
        Printf.sprintf "datatype e = %s\n%s" (String.concat " | " names)
          (switch_text ~ty:"e" ~literal:Fun.id ~default:false names)
      in
      count_both ~name:"enumeration" text ~values:(List.init n Fun.id) ~misses:[])
    [ 3; 5; 8; 17 ]

(* A flat tagged datatype of five constructors, each with a payload, and
   no default: the lower run (A, B, C) takes C untested, so its edge's
   move of the payload into the case's parameter runs before the jump
   that leaves the run.  Each case returns its payload, so a lost move
   returns another word. *)
let search_payload_moves () =
  let text =
    "datatype t = A of int | B of int | C of int | D of int | E of int\n\
     fun g (v : t) = case v of A x => x | B x => x | C x => x | D x => x | E x => x\n\
     fun main () = g (A 1) + g (C 5)\n"
  in
  List.iter
    (fun search ->
      let func = function_named (emitted_exn ~search text) "g" in
      List.iter
        (fun tag ->
          let lookup = decide_words func [ tag; 100 + tag ] in
          Alcotest.(check int) (Printf.sprintf "constructor %d" tag) (100 + tag) lookup.result)
        [ 0; 1; 2; 3; 4 ])
    [ Emit.Search_tree; Emit.Compare_chain ]

(* Five i64 keys whose high words differ: each key and the split loads
   two scratch words, compared by LT64 and EQ64 with the subject's
   pair. *)
let five_wide_keys () =
  let emitted =
    emitted_exn ~order:Ssa_order
      "fun f (x : i64) = case x of ~4294967296 => 1 | ~1 => 2 | 0 => 3\n\
      \  | 4294967296 => 4 | 9223372036854775807 => 5 | _ => 0\n\
       fun main () = f 3 + f 4\n"
  in
  check_function emitted "f"
    [
      "last slot 3";
      (* the split: above 0? *)
      "LI r2,0";
      "LI r3,0";
      "LT64 r2,r0";
      "JNZ r2,+64";
      (* ~4294967296: low word 0, high word all ones *)
      "LI r2,0";
      "LI r3,65535";
      "LIH r3,65535";
      "EQ64 r2,r0";
      "JNZ r2,+86";
      (* ~1 *)
      "LI r2,65535";
      "LIH r2,65535";
      "LI r3,65535";
      "LIH r3,65535";
      "EQ64 r2,r0";
      "JNZ r2,+70";
      "LI r2,0";
      "LI r3,0";
      "EQ64 r2,r0";
      "JNZ r2,+62";
      "JMP +79";
      (* the upper run: 4294967296, then 2^63 - 1 *)
      "LI r2,0";
      "LI r3,1";
      "EQ64 r2,r0";
      "JNZ r2,+51";
      "LI r2,65535";
      "LIH r2,65535";
      "LI r3,65535";
      "LIH r3,32767";
      "EQ64 r2,r0";
      "JNZ r2,+35";
      "JMP +38";
      "LI r0,1";
      "RET r0,1";
      "LI r0,2";
      "RET r0,1";
      "LI r0,3";
      "RET r0,1";
      "LI r0,4";
      "RET r0,1";
      "LI r0,5";
      "RET r0,1";
      "LI r0,0";
      "RET r0,1";
    ]

(* A x: its tag (A's number, 0), x and the zero word B uses and A does not,
   placed in the call's window; g's switch compares the tag word with each
   constructor's number but the last, which needs no comparison, and each
   case's parameter is the payload word where it lies in g's argument, so
   no case moves it. *)
let flat_constructor_and_switch () =
  let emitted =
    emitted_exn
      "datatype t = A of int | B of int * int\n\
       fun g (v : t) = case v of A n => n | B (_, m) => m\n\
       fun f (x : int) = g (A x) + x\n\
       fun main () = f 3 + f 4 + g (A 5)\n"
  in
  check_function emitted "f"
    [
      "last slot 4";
      "LI r2,0";
      "MOV r3,r0";
      "LI r4,0";
      "CALL r1,2";
      "ADDO r0,r2";
      "RET r0,1";
    ];
  check_function emitted "g"
    [
      "last slot 3";
      "LI r3,0";
      "EQ r3,r0";
      "JNZ r3,+7";
      "JMP +6";
      "RET r1,1";
      "RET r2,1";
    ]

(* After its call each f makes an object, and what the call kept is used up
   without an instruction between them: b's reference, matched out of b
   where it lies and dropped; the same reference put in a W or a SOME in
   place, and that dropped.  The call then returns at the object's
   RESERVE, where nothing is live and f has no map. *)
let reference_used_up_after_a_call () =
  let roots_at_reserve body =
    let emitted =
      emitted_exn ~basis:true
        ("datatype box = Box of int ref * int\n\
          datatype w = W of int ref\n\
          fun g (r : int ref) : int = if !r = 0 then 1 else (r := !r - 1; g r + 1)\n"
       ^ body)
    in
    let f : Code_sections.func = function_named emitted "f" in
    List.map (fun (map : Code_sections.root_map) -> map.slots) f.root_maps
  in
  let maps = Alcotest.(list (list int)) in
  Alcotest.check maps "a reference dropped by a case" []
    (roots_at_reserve
       "fun f (b : box) : box =\n\
       \  case (case b of Box (r, _) => g r) of _ => (case b of Box (_, y) => Box (ref y, 2))\n\
        fun main () = case f (Box (ref 3, 4)) of Box (r, y) =>\n\
       \  (case f (Box (r, y)) of Box (r, y) => !r + y)\n");
  List.iter
    (fun (name, body) -> Alcotest.check maps name [] (roots_at_reserve body))
    [
      ( "a reference matched and built again",
        "fun f (b : w) : int ref =\n\
        \  case (case b of W r => g r) of _ => (case b of W r => (let val _ = W r in ref 1 end))\n\
         fun main () = !(f (W (ref 3))) + !(f (W (ref 4)))\n" );
      ( "a reference in a dropped option",
        "fun f (r : int ref) : int ref =\n\
        \  case g r of _ => (let val _ = SOME r in ref 1 end)\n\
         fun main () = !(f (ref 3)) + !(f (ref 4))\n" );
    ]

(* A switch on a datatype with a null constructor branches on its slot:
   when it is not zero, to the other constructor's case.  Empty's payload
   has a leaf of z but no word, so Empty is null although it has a
   payload.  A list's N is null too, and the switch of len decides
   without reading its object.  JNZ skips the null case's LI (four bytes)
   and RET (three).  In u the null constructor Gone is the second, but the
   block order still places its case right after h's JNZ, which skips it
   (seven bytes) to Here's case.  In main each argument, Empty Z, N or Gone Z, is the
   null word, a zero loaded into the call's window. *)
let null_constructor_switch () =
  let emitted =
    emitted_exn
      "datatype big = Big of int * int * int * int\n\
       datatype z = Z\n\
       datatype t = Empty of z | Present of big\n\
       datatype l = N | C of int * l\n\
       fun g (v : t) = case v of Empty _ => 1 | Present _ => 2\n\
       fun len (x : l) = case x of N => 0 | C _ => 1\n\
       datatype u = Here of big | Gone of z\n\
       fun h (v : u) = case v of Here _ => 2 | Gone _ => 1\n\
       fun main () = g (Empty Z) + g (Empty Z) + len N + len N + h (Gone Z) + h (Gone Z)\n"
  in
  check_function emitted "h"
    [
      "last slot 0";
      "JNZ r0,+11";
      "LI r0,1";
      "RET r0,1";
      "LI r0,2";
      "RET r0,1";
    ];
  check_function emitted "g"
    [ "last slot 0"; "JNZ r0,+11"; "LI r0,1"; "RET r0,1"; "LI r0,2"; "RET r0,1" ];
  check_function emitted "len"
    [ "last slot 0"; "JNZ r0,+11"; "LI r0,0"; "RET r0,1"; "LI r0,1"; "RET r0,1" ];
  check_function emitted "main"
    [
      "last slot 3";
      "LI r1,0";
      "CALL r0,1";
      "LI r3,0";
      "CALL r2,1";
      "ADDO r1,r3";
      "LI r3,0";
      "CALL r2,2";
      "ADDO r1,r3";
      "LI r3,0";
      "CALL r2,2";
      "ADDO r1,r3";
      "LI r3,0";
      "CALL r2,3";
      "ADDO r1,r3";
      "LI r3,0";
      "CALL r2,3";
      "ADDO r1,r3";
      "RET r1,1";
    ]

(* b in slot 0, c in 1 and 2.  U16.fromInt b: b copied to its result's
   place, 3, and the unsigned fit to 16 bits, as int is signed.  I8.truncate c:
   c's low word in place, c dying, and the extension from 8 bits.  Int.toLarge
   b: b's word into 4, then its copy shifted right arithmetically by 31 into the
   high word, 5.  The return gathers the four result words from slot 2: two
   moves, 4 and 5 in place. *)
let conversions () =
  let emitted =
    emitted_exn ~basis:true
      "fun f (b : int, c : i64) = \
       (U16.fromInt b, I8.truncate c, Int.toLarge b)\n\
       fun main () = let val _ = f (1, 2) in f (3, 4) end\n"
  in
  check_function emitted "f"
    [
      "last slot 5";
      "MOV r3,r0";
      "FITU r3,16";
      "SEXT r1,8";
      "MOV r4,r0";
      "MOV r5,r4";
      "SAR r5,31";
      "MOV r2,r3";
      "MOV r3,r1";
      "RET r2,4";
    ]

(* toBits and fromBits keep every bit.  x in
   slot 0, y in 1, z in 2 and 3, each already in its result's place: the
   u16 read as i16 is one extension from 16 bits in place, and int to
   u32 and i64 to u64 are no instruction, so the return gathers the
   four words as they are. *)
let bit_patterns () =
  let emitted =
    emitted_exn ~basis:true
      "fun f (x : u16, y : int, z : i64) = \
       (I16.fromBits x, Int.toBits y, I64.toBits z)\n\
       fun main () = let val _ = f (0w1, 2, 3) in f (0w4, 5, 6) end\n"
  in
  check_function emitted "f" [ "last slot 3"; "SEXT r0,16"; "RET r0,4" ]

(* Floats: x in slot 0, y in 1 and 2, z
   in 3 and 4.  [y >= z] is FLE64 with the operands exchanged, never a
   negated FLT, which a NaN operand would make true; [toBits] is no
   instruction but the moves that gather the result; [real]'s constant
   is loaded as a 64-bit integer, low word 0xABC in r6 and high word
   0x7FF00000 in r7, its NaN payload kept. *)
let floats () =
  let emitted =
    emitted_exn ~basis:true
      "fun f (x : f32, y : real, z : real) = \
       (y >= z, x / x, Real.toBits y, y + Real.fromBits 0wx7FF0000000000ABC)\n\
       fun main () = let val _ = f (1.0, 2.0, 3.0) in f (4.0, 5.0, 6.0) end\n"
  in
  check_function emitted "f"
    [
      "last slot 7";
      "FLE64 r3,r1";
      "FDIV r0,r0";
      "MOV r4,r1";
      "MOV r5,r2";
      "LI r6,2748";
      "LI r7,0";
      "LIH r7,32752";
      "FADD64 r1,r6";
      "MOV r6,r1";
      "MOV r7,r2";
      "MOV r2,r3";
      "MOV r3,r0";
      "RET r2,6";
    ]

(* The steps of a float's sign operations.
   Each count is the instructions a function computing the operation has
   beyond the same function returning its operand unchanged, so the moves
   of the call and the return cancel; it fails above its figure.  The
   absolute value is ZEXT 31 on the sign word.  The negation is the
   exclusive or on the sign word with its mask's two loads at each use,
   into the result's place for an f32 and a scratch word for a real (a constant
   is loaded where its instruction reads it; tracker constant_operand_steps
   weighs hoisting).  An f32 operand that stays live costs one more, the copy
   that toBits makes of it (tracker same_bits_conversion_copies); a real's is
   the copy the unchanged function makes too. *)
let sign_operation_steps () =
  let count source =
    let emitted =
      emitted_exn ~basis:true
        (source ^ "fun main () = let val _ = f 1.5 in f 2.5 end\n")
    in
    let text = text_of (function_named emitted "f") in
    List.length (String.split_on_char '\n' (String.trim text))
  in
  (* Each operand of [operation] at [ty] whose count is above its figure:
     x where it dies, x where it stays live, and a constant. *)
  let above_figure (ty, operation, (dies, live, constant)) =
    List.filter_map
      (fun (shape, operand, figure) ->
        let source body = Printf.sprintf "fun f (x : %s) = %s\n" ty (shape body) in
        let applied = Printf.sprintf "%s (%s)" operation operand in
        let steps = count (source applied) - count (source operand) in
        if steps <= figure then None
        else Some (Printf.sprintf "%s at %s: %d steps, figure %d" (shape applied) ty steps figure))
      [
        ((fun body -> body), "x", dies);
        ((fun body -> Printf.sprintf "(x, %s)" body), "x", live);
        ((fun body -> body), Printf.sprintf "(2.0 : %s)" ty, constant);
      ]
  in
  Alcotest.(check (list string))
    "operations above their figure" []
    (List.concat_map above_figure
       [
         ("f32", "~", (3, 4, 3));
         ("f32", "abs", (1, 1, 1));
         ("real", "~", (3, 3, 3));
         ("real", "abs", (1, 1, 1));
       ])

(* The steps of an integer negation (zero loaded into the result's place and a
   subtraction, one more on a 64-bit or a narrow type).  [~x] is [0 - x], its
   zero loaded where the subtraction reads it.  Counted as the float sign
   operations are, beyond the same function returning its operand
   unchanged; each fails above its figure. *)
let integer_negation_steps () =
  let count source =
    let emitted =
      emitted_exn ~basis:true (source ^ "fun main () = let val _ = f 1 in f 2 end\n")
    in
    let text = text_of (function_named emitted "f") in
    List.length (String.split_on_char '\n' (String.trim text))
  in
  let above_figure (ty, figure) =
    let source body = Printf.sprintf "fun f (x : %s) = %s\n" ty body in
    let steps = count (source "~x") - count (source "x") in
    if steps <= figure then None
    else Some (Printf.sprintf "~x at %s: %d steps, figure %d" ty steps figure)
  in
  Alcotest.(check (list string))
    "negations above their figure" []
    (List.filter_map above_figure [ ("int", 2); ("i64", 3); ("i8", 3) ])

(* Calls through aliases of known functions bound inside a function, [ap]
   of [apply] and [h] of [adder], compiled by the driver: each is a call
   through its type when the locality rules read it, and a direct call of
   the closure's code once the core program is validated, so [f] calls
   [apply]'s and [adder]'s value code directly (CALL), and only the
   closure [h x] answers is called through its value (CALLC).  With the
   driver's [value_calls] off, all three calls stay calls through a value. *)
let alias_text =
  "datatype t = Leaf | Node of t * int\n\
     fun size (n : local t) = case n of Leaf => 0 | Node (_, k) => k\n\
     fun apply (g : local t -> int, v : local t) = g v\n\
     fun adder (n : int) = fn (m : int) => n + m\n\
     fun f (x : int) =\n\
    \  let val box = Node (Leaf, x)\n\
    \      val ap = apply\n\
    \      val h = adder\n\
    \  in ap (size, box) + h x 1 end\n\
     fun main () = f 1 + f 2\n"

(* Every call kept, so that how each is made shows in [f]. *)
let alias_options = { Driver.chosen with calls = Keep_calls; first_tests = Test_in_callee }

(* The code lines of [f] in the listing of [alias_text] built with
   [options]: from its heading to the next function's. *)
let alias_code_of_f options =
  let rec from_heading = function
    | [] -> []
    | line :: rest ->
        if String.starts_with ~prefix:"function 1 f.1:" line then until_next rest
        else from_heading rest
  and until_next = function
    | [] -> []
    | line :: rest ->
        if String.starts_with ~prefix:"function" line then [] else line :: until_next rest
  in
  match Driver.program options ~path:"test.sml" alias_text with
  | Error (Internal message) -> Alcotest.fail message
  | Error (Refused messages) -> Alcotest.fail (String.concat "\n" messages)
  | Ok compiled -> (
      match Driver.listing compiled with
      | Error _ -> Alcotest.fail "no listing"
      | Ok listing -> from_heading (String.split_on_char '\n' listing))

let alias_calls () =
  Alcotest.(check (list string))
    "f"
    [
      "    22  34 03 00           RESERVE 3                ; test.sml:6:17 in f";
      "    25  01 04 00 00        LI r4,0                  ; test.sml:6:17 in f";
      "    29  02 05 00           MOV r5,r0                ; test.sml:6:17 in f";
      "    32  35 04 04 04 00     ALLOC r4,r4,4            ; test.sml:6:17 in f";
      "    37  01 02 00 00        LI r2,0                  ; test.sml:9:6 in f";
      "    41  c6 02 00 80        LIH r2,32768             ; test.sml:9:6 in f";
      "    45  01 03 08 00        LI r3,8                  ; test.sml:9:6 in f";
      "    49  c6 03 00 80        LIH r3,32768             ; test.sml:9:6 in f";
      "    53  20 01 02 00        CALL r1,2                ; test.sml:9:6 in f";
      "    57  01 04 04 00        LI r4,4                  ; test.sml:9:23 in f";
      "    61  c6 04 00 80        LIH r4,32768             ; test.sml:9:23 in f";
      "    65  02 05 00           MOV r5,r0                ; test.sml:9:23 in f";
      "    68  20 03 03 00        CALL r3,3                ; test.sml:9:23 in f";
      "    72  01 05 01 00        LI r5,1                  ; test.sml:9:23 in f";
      "    76  23 03              CALLC r3                 ; test.sml:9:23 in f";
      "    78  11 02 04           ADDO r2,r4               ; test.sml:9:6 in f";
      "    81  22 02 01           RET r2,1                 ; test.sml:9:6 in f";
    ]
    (alias_code_of_f alias_options)

let alias_calls_kept () =
  let code = alias_code_of_f { alias_options with value_calls = Known_names } in
  let calls mnemonic =
    List.length
      (List.filter
         (fun line -> List.mem mnemonic (String.split_on_char ' ' line))
         code)
  in
  Alcotest.(check (pair int int)) "CALL, CALLC of f" (0, 3) (calls "CALL", calls "CALLC")

(* A language fault.  No source
   program reaches one: only Basis list code applies
   Primitive.boundsFault, and slot assignment refuses its boxed lists.  So
   the SSA is built by hand: f (n) faults with Bounds and g (n) with Quota,
   each in its one block.  Each is FAULT with its fault's number in
   spec/isa, 3 and 9, in a frame of n's one slot, with no move and no
   other instruction. *)
(* The constant section of four objects: each object a header word (its payload words, its shape above
   them) and its payload, one after another from offset 0.  A vector of u8
   packs its bytes after a count word, padded to a word; a vector of i32
   is a run of words with no count word; a vector of vectors holds the
   image reference to the first object's header twice, so the object is
   shared; a vector of unit, whose element has no word, is its count word
   alone. *)
let constant_section_bytes () =
  let at line =
    { Span.file = Source_text.path "test.sml";
      start = { line; column = 1 };
      stop = { line; column = 2 } }
  in
  let bytes_vector : Core_type.leaf = Vector [ Integer U8 ] in
  let words_vector : Core_type.leaf = Vector [ Integer I32 ] in
  let rows : Core_type.leaf = Vector [ bytes_vector ] in
  let units : Core_type.leaf = Vector [] in
  let integer integer value : Core_ir.constant = Integer { integer; value = Exact.of_int value } in
  let objects : Core_ir.constant_object list =
    [
      { object_id = 0; object_type = bytes_vector; span = at 1;
        contents =
          Elements (List.map (fun n -> [ integer U8 n ]) [ 7; 8; 9; 250; 5 ]) };
      { object_id = 1; object_type = words_vector; span = at 2;
        contents = Elements [ [ integer I32 (-1) ]; [ integer I32 70000 ] ] };
      { object_id = 2; object_type = rows; span = at 3;
        contents =
          Elements
            [ [ Object { object_id = 0; object_type = bytes_vector } ];
              [ Object { object_id = 0; object_type = bytes_vector } ] ] };
      { object_id = 3; object_type = units; span = at 4;
        contents = Elements [ []; []; [] ] };
    ]
  in
  let program : Core_ir.program = { datatypes = []; functions = []; entries = []; objects } in
  let layout = Result.get_ok (Layout.program []) in
  let shapes = Result.get_ok (Layout.shapes layout ~messages:[] (Result.get_ok (Core_check.check program))) in
  let placed =
    match Constant_section.place shapes objects with
    | Ok placed -> placed
    | Error refusal -> Alcotest.fail (Constant_section.describe refusal)
  in
  let word value = String.init Image.word_bytes (fun i -> Char.chr ((value lsr (8 * i)) land 0xFF)) in
  let header leaf payload =
    word (payload lor (Layout.shape_id shapes (Object leaf) lsl Image.object_header_shape_shift))
  in
  let first = 1 lsl Image.image_reference_bit in
  let expected =
    String.concat ""
      [
        header bytes_vector 3; word 5; "\007\008\009\250\005\000\000\000";

        header words_vector 2; word 0xFFFF_FFFF; word 70000;
        header rows 2; word first; word first;
        header units 1; word 3;
      ]
  in
  Alcotest.(check string) "section" expected (Emit.constant_bytes layout placed);
  Alcotest.(check (list int)) "references" [ first; first + 16; first + 28; first + 40 ]
    (List.map (Constant_section.reference placed) [ 0; 1; 2; 3 ])

(* A top-level vector whose elements are lists: its elements reference
   the lists' cells, constant objects written before it, and the program
   compiles. *)
let boxed_element_accepted () =
  let text = "val table = Vector.fromList [[1], [2, 3]]\nfun main () = Vector.length table\n" in
  match Driver.program Driver.chosen ~path:"test.sml" text with
  | Ok _ -> ()
  | Error (Internal message) -> Alcotest.fail message
  | Error (Refused messages) -> Alcotest.fail (String.concat "\n" messages)

let named_fault () =
  let names = fst (Core_name.program_names ()) in
  let at line =
    { Span.file = Source_text.path "test.sml";
      start = { line; column = 1 };
      stop = { line; column = 2 } }
  in
  let faulting name line fault : Ssa_ir.func =
    let n = Core_name.var names "n" (Integer U32) (at line) in
    {
      name = Core_name.func names name (at line);
      role = Direct;
      results = [ Integer U32 ];
      marks = Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] };
      region = None;
      blocks =
        [ { parameters = [ n ]; instructions = []; terminator = Fault fault;
            place = Place.v (at line) ~written_in:(Core_name.func names name (at line)) ~entered_at:None } ];
    }
  in
  let program : Ssa_ir.program =
    { datatypes = []; functions = [ faulting "f" 1 Bounds; faulting "g" 2 Quota ]; objects = []; flat_refs = [] }
  in
  let layout = Result.get_ok (Layout.program []) in
  let checked =
    match Ssa_check.check Ssa_check.no_captures program with
    | Ok checked -> checked
    | Error failure -> Alcotest.fail (Ssa_check.invariant_name failure.invariant)
  in
  let emitted =
    let shapes =
      Result.get_ok
        (Layout.shapes layout ~messages:[]
           (Result.get_ok
              (Core_check.check { datatypes = []; functions = []; entries = []; objects = [] })))
    in
    match slotted layout shapes checked with
    | Error message -> Alcotest.fail message
    | Ok (layout, shapes, checked) -> (
        match emit_every layout shapes checked with
        | Ok emitted -> (checked, codes emitted.functions)
        | Error refusal -> Alcotest.fail (Emit.describe refusal))
  in
  check_function emitted "f" [ "last slot 0"; "FAULT 3" ];
  check_function emitted "g" [ "last slot 0"; "FAULT 9" ]

(* The window load and the byte reversal.  No source program makes either,
   so the SSA is built by hand: [narrow (o, p)] loads the 16 bits 8
   bits past p of the owner o and reverses their two bytes, and
   [wide (o, p)] loads the 64 bits 1 bit past p and reverses all eight.
   In each, o is in slot 0 and p in slot 1, and the window at the
   result's place from slot 2, one slot for 16 bits and a pair for 64;
   the base is copied into the two scratch words above it (MOV), LDW
   names them and the window's width and displacement, and REV or REV64
   reverses the window in place by its count, the result sharing the
   window's slots since the window dies there. *)
let bit_data () =
  let names = fst (Core_name.program_names ()) in
  let at = { Span.file = Source_text.path "test.sml"; start = { line = 1; column = 1 };
             stop = { line = 1; column = 2 } } in
  let place = Place.v at ~written_in:(Core_name.func names "written" at) ~entered_at:None in
  let var name leaf = Core_name.var names name leaf at in
  let loading name ~width ~displacement ~count : Ssa_ir.func =
    let o = var "o" Owner and p = var "p" (Integer I32) in
    let integer = Core_ir.window_integer width in
    let x = var "x" (Integer integer) and y = var "y" (Integer integer) in
    let instruction defined computation : Ssa_ir.instruction =
      { defined = [ defined ]; operation = Compute computation; place }
    in
    {
      name = Core_name.func names name at;
      role = Direct;
      results = [ Integer integer ];
      marks = Core_type.{ parameter_marks = [ Plain; Plain ]; result_marks = [ Plain ] };
      region = None;
      blocks =
        [ { parameters = [ o; p ];
            instructions =
              [ instruction x (Load_window { owner = Var o; offset = Var p; counted = In_bits; width; displacement });
                instruction y (Reverse_bytes { at = integer; count; operand = Var x }) ];
            terminator = Return [ Var y ]; place } ];
    }
  in
  let program : Ssa_ir.program =
    { datatypes = []; objects = []; flat_refs = [];
      functions =
        [ loading "narrow" ~width:16 ~displacement:8 ~count:2;
          loading "wide" ~width:64 ~displacement:1 ~count:8 ] }
  in
  let layout = Result.get_ok (Layout.program []) in
  let checked =
    match Ssa_check.check Ssa_check.no_captures program with
    | Ok checked -> checked
    | Error failure -> Alcotest.fail (Ssa_check.invariant_name failure.invariant)
  in
  let shapes =
    Result.get_ok
      (Layout.shapes layout ~messages:[]
         (Result.get_ok
            (Core_check.check { datatypes = []; functions = []; entries = []; objects = [] })))
  in
  let emitted =
    match slotted layout shapes checked with
    | Error message -> Alcotest.fail message
    | Ok (layout, shapes, checked) -> (
        match emit_every layout shapes checked with
        | Ok emitted -> (checked, codes emitted.functions)
        | Error refusal -> Alcotest.fail (Emit.describe refusal))
  in
  check_function emitted "narrow"
    [ "last slot 2"; "LDW r2,r0,16,8"; "REV r2,2"; "RET r2,1" ];
  check_function emitted "wide"
    [ "last slot 3"; "LDW r2,r0,64,1"; "REV64 r2,8"; "RET r2,2" ]

(* Refusals *)

let reason_name (reason : Emit.reason) =
  match reason with
  | Branch_out_of_reach -> "a branch out of reach"
  | Too_many_functions -> "too many functions"

(* [layout, checked] refused for [expected], with the diagnostic
   [diagnostic]. *)
let check_refused expected diagnostic (layout, shapes, checked) =
  match emit_every layout shapes checked with
  | Error refusal ->
      Alcotest.(check string) "reason" (reason_name expected)
        (reason_name refusal.reason);
      Alcotest.(check string) "diagnostic" diagnostic (Emit.describe refusal)
  | Ok _ -> Alcotest.fail (reason_name expected ^ " was emitted")

(* A loop of [additions] additions of a constant, seven bytes each (the load
   of 1 and the addition), whose jump goes back to the entry.  main calls f
   twice, so f is a function of its own, which the diagnostic names. *)
let long_loop additions =
  let binding index = Printf.sprintf "val a%d = a%d + 1" (index + 1) index in
  Printf.sprintf
    "fun f (n : int, a0 : int) =\n\
    \  if n = 0 then a0 else let %s in f (n - 1, a%d) end\n\
     fun main () = f (3, 0) + f (4, 0)\n"
    (String.concat "\n" (List.init additions binding))
    additions

(* The longest such loop that a branch spans, and the same with one addition
   more: the first jumps back by less than seven bytes under the reach. *)
let branch_out_of_reach () =
  let code = (function_named (emitted_exn (long_loop 4_679)) "f").code in
  let reach = (Instruction.range Delta).low in
  let back =
    match decoded code with
    | Error message -> Alcotest.fail message
    | Ok instructions ->
        List.fold_left
          (fun least (_, instruction) ->
            match Instruction.value instruction Delta with
            | delta -> min least delta
            | exception Invalid_argument _ -> least)
          0 instructions
  in
  Alcotest.(check bool)
    (Printf.sprintf "a jump of %d is within seven bytes of the reach" back)
    true
    (reach <= back && back < reach + 7);
  check_refused Branch_out_of_reach
    "test.sml:1:5: f.1 is too large: a branch of its code reaches past the \
     -32768 to 32767 bytes a branch spans; split the function"
    (assigned_exn (long_loop 4_680))

(* Sharing bit tests *)

let code_or_refusal options text =
  match Driver.program options ~path:"test.sml" text with
  | Ok compiled -> Ok (Driver.sections compiled).code_section
  | Error (Refused messages) -> Error (String.concat "\n" messages)
  | Error (Internal message) -> Alcotest.fail message

let built_or_refused bit_tests = code_or_refusal { Driver.chosen with bit_tests }

(* The last build the driver tries, with no choice that can cost room. *)
let no_choice : Driver.options =
  { Driver.chosen with
    closures = Keep_closures; calls = Keep_calls; first_tests = Test_in_callee; bit_tests = Each_rule;
    branches = Compare_then_branch; additions = Load_constant }

let built bit_tests text = Result.to_option (built_or_refused bit_tests text)

let refused_for_reach message =
  String.starts_with ~prefix:"test.sml:2:5: f.1 is too large: a branch of its code" message

(* A program whose f makes [copies] matches, one after another in one arm
   of a conditional, whose branch spans them all.  Rule [i] of a match
   tests the bytes at the places [rules] gives it, of [bytes]. *)
let matches_in_a_branch ~bytes ~copies rules =
  let rule i places =
    let byte j = if List.mem j places then "1:u8" else "_:u8" in
    Printf.sprintf "<<%s>> => %d" (String.concat ", " (List.init bytes byte)) i
  in
  let rules = String.concat " | " (List.mapi rule rules) in
  let sum i = Printf.sprintf "val a%d = a%d + (case b of %s | _ => 99)" (i + 1) i rules in
  Printf.sprintf
    "val frame = Bytes.buildHeap <<1:u8>>\n\
     fun f (b : bytes, c : bool) =\n\
    \  if c then let val a0 = 0\n%s in a%d end else 0\n\
     fun main () = f (frame, true) + f (frame, false)\n"
    (String.concat "\n" (List.init copies sum))
    copies

(* Rule [i] of [n] tests bytes [i] and [n + i] alone. *)
let own_places n = List.init n (fun i -> [ i; n + i ])

(* Rules whose trees grow by sharing: rule [i] tests bytes [i] and [i + 1],
   so each byte within is tested by two of them. *)
let each_place_twice = [ [ 0; 1 ]; [ 1; 2 ]; [ 2; 3 ]; [ 3; 4 ] ]

(* Rules that test places of their own gain only loads by a tree that
   shares their tests, and the rows after each test are copied under both
   of its outcomes, so nothing but the size test of match compilation keeps
   the code of ten such rules from being 69 times that of the rules'. *)
let own_places_take_own_code () =
  List.iter
    (fun (n, copies) ->
      let text = matches_in_a_branch ~bytes:(2 * n) ~copies (own_places n) in
      Alcotest.(check bool)
        (Printf.sprintf "%d rules, %d times" n copies)
        true
        (Option.is_some (built Each_rule text) && built Shared text = built Each_rule text))
    [ (3, 1); (10, 1); (10, 2) ]

(* [rules] without those an earlier rule leaves no value: the ones that
   test every place it tests. *)
let without_redundant rules =
  let covers places earlier = List.for_all (fun place -> List.mem place places) earlier in
  List.fold_left
    (fun kept places -> if List.exists (covers places) kept then kept else places :: kept)
    [] rules
  |> List.rev

(* Match compilation compares the work of a match's two trees.  Over rules
   of any places the work follows the code closely enough that the code
   with the tests shared is at most twice that of the rules' own. *)
let shared_code_is_bounded =
  let gen =
    QCheck2.Gen.(
      let* bytes = int_range 4 24 in
      let place = int_range 0 (bytes - 1) in
      let* rules = list_size (int_range 2 12) (list_size (int_range 1 3) place) in
      pure (matches_in_a_branch ~bytes ~copies:1 (without_redundant rules)))
  in
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 71 |])
    (QCheck2.Test.make ~name:"shared bit tests at most double the code" ~count:60
       ~print:Fun.id gen
       (fun text ->
         match (built Each_rule text, built Shared text) with
         | Some own, Some shared ->
             String.length shared <= 2 * String.length own
             || QCheck2.Test.fail_reportf "%d bytes shared, %d own" (String.length shared)
                  (String.length own)
         | None, _ | Some _, None -> QCheck2.Test.fail_report "the program is refused"))

type near_reach = { kept : int; given_up : int; refused : int }

(* No program that compiles with no choice is refused with the tests shared,
   or with every choice, where a branch spans matches whose code with the
   tests unshared is just below or above what a branch reaches.  Some matches
   grow by sharing, so a program of many can be past the reach with the tests
   shared alone: it is then the program that no choice gives. *)
let sharing_refuses_nothing () =
  let reach = (Instruction.range Delta).high in
  let code_of rules ~bytes copies =
    let text = matches_in_a_branch ~bytes ~copies rules in
    ( code_or_refusal no_choice text,
      Result.to_option (code_or_refusal { no_choice with bit_tests = Shared } text),
      Option.is_some (built Shared text) )
  in
  let size = function Ok code -> String.length code | Error message -> Alcotest.fail message in
  let near seen (rules, bytes, percent) =
    let one, _, _ = code_of rules ~bytes 1 and two, _, _ = code_of rules ~bytes 2 in
    let copies = reach * percent / 100 / (size two - size one) in
    match code_of rules ~bytes copies with
    | Error message, _, _ ->
        Alcotest.(check bool) "refused for a branch" true (refused_for_reach message);
        { seen with refused = seen.refused + 1 }
    | Ok _, None, _ -> Alcotest.failf "%d matches are refused with bit tests shared" copies
    | Ok _, _, false -> Alcotest.failf "%d matches are refused with every choice" copies
    | Ok own, Some shared, true ->
        if String.equal own shared then { seen with given_up = seen.given_up + 1 }
        else { seen with kept = seen.kept + 1 }
  in
  let seen =
    List.fold_left near
      { kept = 0; given_up = 0; refused = 0 }
      [
        (own_places 2, 4, 75); (own_places 2, 4, 97); (own_places 2, 4, 130);
        (own_places 6, 12, 97); (each_place_twice, 5, 97);
      ]
  in
  Alcotest.(check (triple int int int))
    "shared trees kept, given up, programs refused both ways" (1, 3, 1)
    (seen.kept, seen.given_up, seen.refused)

(* A program whose branch spans too much with copies, and with every call kept
   until no bit test is shared.  Its image has every other choice of the
   program as written, and the listing says why its copies were given up. *)
let one_choice_given_up () =
  let text copies =
    matches_in_a_branch ~bytes:5 ~copies each_place_twice
    ^ "fun small (x : int) = x * 3\n\
       fun main () = f (frame, true) + f (frame, false) + small 1 + small 2\n"
  in
  let compiled options copies = Driver.program options ~path:"test.sml" (text copies) in
  let accepted = function
    | Ok t -> t
    | Error (Driver.Refused texts) -> Alcotest.fail (String.concat "; " texts)
    | Error (Internal text) -> Alcotest.fail text
  in
  let size copies = String.length (Driver.sections (accepted (compiled no_choice copies))).code_section in
  let reach = (Instruction.range Delta).high in
  let copies = reach * 97 / 100 / (size 2 - size 1) in
  let last = accepted (compiled Driver.chosen copies) in
  let image t = accepted (Driver.image t) in
  let each_rule =
    { Driver.chosen with
      closures = Keep_closures; calls = Keep_calls; first_tests = Test_in_callee; bit_tests = Each_rule }
  in
  Alcotest.(check bool) "the image without shared tests" true
    (String.equal (image last) (image (accepted (compiled each_rule copies))));
  let listing = accepted (Driver.listing last) in
  Alcotest.(check bool) "the listing says why" true
    (List.exists
       (String.starts_with ~prefix:"the program as written built, every call kept, since this was refused: ")
       (String.split_on_char '\n' listing))

(* A match that compiles only with its bit tests shared, in a program whose
   f is refused either way: the refusal is f's, not that of the match whose
   tree the second build cannot make.  Rule [i] of g tests its byte and the
   subject [xi] alone, so with the byte's test in the rules' guards the
   tree doubles with each rule.  The program's [main] is the last. *)
let first_refusal_is_reported () =
  let rules = 14 in
  let each separator part = String.concat separator (List.init rules part) in
  let rule i =
    Printf.sprintf "(<<%d:u8>>, %s) => %d" (i + 1)
      (each ", " (fun j -> if i = j then "true" else "_"))
      i
  in
  let g =
    Printf.sprintf "fun g (b : bytes, %s) = case (b, %s) of %s | _ => 99\n"
      (each ", " (Printf.sprintf "x%d : bool"))
      (each ", " (Printf.sprintf "x%d"))
      (each " | " rule)
  in
  let g_and_f copies =
    matches_in_a_branch ~bytes:4 ~copies (own_places 2)
    ^ g
    ^ Printf.sprintf "fun main () = f (frame, true) + f (frame, false) + g (frame, %s)\n"
        (each ", " (fun _ -> "true"))
  in
  let refused_for reason bit_tests copies =
    match built_or_refused bit_tests (g_and_f copies) with
    | Ok _ -> Alcotest.fail "the program compiles"
    | Error message -> Alcotest.(check bool) message true (reason message)
  in
  Alcotest.(check bool) "g compiles shared" true (Option.is_some (built Shared (g_and_f 1)));
  refused_for (fun message -> not (refused_for_reach message)) Each_rule 1;
  refused_for refused_for_reach Shared 800

(* The generator *)

let functions_emitted = ref 0

(* What admission's branch and end rules check of one function, and that
   each instruction encodes back to the bytes it was read from. *)
let well_formed ~functions (func : Code_sections.func) =
  match decoded func.code with
  | Error message -> Some message
  | Ok instructions ->
      let starts = List.map fst instructions in
      let problem (pc, instruction) =
        let info = Isa.opcode_info instruction.Instruction.opcode in
        let value = Instruction.value instruction in
        if
          Instruction.encode instruction
          <> String.sub func.code pc (Instruction.length instruction)
        then
          Some (Printf.sprintf "pc %d encodes otherwise" pc)
        else
          match info.trailing with
          | Trailing_s
            when not (List.mem (pc + value Delta) starts) ->
              Some (Printf.sprintf "pc %d branches to no instruction start" pc)
          | Trailing_fn when value Function >= functions ->
              Some (Printf.sprintf "pc %d names no function" pc)
          | Trailing_s | Trailing_fn | Trailing_k | Trailing_shape
          | Trailing_descriptor | Trailing_field | Trailing_field_addend | Trailing_indexed
          | Trailing_window | Trailing_indexed_addend | Trailing_byte_at
          | Trailing_operation | Trailing_none ->
              None
      in
      let last_falls_through =
        match List.rev instructions with
        | (_, instruction) :: _ -> (
            match (Isa.opcode_info instruction.Instruction.opcode).flow with
            | Flow_jump | Flow_end | Flow_return | Flow_tail -> false
            | Flow_seq | Flow_cond | Flow_refusal | Flow_pause | Flow_call | Flow_opening ->
                true)
        | [] -> true
      in
      if last_falls_through then Some "the code runs off its end"
      else List.find_map problem instructions

(* Where each root map of one function stands: [`Collects] at an
   instruction the instruction table marks as a collection point,
   [`Continues] right after a [CALL], or the problem with it.  A map
   stands at an instruction start, lists its slots once each in ascending
   order and is not empty; the maps ascend by PC. *)
let map_points (func : Code_sections.func) =
  match decoded func.code with
  | Error message -> Error message
  | Ok instructions ->
      let opcodes where =
        List.filter_map
          (fun (start, instruction) ->
            if where start (Instruction.length instruction) then
              Some instruction.Instruction.opcode
            else None)
          instructions
      in
      let point (map : Code_sections.root_map) =
        let at = opcodes (fun start _ -> start = map.pc) in
        let after = opcodes (fun start length -> start + length = map.pc) in
        if map.slots = [] || map.slots <> List.sort_uniq Int.compare map.slots then
          Error (Printf.sprintf "the map at pc %d is empty or not ascending" map.pc)
        else
          match (at, after) with
          | [ opcode ], _ when (Isa.opcode_info opcode).collection_point -> Ok `Collects
          | [ _ ], [ opcode ] when (Isa.opcode_info opcode).flow = Flow_call -> Ok `Continues
          | _ ->
              Error
                (Printf.sprintf "the map at pc %d is at no collection point or continuation"
                   map.pc)
      in
      let pcs = List.map (fun (map : Code_sections.root_map) -> map.pc) func.root_maps in
      if pcs <> List.sort_uniq Int.compare pcs then Error "the maps do not ascend by PC"
      else
        List.fold_right
          (fun map points ->
            Result.bind points (fun points -> Result.map (fun p -> p :: points) (point map)))
          func.root_maps (Ok [])

let emits_and_decodes self (generated : Program_gen.t) =
  match assigned self generated.program with
  | Error message when String.starts_with ~prefix:"Slots_check" message ->
      QCheck2.Test.fail_report message
  | Error _ -> true
  | Ok (layout, shapes, checked) -> (
      match
        ( emit_every layout shapes checked,
          emit_every layout shapes checked )
      with
      | Error refusal, _ | _, Error refusal ->
          QCheck2.Test.fail_report (Emit.describe refusal)
      | Ok ({ functions; _ } as emitted), Ok { functions = again; _ } -> (
          let bytes functions =
            List.map
              (fun (func : Code_sections.func) ->
                (func.code, func.last_slot, func.root_maps))
              (codes functions)
          in
          if bytes functions <> bytes again then
            QCheck2.Test.fail_report "two emissions differ"
          else
            let count = List.length functions in
            let problem func =
              match (well_formed ~functions:count func, map_points func) with
              | Some problem, _ | None, Error problem -> Some problem
              | None, Ok _ -> None
            in
            match List.find_map problem (codes functions) with
            | Some problem -> QCheck2.Test.fail_report problem
            | None -> (
                (* The listing checks that every instruction has an
                   origin and every origin an instruction: the source map
                   is total. *)
                match
                  Result.map
                    (Listing.text no_choices checked emitted)
                    (Code_sections.write (codes functions))
                with
                | Error rule ->
                    QCheck2.Test.fail_report
                      (Image.form_rule_info rule).name
                | exception Internal_error.Stop { what; _ } ->
                    QCheck2.Test.fail_report what
                | Ok _ ->
                    functions_emitted := !functions_emitted + count;
                    true)))

(* Every kind of point gets its map at its PC: f reserves y's cell with r
   live, calls len with r and y live across it, makes an array (ALLOCN,
   reserving for itself) with r and y live and r its initial element, and
   calls len again with a live.  Its maps stand at the RESERVE, after the
   first CALL, at the ALLOCN and after the second CALL, in that order;
   main's reservations of its ref cells have nothing live, so no map. *)
let root_maps_at_points () =
  let emitted =
    emitted_exn ~basis:true
      "datatype l = N | C of int ref * l\n\
       fun len (x : l) = case x of N => 0 | C (_, t) => 1 + len t\n\
       fun f (r : int ref) =\n\
      \  let val y = C (r, N) val n = len y val a = Array.array (n, r)\n\
      \  in !r + len y + Array.length a end\n\
       fun main () = f (ref 1) + f (ref 2)\n"
  in
  let points name =
    match map_points (function_named emitted name) with
    | Ok points -> points
    | Error problem -> Alcotest.fail (name ^ ": " ^ problem)
  in
  let point = Alcotest.testable (fun ppf p ->
      Fmt.string ppf (match p with `Collects -> "collects" | `Continues -> "continues"))
      ( = )
  in
  Alcotest.(check (list point)) "the maps of f"
    [ `Collects; `Continues; `Collects; `Continues ] (points "f");
  Alcotest.(check (list point)) "the maps of main" [] (points "main")

(* Vector.fromList's cost: over the whole program, one ALLOCN (the array
   of zeros), one STEW (the write in the loop over the list, run once per
   element), one FREEZE (which makes the array the vector in place) and no
   LDEW: no element is read, so none is copied to a second object. *)
let vector_from_list_counts () =
  let _, functions =
    emitted_exn ~basis:true
      "fun f (x : int) = Vector.length (Vector.fromList [x, x + 1, 2])\n\
       fun main () = f 1 + f 2\n"
  in
  let opcodes =
    List.concat_map
      (fun (func : Code_sections.func) ->
        match decoded func.code with
        | Ok instructions ->
            List.map
              (fun (_, instruction) -> instruction.Instruction.opcode)
              instructions
        | Error problem -> Alcotest.fail problem)
      functions
  in
  let count opcode = List.length (List.filter (( = ) opcode) opcodes) in
  Alcotest.(check (list (pair string int)))
    "ALLOCN, STEW, FREEZE, LDEW"
    [ ("ALLOCN", 1); ("STEW", 1); ("FREEZE", 1); ("LDEW", 0) ]
    [ ("ALLOCN", count Isa_types.Opcode_allocn);
      ("STEW", count Isa_types.Opcode_stew);
      ("FREEZE", count Isa_types.Opcode_freeze);
      ("LDEW", count Isa_types.Opcode_ldew) ]

(* Each opcode's count over the whole program [text] compiles to. *)
let opcode_counts text opcodes =
  let _, functions = emitted_exn ~basis:true text in
  let emitted =
    List.concat_map
      (fun (func : Code_sections.func) ->
        match decoded func.code with
        | Ok instructions ->
            List.map
              (fun (_, instruction) -> instruction.Instruction.opcode)
              instructions
        | Error problem -> Alcotest.fail problem)
      functions
  in
  List.map
    (fun (name, opcode) -> (name, List.length (List.filter (( = ) opcode) emitted)))
    opcodes

let object_opcodes =
  [ ("ALLOCN", Isa_types.Opcode_allocn); ("STEW", Isa_types.Opcode_stew);
    ("FREEZE", Isa_types.Opcode_freeze); ("LDEW", Isa_types.Opcode_ldew) ]

(* Vector.tabulate's cost: one ALLOCN (the array of zeros), one STEW (the
   write in the loop over the indices, run once per element, after the
   ALLOCN's own write of zeros: two writes per element), one FREEZE (the
   array made the vector in place) and no LDEW: no element is read, so
   none is copied to a second object. *)
let vector_tabulate_counts () =
  Alcotest.(check (list (pair string int)))
    "ALLOCN, STEW, FREEZE, LDEW"
    [ ("ALLOCN", 1); ("STEW", 1); ("FREEZE", 1); ("LDEW", 0) ]
    (opcode_counts
       "fun f (x : int) = Vector.length (Vector.tabulate (x, fn i => x + i))\n\
        fun main () = f 1 + f 2\n"
       object_opcodes)

(* A read of a top-level vector: the vector is built at build time into
   the image, so the program reads it in place with one LDEW per read and
   allocates, writes and freezes nothing. *)
let top_level_vector_read_counts () =
  Alcotest.(check (list (pair string int)))
    "ALLOCN, STEW, FREEZE, LDEW"
    [ ("ALLOCN", 0); ("STEW", 0); ("FREEZE", 0); ("LDEW", 1) ]
    (opcode_counts
       "val table = Vector.tabulate (4, fn i => i * i)\n\
        fun f (x : int) = Vector.sub (table, x)\n\
        fun main () = f 1 + f 2\n"
       object_opcodes)

(* A call's continuation that is a collection point: the else branch
   calls h (called from main too, and with an effect, so it is neither
   inlined nor dropped) and jumps, with no move, to the join block, whose first
   instruction reserves the cell of [ref 0], so the jump is elided and the
   continuation is the RESERVE.  The call's result goes to the join's dead
   parameter, and nothing is live at the reservation, so g has no map
   there: the then branch reaches the RESERVE without writing the result's
   slot, and a map listing it would hand the collector a word that need
   not be a reference. *)
let continuation_at_collection_point () =
  let emitted =
    emitted_exn ~basis:true
      "fun h (r : int ref) = (r := !r + 1; r)\n\
       fun g (c : bool, r : int ref) =\n\
      \  let val _ = if c then r else h r in ref 0 end\n\
       fun main () = !(g (true, ref 1)) + !(h (ref 3)) + !(g (false, ref 2))\n"
  in
  let g = function_named emitted "g" in
  Alcotest.(check (list (pair int (list int))))
    "the maps of g" []
    (List.map (fun (map : Code_sections.root_map) -> (map.pc, map.slots)) g.root_maps)

(* The counts of the RESERVEs of the function named [name], in code
   order. *)
let reserve_counts emitted name =
  match decoded (function_named emitted name : Code_sections.func).code with
  | Ok instructions ->
      List.filter_map
        (fun (_, instruction) ->
          if instruction.Instruction.opcode = Isa_types.Opcode_reserve then
            Some (Instruction.value instruction Constant)
          else None)
        instructions
  | Error problem -> Alcotest.fail problem

(* A straight-line group of allocations gets one RESERVE: f builds three
   cells of two payload words each, with an addition (which may fault,
   but falls through) between them, so its one RESERVE counts the three
   objects with their headers. *)
let one_reservation_per_group () =
  let emitted =
    emitted_exn ~basis:true
      "datatype t = N | C of int * t\n\
       fun f (x : int) = C (x, C (x + 1, C (x + 2, N)))\n\
       fun head (l : t) = case l of C (a, _) => a | N => 0\n\
       fun main () = head (f 1) + head (f 2)\n"
  in
  Alcotest.(check (list int))
    "the RESERVEs of f"
    [ 3 * (2 + Image.object_header_words) ]
    (reserve_counts emitted "f")

(* A group ends at an instruction an edge reaches, where the verifier's
   balance is zero: g's cell of x is made before the branch on c and its
   cell of y in the block both branches join, so each gets its own
   RESERVE. *)
let reservation_split_at_edge_target () =
  let emitted =
    emitted_exn ~basis:true
      "fun g (c : bool, x : int) =\n\
      \  let val a = ref x val y = if c then x else x + 1 val b = ref y\n\
      \  in !a + !b end\n\
       fun main () = g (true, 1) + g (false, 2)\n"
  in
  let cell = 1 + Image.object_header_words in
  Alcotest.(check (list int)) "the RESERVEs of g" [ cell; cell ] (reserve_counts emitted "g")

let no_span = Span.of_lexing (Lexing.dummy_pos, Lexing.dummy_pos)

(* The grouping itself: a group spans instructions that pass the
   reservation on, closes at one that ends it, and closes before an
   allocation that would take it past the limit, which opens the next;
   an allocation over the limit alone is an internal error. *)
let reservation_groups () =
  let counts roles = Reservations.counts ~span:no_span ~limit:10 ~before:[] roles ~after:[] in
  Alcotest.(check (list (option int)))
    "the counts under a limit of 10"
    [ Some 8; None; None; Some 4; None; Some 3; Some 10; None ]
    (counts [ Allocates 4; Passes; Allocates 4; Allocates 4; Ends; Allocates 3; Allocates 10; Passes ]);
  match counts [ Passes; Allocates 11 ] with
  | _ -> Alcotest.fail "an allocation over the limit was given a RESERVE"
  | exception Internal_error.Stop _ -> ()

(* A receive with a deadline counts what the first instruction after its branch
   allocates, where there is room, and that one reserves nothing; no other
   allocation joins from another block. *)
let reservation_across_a_wait () =
  let check name ~first ~next expected =
    let counts = Reservations.counts ~span:no_span ~limit:10 in
    Alcotest.(check (pair (list (option int)) (list (option int))))
      name expected
      (counts ~before:[] first ~after:next, counts ~before:first next ~after:[])
  in
  check "the message's object" ~first:[ Receives_by 4; Passes ] ~next:[ Allocates 3; Allocates 2 ]
    ([ Some 7; None ], [ None; Some 2 ]);
  check "past the limit" ~first:[ Receives_by 8 ] ~next:[ Allocates 3 ] ([ Some 8 ], [ Some 3 ]);
  check "not first" ~first:[ Receives_by 4 ] ~next:[ Passes; Allocates 3 ]
    ([ Some 4 ], [ None; Some 3 ]);
  check "a receive that only waits" ~first:[ Receives 4 ] ~next:[ Allocates 3 ]
    ([ Some 4 ], [ Some 3 ]);
  check "a call between" ~first:[ Receives_by 4; Ends ] ~next:[ Allocates 3 ]
    ([ Some 4; None ], [ Some 3 ])

(* The listing's check that every instruction has an origin bites: with
   the last origin of sum.1 dropped, the listing is an internal error. *)
let listing_needs_every_origin () =
  let layout, shapes, checked = assigned_exn loop_text in
  let emitted =
    match emit_every layout shapes checked with
    | Ok emitted -> emitted
    | Error refusal -> Alcotest.fail (Emit.describe refusal)
  in
  let functions = emitted.functions in
  let dropped =
    List.mapi
      (fun id (func : Emit.func) ->
        match List.rev func.origins with
        | _ :: kept when id = 1 -> { func with origins = List.rev kept }
        | _ -> func)
      functions
  in
  let sections =
    match Code_sections.write (codes functions) with
    | Ok sections -> sections
    | Error _ -> Alcotest.fail "the loop's sections are not written"
  in
  ignore (Listing.text no_choices checked emitted sections ~messages:"" ~services:[]);
  match Listing.text no_choices checked { emitted with functions = dropped } sections
          ~messages:"" ~services:[]
  with
  | exception Internal_error.Stop { what; _ } ->
      Alcotest.(check string)
        "internal error"
        "the listing met an instruction of sum.1 whose origin emission did \
         not record"
        what
  | _ -> Alcotest.fail "a listing was made with an origin dropped"

let generated name self =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 46 |])
    (QCheck2.Test.make ~name ~count:2_000
       ~print:(fun (generated : Program_gen.t) ->
         Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:false) (emits_and_decodes self))

let generator_reaches () =
  Alcotest.(check bool)
    "functions emitted from the generator's programs" true
    (!functions_emitted > 1_000)

(* Function values through emission.  Each program, one of each form of
   function value, is assigned slots, checked and emitted; the instructions
   of all its functions are counted by mnemonic: ALLOC for each closure
   allocation, CALLC for a call through a value, TAILCALLC for one in tail
   position, CALL and TAILCALL for the direct calls (with an environment
   or not), and an LDF from the closure for each captured word closure
   code loads on entry. *)
let mnemonics text =
  List.filter_map
    (fun line ->
      match String.split_on_char ' ' (String.trim line) with
      | "" :: _ | [] -> None
      | mnemonic :: _ -> Some mnemonic)
    (String.split_on_char '\n' text)

let function_value_listing () =
  let expected = ref [] and received = ref [] in
  let counted name counts text =
    let _, functions = emitted_exn text in
    let all = List.concat_map (fun func -> mnemonics (text_of func)) functions in
    let count mnemonic = List.length (List.filter (String.equal mnemonic) all) in
    expected := (name, counts) :: !expected;
    received :=
      (name, List.map count [ "ALLOC"; "CALLC"; "TAILCALLC"; "CALL"; "TAILCALL"; "LDF" ])
      :: !received
  in
  let compared () =
    Alcotest.(check (list (pair string (list int))))
      "ALLOC, CALLC, TAILCALLC, CALL, TAILCALL, LDF of each program" (List.rev !expected)
      (List.rev !received)
  in
  counted "a fn applied where it stands" [ 0; 0; 0; 1; 0; 0 ]
    "fun main () = (fn (x : int) => x + 1) 2 + 0\n";
  counted "a fn passed and called through, in tail position" [ 1; 0; 1; 0; 0; 1 ]
    "fun app (f : int -> int, x : int) = f x\n\
     fun main () = let val k = 3 in app (fn x => x + k, 4) end\n";
  counted "a known closure called directly" [ 1; 0; 0; 2; 0; 1 ]
    "fun main () =\n\
    \  let val k = 5 val f = fn (x : int) => x + k in f 1 + f 2 end\n";
  counted "a partial application" [ 1; 0; 1; 0; 0; 1 ]
    "fun add (a : int) (b : int) = a + b\n\
     fun app (f : int -> int) = f 2\n\
     fun main () = app (add 1)\n";
  counted "a fun used both ways" [ 0; 1; 0; 1; 1; 0 ]
    "fun inc (x : int) = x + 1\n\
     fun app (f : int -> int) = f 1\n\
     fun main () = inc 2 + app inc\n";
  counted "a member of a recursive group used as a value" [ 0; 1; 0; 0; 0; 0 ]
    "fun app (f : int -> bool) = f 4\n\
     fun main () =\n\
    \  let\n\
    \    fun even 0 = true | even n = odd (n - 1)\n\
    \    and odd 0 = false | odd n = even (n - 1)\n\
    \  in if app even then 1 else 0 end\n";
  counted "nested closures capturing closures" [ 2; 0; 1; 2; 0; 2 ]
    "fun main () =\n\
    \  let val k = 2\n\
    \      val f = fn (x : int) => x * k\n\
    \      val g = fn (y : int) => f y + f (y + 1)\n\
    \      fun app (h : int -> int) = h 3\n\
    \  in app g end\n";
  counted "a value call not in tail position" [ 0; 1; 0; 0; 0; 0 ]
    "fun app (f : int -> int) = f 1 + 1\n\
     fun main () = app (fn x => x * 2)\n";
  counted "a tail call through a value in a function called twice"
    [ 0; 0; 1; 2; 0; 0 ]
    "fun app (f : int -> int, x : int) = f x\n\
     fun main () = app (fn x => x + 1, 1) + app (fn x => x + 2, 2)\n";
  compared ()

(* The instructions of each function of [functions], in order. *)
let instructions_of functions =
  List.map
    (fun (func : Code_sections.func) ->
      match decoded func.code with
      | Ok found ->
          List.map snd found
      | Error problem -> Alcotest.fail problem)
    functions

(* A closure's shape and its code agree: for each closure shape entry the
   compiler writes, the function its link names is the one function that
   loads under that shape, and it loads every payload word once, each
   from slot 0 (the closure) into its own slot, word i to the word index
   i, in order.  An LDF index off by one or a link naming another
   function in range is admitted by the verifier and runs wrong, so it is
   asserted here. *)
let closure_operands () =
  let checked name text =
    let layout, shapes, slotted = assigned_exn ~basis:true text in
    let emitted =
      match
        emit_every layout shapes slotted
      with
      | Ok emitted -> emitted
      | Error refusal -> Alcotest.fail (Emit.describe refusal)
    in
    let functions = instructions_of (codes emitted.functions) in
    let entries =
      Shape_entries.entries ~function_id:emitted.function_id shapes
    in
    let closures =
      List.concat
        (List.mapi
           (fun index (entry : Shape_section.entry) ->
             match entry with
             | Closure { function_id; payload } ->
                 [ (Image.builtin_shapes + index, function_id, payload.slots) ]
             | Constructor _ | Cell _ | Packed_array _ | Run_array _
             | Vector _ ->
                 [])
           entries)
    in
    if closures = [] then Alcotest.fail (name ^ ": no closure shape");
    List.iter
      (fun (shape, function_id, slots) ->
        let loads_of code =
          List.filter
            (fun (i : Instruction.t) ->
              i.opcode = Isa_types.Opcode_ldf && Instruction.value i Shape = shape)
            code
        in
        List.iteri
          (fun id code ->
            let loads = loads_of code in
            if id = function_id then begin
              Alcotest.(check (list int))
                (name ^ ": word indices") (List.init slots Fun.id)
                (List.map (fun i -> Instruction.value i Word_index) loads);
              Alcotest.(check (list int))
                (name ^ ": loaded from slot 0") (List.map (fun _ -> 0) loads)
                (List.map (fun i -> Instruction.value i Slot_b) loads);
              let targets = List.map (fun i -> Instruction.value i Slot_a) loads in
              Alcotest.(check int)
                (name ^ ": each word to its own slot, none to slot 0") slots
                (List.length
                   (List.sort_uniq compare (List.filter (( <> ) 0) targets)))
            end
            else
              Alcotest.(check int)
                (Printf.sprintf "%s: loads under shape %d in function %d" name
                   shape id)
                0 (List.length loads))
          functions)
      closures
  in
  checked "a closure over an int and a ref"
    "fun app (f : int -> int) = f 1\n\
     fun main () =\n\
    \  let val k = 4 val r = ref 2 in app (fn x => x + k + !r) end\n";
  checked "a closure over a two-word value and an int"
    "fun app (f : int -> real) = f 1\n\
     fun main () =\n\
    \  let val d = 2.5 val k = 3\n\
    \  in Real.trunc (app (fn x => d * Real.fromInt (x + k))) end\n";
  checked "two closures of different captures"
    "fun app (f : int -> int) = f 1\n\
     fun main () =\n\
    \  let val a = 1 val b = 2 val c = ref 3\n\
    \  in app (fn x => x + a) + app (fn x => x + b + !c) end\n"

(* The closures a program allocates, counted per function: a loop calling
   a known closure allocates none in the loop, the closure made once
   before it; a partial application in a loop allocates one closure each
   time round, in the loop's code, and nothing else does.  Each loop is
   called twice, so it is a function of its own, not a loop in place in
   its caller.  Only ALLOCs under a closure's shape count, so a ref or a
   constructor allocated beside them never does. *)
let closure_allocations () =
  (* The program's emitted functions and the count of closure ALLOCs in
     any list of them. *)
  let emitted text =
    let layout, shapes, checked = assigned_exn text in
    let closure_shapes =
      List.concat
        (List.mapi
           (fun index (shape : Layout.shape) ->
             match shape.subject with
             | Closure _ -> [ Image.builtin_shapes + index ]
             | Constructor _ | Object _ -> [])
           (Layout.shape_list shapes))
    in
    let functions =
      match
        emit_every layout shapes checked
      with
      | Ok emitted -> codes emitted.functions
      | Error refusal -> Alcotest.fail (Emit.describe refusal)
    in
    let allocs functions =
      List.length
        (List.filter
           (fun (i : Instruction.t) ->
             i.opcode = Isa_types.Opcode_alloc
             && List.mem (Instruction.value i Shape) closure_shapes)
           (List.concat (instructions_of functions)))
    in
    (checked, functions, allocs)
  in
  let allocations text name =
    let checked, functions, allocs = emitted text in
    allocs [ function_named (checked, functions) name ]
  in
  let all_allocations text =
    let _, functions, allocs = emitted text in
    allocs functions
  in
  let known =
    "fun main () =\n\
    \  let val k = 3\n\
    \      val f = fn (x : int) => x + k\n\
    \      fun loop (i : int, acc : int) =\n\
    \        if i = 0 then acc else loop (i - 1, f acc)\n\
    \  in loop (10, 0) + loop (5, 1) end\n"
  in
  Alcotest.(check (pair int int))
    "a known closure: made once in main, none in the loop" (1, 0)
    (allocations known "main", allocations known "loop");
  let partial =
    "fun add (a : int) (b : int) = a + b\n\
     fun app (f : int -> int) = f 2\n\
     fun loop (i : int, acc : int) =\n\
    \  if i = 0 then acc else loop (i - 1, acc + app (add i))\n\
     fun main () = loop (10, 0) + loop (5, 1)\n"
  in
  Alcotest.(check (pair int int))
    "a partial application: one in the loop, one in the whole program" (1, 1)
    (allocations partial "loop", all_allocations partial)

(* Merging equal functions *)

(* [text]'s program emitted with merging on and with it off. *)
let merged_and_every text =
  let layout, shapes, checked = assigned_exn ~basis:true text in
  let constants = placed_constants shapes checked in
  let emitted merging =
    match
      Emit.program Search_tree Tests_last Jump_past_jumps merging Fields_together Add_in_place
        layout shapes constants checked
    with
    | Ok emitted -> emitted
    | Error refusal -> Alcotest.fail (Emit.describe refusal)
  in
  (emitted Merge_equal, emitted Emit_every)

(* The code bytes of every function emitted under the source name [name]. *)
let instance_bytes (emitted : Emit.program) name =
  List.filter_map
    (fun (func : Emit.func) ->
      if Core_name.func_name func.name = name then
        Some (String.length func.code.code)
      else None)
    emitted.functions

(* [text] emits [fewer] functions fewer with merging on than off, with the
   duplicate function bytes zero on and [duplicate] off, [duplicate] given
   the code bytes of every instance of each name with merging off.  Each of
   [named] has two instances with merging off: a function called once is
   inlined into its caller, so each is called twice, and the check would
   pass with nothing left to merge. *)
let check_merged text ~named ~fewer ~duplicate =
  let merged, every = merged_and_every text in
  List.iter
    (fun name ->
      Alcotest.(check int) (name ^ "'s instances") 2
        (List.length (instance_bytes every name)))
    named;
  Alcotest.(check int) "functions merged away" fewer
    (List.length every.functions - List.length merged.functions);
  Alcotest.(check int) "duplicate bytes with merging on" 0 merged.duplicate_bytes;
  Alcotest.(check int) "duplicate bytes with merging off"
    (duplicate (instance_bytes every))
    every.duplicate_bytes

(* All but one of [sizes], which are equal. *)
let all_but_one sizes =
  match sizes with
  | first :: rest ->
      List.iter (Alcotest.(check int) "equal instances, equal bytes" first) rest;
      first * List.length rest
  | [] -> Alcotest.fail "no instance"

(* A polymorphic function used at int and at word that only moves its
   elements is emitted once.  Seed: key each function by its name, and it
   is emitted twice. *)
let merges_moving_instances () =
  check_merged
    "fun swap (a, b) = (b, a)\n\
     fun main () =\n\
    \  let val (x, _) = swap (swap (1, 2)) val (_, w) = swap (swap (0w3, 0w4))\n\
    \  in if w = 0w3 then x else 0 end\n"
    ~named:[ "swap" ] ~fewer:1
    ~duplicate:(fun bytes -> all_but_one (bytes "swap"))

(* A merged class reports the allocation sites of the function kept: the
   int and word instances of [mk] build one constructor each, and merging
   leaves one function with one site.  Seed: give the function kept the
   sites of every member of its class, and it has two. *)
let merged_class_keeps_one_site () =
  let merged, every =
    merged_and_every
      "datatype t = Nil | Cons of int * t\n\
       fun mk (a, b) = (b, a, Cons (1, Nil))\n\
       fun main () =\n\
      \  let val (i, _, _) = mk (1, 2) val (_, _, _) = mk (3, 4)\n\
      \      val (w, _, _) = mk (0w3, 0w4) val (_, _, _) = mk (0w5, 0w6)\n\
      \  in if w = 0w3 then i else 0 end\n"
  in
  let sites (emitted : Emit.program) =
    List.concat_map
      (fun (func : Emit.func) ->
        if Core_name.func_name func.name = "mk" then func.allocation_sites else [])
      emitted.functions
  in
  Alcotest.(check (pair int int)) "mk's allocation sites, merging off and on" (2, 1)
    (List.length (sites every), List.length (sites merged))

(* Three equal instances report the bytes of two.  Seed: count every
   member of a class, and the figure is the bytes of three. *)
let three_equal_instances () =
  check_merged
    "fun pick (a, b) = a\n\
     fun main () =\n\
    \  let val i = pick (pick (1, 2), 3) val w = pick (pick (0w1, 0w2), 0w3)\n\
    \      val b = pick (pick (true, false), true)\n\
    \  in if b then (if w = 0w1 then i else 0) else 0 end\n"
    ~named:[] ~fewer:2
    ~duplicate:(fun bytes -> all_but_one (bytes "pick"))

(* Two equal instances of [g] calling equal instances of [f]: with merging
   off both [f]'s and [g]'s second instance count, as [g]'s instances name
   their callees by the one kept for its class.  Seed: name each callee by
   its own function, and [g]'s are missed. *)
let equal_callers_of_equal_callees () =
  check_merged
    "fun f (a, b) = (b, a)\n\
     fun g p = f (f p)\n\
     fun main () =\n\
    \  let val (x, _) = g (g (1, 2)) val (_, w) = g (g (0w3, 0w4))\n\
    \  in if w = 0w3 then x else 0 end\n"
    ~named:[ "f"; "g" ] ~fewer:2
    ~duplicate:(fun bytes -> all_but_one (bytes "f") + all_but_one (bytes "g"))

(* A recursive function names its own call as such, and merges with its
   equal.  Seed: name a call of the function itself by its number, and the
   two stay two. *)
let recursive_instances () =
  check_merged
    "fun depth (n, x) = if n = 0 then x else (depth (n - 1, x); x)\n\
     fun main () =\n\
    \  let val w = depth (3, 0w7) in if w = 0w7 then depth (2, 5) else 0 end\n"
    ~named:[ "depth" ] ~fewer:1
    ~duplicate:(fun bytes -> all_but_one (bytes "depth"))

(* A cycle through two functions names its members as themselves: two
   equal groups of mutually recursive functions stay two. *)
let mutual_groups_stay () =
  check_merged
    "fun even (n, x) = if n = 0 then x else (odd (n - 1, x); x)\n\
     and odd (n, x) = if n = 0 then x else (even (n - 1, x); x)\n\
     fun main () =\n\
    \  let val w = odd (3, odd (4, even (3, even (4, 0w7))))\n\
    \  in if w = 0w7 then even (2, even (1, odd (2, odd (3, 5)))) else 0 end\n"
    ~named:[ "even"; "odd" ] ~fewer:0
    ~duplicate:(fun _ -> 0)

(* The parts of the key, each with a pair equal in every other part.
   Seed for each: leave the part out of the key, and the pair merges. *)

(* The layout: [id] at int and at a ref moves the same word. *)
let layout_in_key () =
  check_merged
    "fun id x = x\n\
     fun main () = let val r = id (id (ref 1)) in id (id 2) + !r end\n"
    ~named:[ "id" ] ~fewer:0
    ~duplicate:(fun _ -> 0)

(* The root maps: [hold] holds a value across the call of [tick] that is a
   scalar in one instance and a reference in the other, with equal
   layouts. *)
let root_maps_in_key () =
  check_merged
    "fun tick () = ()\n\
     fun hold (make, use) = let val v = make 1 in tick (); use v end\n\
     fun main () =\n\
    \  hold (fn n => n + 1, fn n => n) + hold (fn n => n + 2, fn n => n)\n\
    \  + hold (fn n => ref n, fn r => !r) + hold (fn n => ref (n + 1), fn r => !r)\n"
    ~named:[ "hold" ] ~fewer:0
    ~duplicate:(fun _ -> 0)

(* The source attribution: two functions written alike in two places. *)
let attribution_in_key () =
  check_merged
    "fun f x = x + 1\n\
     fun g x = x + 1\n\
     fun main () = f (f 1) + g (g 2)\n"
    ~named:[] ~fewer:0
    ~duplicate:(fun _ -> 0)

let () =
  Alcotest.run "emit"
    [
      ( "function values",
        [
          Alcotest.test_case "neighboring fields move in one step" `Quick field_runs;
          Alcotest.test_case "a run of fields does what its steps do" `Quick field_run_meaning;
          Alcotest.test_case "a constant is added to a field in one step" `Quick field_sums;
          Alcotest.test_case "what is no field addition stays three steps" `Quick field_sums_apart;
          Alcotest.test_case "the forms of function values" `Quick
            function_value_listing;
          Alcotest.test_case "a closure's shape and its loads" `Quick
            closure_operands;
          Alcotest.test_case "closure allocations" `Quick closure_allocations;
        ] );
      ( "listing",
        [
          Alcotest.test_case "a loop" `Quick loop_listing;
          Alcotest.test_case "a loop by tail call" `Quick loop_as_tail_call;
          Alcotest.test_case "a loop with its blocks in SSA order" `Quick loop_in_ssa_order;
          Alcotest.test_case "a loop inside its function" `Quick inner_loop_listing;
          Alcotest.test_case "a loop inside its function, its test above it" `Quick
            inner_loop_with_its_test_above;
          Alcotest.test_case "a branch on not" `Quick negated_branch_listing;
          Alcotest.test_case "a branch on >=" `Quick greater_or_equal_listing;
          Alcotest.test_case "constructors a jump knows" `Quick constructors_known;
          Alcotest.test_case "negations under the off switch" `Quick negations_unfolded;
          Alcotest.test_case "a test and its branch in one step" `Quick one_step_branches;
          Alcotest.test_case "the place of an added constant" `Quick added_constant_origin;
          Alcotest.test_case "the steps of a negated branch" `Quick negated_branch_counts;
          Alcotest.test_case "what switch folding leaves alone" `Quick folding_left_alone;
          Alcotest.test_case "a nested match" `Quick nested_match_listing;
          Alcotest.test_case "a nested match with its blocks in SSA order" `Quick
            nested_match_in_ssa_order;
          Alcotest.test_case "an endless loop" `Quick endless_loop;
          Alcotest.test_case "a nested match with its jump to a jump" `Quick
            nested_match_jumps_as_written;
          Alcotest.test_case "a call chain" `Quick call_chain;
          Alcotest.test_case "a value switch" `Quick value_switch;
          Alcotest.test_case "a search over five signed keys" `Quick
            five_signed_keys;
          Alcotest.test_case "a search over eight unsigned keys" `Quick
            eight_unsigned_keys;
          Alcotest.test_case "the steps of a search and a chain" `Quick
            search_counts;
          Alcotest.test_case "the steps of a search with no default" `Quick
            search_counts_no_default;
          Alcotest.test_case "a search's payload moves" `Quick
            search_payload_moves;
          Alcotest.test_case "a search over five wide keys" `Quick
            five_wide_keys;
          Alcotest.test_case "a flat constructor and its switch" `Quick
            flat_constructor_and_switch;
          Alcotest.test_case "a reference used up between a call and an object" `Quick
            reference_used_up_after_a_call;
          Alcotest.test_case "a switch on a null constructor" `Quick
            null_constructor_switch;
          Alcotest.test_case "conversions" `Quick conversions;
          Alcotest.test_case "toBits and fromBits" `Quick bit_patterns;
          Alcotest.test_case "floats" `Quick floats;
          Alcotest.test_case "the steps of a float's sign operations" `Quick
            sign_operation_steps;
          Alcotest.test_case "the steps of an integer negation" `Quick
            integer_negation_steps;
          Alcotest.test_case "calls through aliases bound inside a function" `Quick
            alias_calls;
          Alcotest.test_case "calls through aliases stay calls through a value with direct value calls off" `Quick
            alias_calls_kept;
          Alcotest.test_case "a named language fault" `Quick named_fault;
          Alcotest.test_case "window loads and byte reversals" `Quick bit_data;
          Alcotest.test_case "the constant section" `Quick constant_section_bytes;
          Alcotest.test_case "a boxed element of a constant object" `Quick
            boxed_element_accepted;
          Alcotest.test_case "the listing needs every origin" `Quick
            listing_needs_every_origin;
          Alcotest.test_case "root maps at their points" `Quick root_maps_at_points;
          Alcotest.test_case "Vector.fromList's instructions" `Quick
            vector_from_list_counts;
          Alcotest.test_case "Vector.tabulate's counts" `Quick
            vector_tabulate_counts;
          Alcotest.test_case "a top-level vector's read" `Quick
            top_level_vector_read_counts;
          Alcotest.test_case "a continuation at a collection point" `Quick
            continuation_at_collection_point;
          Alcotest.test_case "one reservation per straight-line group" `Quick
            one_reservation_per_group;
          Alcotest.test_case "a reservation split at an edge target" `Quick
            reservation_split_at_edge_target;
          Alcotest.test_case "reservation groups" `Quick reservation_groups;
          Alcotest.test_case "a reservation across a wait" `Quick reservation_across_a_wait;
        ] );
      ( "merging",
        [
          Alcotest.test_case "instances that move their elements" `Quick merges_moving_instances;
          Alcotest.test_case "three equal instances" `Quick three_equal_instances;
          Alcotest.test_case "a merged class keeps one allocation site" `Quick
            merged_class_keeps_one_site;
          Alcotest.test_case "equal callers of equal callees" `Quick
            equal_callers_of_equal_callees;
          Alcotest.test_case "recursive instances" `Quick recursive_instances;
          Alcotest.test_case "mutually recursive groups stay" `Quick mutual_groups_stay;
          Alcotest.test_case "the layout is in the key" `Quick layout_in_key;
          Alcotest.test_case "the root maps are in the key" `Quick root_maps_in_key;
          Alcotest.test_case "the attribution is in the key" `Quick attribution_in_key;
        ] );
      ( "refusal",
        [
          Alcotest.test_case "a branch out of reach" `Quick branch_out_of_reach;
          Alcotest.test_case "rules over places of their own" `Quick own_places_take_own_code;
          shared_code_is_bounded;
          Alcotest.test_case "sharing bit tests refuses no program" `Quick
            sharing_refuses_nothing;
          Alcotest.test_case "the first build's refusal is reported" `Quick
            first_refusal_is_reported;
          Alcotest.test_case "a build gives up no other choice" `Quick
            one_choice_given_up;
        ] );
      ( "generator",
        [
          generated "jump to entry" Ssa_build.Jump_to_entry;
          generated "tail call" Ssa_build.Tail_call;
          Alcotest.test_case "the generator reaches emission" `Quick
            generator_reaches;
        ] );
    ]
