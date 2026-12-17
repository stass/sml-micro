(* Tests of the SSA form (design 8, "SSA and slots"): Ssa_check on a
   hand-built program it accepts and on that program changed to break
   each invariant once, refused with that invariant; Ssa_build on small
   programs, one for each shape construction meets (a loop by self tail
   call with the switch on and off, a tail call of another function, a
   decision that continues, a constructor case reading its payload), with
   one listing worked out by hand; and, over the programs of the
   generator of M3.8 with the switch on and off, every program lowered,
   match-compiled and built is accepted by Ssa_check, the same each time,
   with exactly one instruction, tail call or self jump for each
   operation, conversion, call and constructor binding of the core
   program (no copy, no binding dropped or doubled). *)

let at line = { Span.start = { line; column = 1 }; stop = { line; column = 2 } }
let names = Core_name.supply ()
let datatypes = Core_type.supply ()
let u32 n = Core_ir.Constant (Integer { integer = U32; value = Exact.of_int n })

(* The hand-built program *)

let opt = Core_type.datatype datatypes "opt" (at 1)
let n = Core_name.var names "n" (Integer U32) (at 2)
let x = Core_name.var names "x" Bool (at 3)
let m = Core_name.var names "m" (Integer U32) (at 4)
let o = Core_name.var names "o" (Datatype opt) (at 5)
let v = Core_name.var names "v" (Integer U32) (at 6)
let f = Core_name.func names "f" (at 7)
let g = Core_name.func names "g" (at 8)

let block ?(parameters = []) ?(instructions = []) terminator : Ssa_ir.block =
  { parameters; instructions; terminator; span = at 9 }

let instruction defined computation : Ssa_ir.instruction =
  { defined; computation; span = at 10 }

let f_blocks =
  [
    block ~parameters:[ n ]
      ~instructions:
        [
          instruction [ x ]
            (Operation
               {
                 operation = Equality Equal_to;
                 at = Integer U32;
                 left = Var n;
                 right = u32 0;
               });
        ]
      (Switch
         {
           subject = Var x;
           cases =
             [
               Value_case { value = Bool true; target = 1 };
               Value_case { value = Bool false; target = 2 };
             ];
           default = None;
         });
    block (Return [ u32 1 ]);
    block
      ~instructions:
        [
          instruction [ m ]
            (Operation
               {
                 operation = Arithmetic Subtract;
                 at = Integer U32;
                 left = Var n;
                 right = u32 1;
               });
        ]
      (Jump { target = 0; arguments = [ Var m ] });
  ]

let g_blocks =
  [
    block ~parameters:[ o ]
      (Switch
         {
           subject = Var o;
           cases =
             [
               Constructor_case
                 { constructor = { datatype = opt; index = 0 }; fields = []; target = 1 };
               Constructor_case
                 { constructor = { datatype = opt; index = 1 }; fields = [ 0 ]; target = 2 };
             ];
           default = None;
         });
    block (Tail_call { callee = f; arguments = [ u32 0 ] });
    block ~parameters:[ v ] (Return [ Var v ]);
  ]

let base ?(f_blocks = f_blocks) ?(g_blocks = g_blocks) () : Ssa_ir.program =
  {
    datatypes =
      [
        {
          declared = opt;
          option = false;
          constructors =
            [
              { constructor_name = "None_"; payload_types = [] };
              { constructor_name = "Some_"; payload_types = [ Integer U32 ] };
            ];
        };
      ];
    functions =
      [
        { name = f; results = [ Integer U32 ]; blocks = f_blocks };
        { name = g; results = [ Integer U32 ]; blocks = g_blocks };
      ];
  }

let accepted () =
  match Ssa_check.check (base ()) with
  | Ok _ -> ()
  | Error failure ->
      Alcotest.failf "refused (%s: %s):\n%s"
        (Ssa_check.invariant_name failure.invariant)
        failure.what
        (Ssa_print.program (base ()))

let refused_by expected program () =
  match Ssa_check.check program with
  | Ok _ ->
      Alcotest.failf "accepted:\n%s" (Ssa_print.program program)
  | Error failure ->
      Alcotest.(check string)
        "invariant"
        (Ssa_check.invariant_name expected)
        (Ssa_check.invariant_name failure.invariant)

(* [replace index item list] is [list] with [item] at [index]. *)
let replace index item list = List.mapi (fun i old -> if i = index then item else old) list

let with_f_block index changed = base ~f_blocks:(replace index changed f_blocks) ()

let f_block index = List.nth f_blocks index

let forbidden =
  let sub_into defined =
    instruction [ defined ]
      (Operation
         { operation = Arithmetic Subtract; at = Integer U32; left = Var n; right = u32 1 })
  in
  [
    ( "a value defined twice",
      Ssa_check.One_definition,
      with_f_block 2 { (f_block 2) with instructions = [ sub_into n ] } );
    ( "a use its definition does not dominate",
      Dominance,
      with_f_block 1 (block (Return [ Var m ])) );
    ("a jump to no block", Declared, with_f_block 2 { (f_block 2) with terminator = Jump { target = 7; arguments = [ Var m ] } });
    ( "a fault as an instruction",
      Leaf_computation,
      with_f_block 1 (block ~instructions:[ instruction [] (Fault Bounds) ] (Return [ u32 1 ])) );
    ( "a jump passing too few arguments",
      Exact_edges,
      with_f_block 2 { (f_block 2) with terminator = Jump { target = 0; arguments = [] } } );
    ( "a constructor case reading no field into a parameter",
      Exact_edges,
      base
        ~g_blocks:
          (replace 0
             (block ~parameters:[ o ]
                (Switch
                   {
                     subject = Var o;
                     cases =
                       [
                         Constructor_case
                           { constructor = { datatype = opt; index = 0 }; fields = []; target = 1 };
                         Constructor_case
                           { constructor = { datatype = opt; index = 1 }; fields = []; target = 2 };
                       ];
                     default = None;
                   }))
             g_blocks)
        () );
    ("a return of two leaves", Exact_leaves, with_f_block 1 (block (Return [ u32 1; u32 1 ])));
    ( "a return of a leaf of another type",
      Operand_type,
      with_f_block 1 (block (Return [ Constant (Bool true) ])) );
    ( "an addition of booleans",
      Operation_type,
      with_f_block 0
        {
          (f_block 0) with
          instructions =
            [
              instruction [ x ]
                (Operation
                   {
                     operation = Arithmetic Add;
                     at = Bool;
                     left = Constant (Bool true);
                     right = Constant (Bool true);
                   });
            ];
        } );
    ( "a constant its type does not hold",
      Constant_range,
      with_f_block 1
        (block (Return [ Constant (Integer { integer = U32; value = Exact.of_int 0x1_0000_0000 }) ])) );
    ( "a switch naming a value twice",
      Total_switch,
      with_f_block 0
        {
          (f_block 0) with
          terminator =
            Switch
              {
                subject = Var x;
                cases =
                  [
                    Value_case { value = Bool true; target = 1 };
                    Value_case { value = Bool true; target = 2 };
                  ];
                default = None;
              };
        } );
    ( "a constant case on a datatype",
      Operand_type,
      base
        ~g_blocks:
          (replace 0
             (block ~parameters:[ o ]
                (Switch
                   {
                     subject = Var o;
                     cases =
                       [
                         Constructor_case
                           { constructor = { datatype = opt; index = 0 }; fields = []; target = 1 };
                         Value_case
                           {
                             value =
                               Constructed
                                 {
                                   constructor = { datatype = opt; index = 1 };
                                   payload = [ Integer { integer = U32; value = Exact.of_int 7 } ];
                                 };
                             target = 2;
                           };
                       ];
                     default = None;
                   }))
             (replace 2 (block (Return [ u32 7 ])) g_blocks))
        () );
    (* A diamond: block 2 defines m and both arms join in block 3, which
       uses it.  The defining arm is the first predecessor of block 3, so
       a dominator calculation that took the first predecessor alone would
       accept it. *)
    ( "a use after a join that one arm alone defines",
      Dominance,
      base
        ~f_blocks:
          [
            { (f_block 0) with
              terminator =
                Switch
                  {
                    subject = Var x;
                    cases =
                      [
                        Value_case { value = Bool true; target = 2 };
                        Value_case { value = Bool false; target = 1 };
                      ];
                    default = None;
                  };
            };
            block (Jump { target = 3; arguments = [] });
            { (f_block 2) with terminator = Jump { target = 3; arguments = [] } };
            block (Return [ Var m ]);
          ]
        () );
    ( "a block no edge reaches",
      Reachable,
      base ~f_blocks:(f_blocks @ [ block (Return [ u32 2 ]) ]) () );
  ]

(* The pipeline from source *)

let parse_exn text =
  match Parse.program text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed text =
  match Infer.program ~basis:[] text with
  | Error error -> Error (Type_error.describe error)
  | Ok closed -> (
      match Match_check.program closed.typed with
      | Ok () -> Ok closed
      | Error error -> Error (Match_check.describe error))

(* [compiled self closed] is the core program match compilation leaves of
   [closed], validated, and its SSA form, or the stage that refused. *)
let compiled self (closed : Infer.closed) =
  let outcome = Eval.program closed.typed in
  let names = Core_name.supply () in
  let ( let* ) = Result.bind in
  let* entry =
    Result.map_error Mono.describe_entry_error
      (Mono.entry closed { qualifiers = []; name = "main" })
  in
  let* mono =
    Result.map_error Mono.describe_error (Mono.program names closed.typed [ entry ])
  in
  let* lowered =
    Result.map_error Lower.describe_error (Lower.program names mono outcome.bindings)
  in
  let core_refused (failure : Core_check.failure) =
    "Core_check: " ^ Core_check.invariant_name failure.invariant ^ ": " ^ failure.what
  in
  let* checked = Result.map_error core_refused (Core_check.check lowered) in
  let* decided =
    Result.map_error Match_compile.describe_error
      (Match_compile.program names Heuristic ~limit:Match_compile.max_work
         checked)
  in
  let* decided = Result.map_error core_refused (Core_check.check decided) in
  let ssa = Ssa_build.program self decided in
  match Ssa_check.check ssa with
  | Ok _ -> Ok (Core_check.program decided, ssa)
  | Error failure ->
      Error
        (Printf.sprintf "Ssa_check refuses (%s: %s):\n%s"
           (Ssa_check.invariant_name failure.invariant)
           failure.what (Ssa_print.program ssa))

let compiled_exn ?(self = Ssa_build.Jump_to_entry) text =
  match typed (parse_exn text) with
  | Error message -> Alcotest.fail message
  | Ok closed -> (
      match compiled self closed with
      | Ok pair -> pair
      | Error message -> Alcotest.fail message)

let function_named (program : Ssa_ir.program) name =
  List.find
    (fun (func : Ssa_ir.func) ->
      String.starts_with ~prefix:(name ^ ".") (Core_name.func_text func.name))
    program.functions

let terminators (func : Ssa_ir.func) =
  List.map (fun (block : Ssa_ir.block) -> block.terminator) func.blocks

let loop_text =
  "fun sum (n : int, acc : int) = if n = 0 then acc else sum (n - 1, acc + n)\n\
   fun main () = sum (3, 0)\n"

let loop_listing () =
  let _, ssa = compiled_exn loop_text in
  Alcotest.(check string)
    "listing"
    (String.concat "\n"
       [
         "fun main.0 : (int)";
         "  block 0 ():";
         "    tailcall sum.1 (3:int, 0:int)";
         "fun sum.1 : (int)";
         "  block 0 (n.3 : int, acc.4 : int):";
         "    let t.5 : bool = eq@int n.3 0:int";
         "    switch t.5";
         "      | false => block 2";
         "      | true => block 1";
         "  block 1 ():";
         "    return (acc.4)";
         "  block 2 ():";
         "    let t.6 : int = sub@int n.3 1:int";
         "    let t.7 : int = add@int acc.4 n.3";
         "    jump 0 (t.6, t.7)";
       ]
    ^ "\n")
    (Ssa_print.program ssa)

let self_jump () =
  let _, ssa = compiled_exn loop_text in
  let sum = function_named ssa "sum" in
  let self_jumps, tail_calls =
    List.fold_left
      (fun (jumps, calls) (terminator : Ssa_ir.terminator) ->
        match terminator with
        | Jump { target = 0; _ } -> (jumps + 1, calls)
        | Tail_call _ -> (jumps, calls + 1)
        | Jump _ | Switch _ | Return _ | Fault _ -> (jumps, calls))
      (0, 0) (terminators sum)
  in
  Alcotest.(check (pair int int)) "self jumps, tail calls" (1, 0) (self_jumps, tail_calls);
  let main = function_named ssa "main" in
  Alcotest.(check bool)
    "main tail-calls sum" true
    (List.exists
       (fun (terminator : Ssa_ir.terminator) ->
         match terminator with
         | Tail_call _ -> true
         | Jump _ | Switch _ | Return _ | Fault _ -> false)
       (terminators main))

let self_tail_call_off () =
  let _, ssa = compiled_exn ~self:Tail_call loop_text in
  let sum = function_named ssa "sum" in
  Alcotest.(check bool)
    "no jump to the entry" false
    (List.exists
       (fun (terminator : Ssa_ir.terminator) ->
         match terminator with
         | Jump { target = 0; _ } -> true
         | Jump _ | Switch _ | Return _ | Tail_call _ | Fault _ -> false)
       (terminators sum));
  Alcotest.(check bool)
    "a tail call of itself" true
    (List.exists
       (fun (terminator : Ssa_ir.terminator) ->
         match terminator with
         | Tail_call { callee; _ } -> Core_name.same_func callee sum.name
         | Jump _ | Switch _ | Return _ | Fault _ -> false)
       (terminators sum))

(* A decision that is not the last binding continues in a block of one
   parameter, which both join bodies jump to; the function returns from
   it. *)
let continuation () =
  let _, ssa =
    compiled_exn "fun f (n : int) = (if n = 0 then 1 else 2) + n\nfun main () = f 4\n"
  in
  let f = function_named ssa "f" in
  let jumps_to label =
    List.length
      (List.filter
         (fun (terminator : Ssa_ir.terminator) ->
           match terminator with
           | Jump { target; _ } -> target = label
           | Switch _ | Return _ | Tail_call _ | Fault _ -> false)
         (terminators f))
  in
  let continuations =
    List.filteri
      (fun label (block : Ssa_ir.block) ->
        List.length block.parameters = 1 && label > 0 && jumps_to label = 2)
      f.blocks
  in
  Alcotest.(check int) "continuation blocks" 1 (List.length continuations);
  Alcotest.(check int) "blocks" 4 (List.length f.blocks)

(* A constructor case reads only the payload leaf its rule binds, into
   its target's parameter; the nullary case goes straight to its join
   point's block. *)
let payload_case () =
  let _, ssa =
    compiled_exn
      "datatype t = A of int * int | B\n\
       fun g (x : t) = case x of A (k, _) => k | B => 0\n\
       fun main () = g B\n"
  in
  let g = function_named ssa "g" in
  match (List.hd g.blocks).terminator with
  | Switch { cases; default = None; _ } ->
      let fields (case : Ssa_ir.case) =
        match case with
        | Constructor_case { fields; _ } -> Some fields
        | Value_case _ -> None
      in
      Alcotest.(check (list (option (list int))))
        "fields read" [ Some [ 0 ]; Some [] ] (List.map fields cases);
      Alcotest.(check int) "blocks" 3 (List.length g.blocks)
  | Switch _ | Jump _ | Return _ | Tail_call _ | Fault _ ->
      Alcotest.failf "not a switch on t:\n%s" (Ssa_print.program ssa)

(* The generator *)

(* [leaf_bindings block] counts the operation, conversion, call and
   constructor bindings of a core block and the blocks inside it, and
   whether it holds a fault, after which nothing is built. *)
let rec leaf_bindings (block : Core_ir.block) =
  List.fold_left
    (fun (count, fault) (binding : Core_ir.binding) ->
      match binding.computation with
      | Operation _ | Integer_operation _ | Convert _ | Call _ | Construct _ ->
          (count + 1, fault)
      | Fault _ -> (count, true)
      | Decide { joins; _ } ->
          List.fold_left
            (fun (count, fault) (join : Core_ir.join) ->
              let inner, inner_fault = leaf_bindings join.join_body in
              (count + inner, fault || inner_fault))
            (count, fault) joins
      | Match _ -> (count, fault))
    (0, false) block.bindings

(* [built func] counts the instructions, tail calls and self jumps. *)
let built (func : Ssa_ir.func) =
  List.fold_left
    (fun count (block : Ssa_ir.block) ->
      count
      + List.length block.instructions
      +
      match block.terminator with
      | Tail_call _ | Jump { target = 0; _ } -> 1
      | Jump _ | Switch _ | Return _ | Fault _ -> 0)
    0 func.blocks

let functions_built = ref 0

let builds_and_counts self (generated : Program_gen.t) =
  match typed generated.program with
  | Error message -> QCheck2.Test.fail_report message
  | Ok closed when Option.is_some (Eval.program closed.typed).stopped -> true
  | Ok closed -> (
      match (compiled self closed, compiled self closed) with
      | Error message, _
        when String.starts_with ~prefix:"Ssa_check" message
             || String.starts_with ~prefix:"Core_check" message ->
          QCheck2.Test.fail_report message
      | Error _, _ ->
          (* a refusal before SSA, which the tests of lowering cover *)
          true
      | Ok _, Error message -> QCheck2.Test.fail_report message
      | Ok (core, ssa), Ok (_, again) ->
          if Ssa_print.program ssa <> Ssa_print.program again then
            QCheck2.Test.fail_report "two builds differ"
          else
            List.for_all2
              (fun (core : Core_ir.func) (func : Ssa_ir.func) ->
                incr functions_built;
                let expected, fault = leaf_bindings core.body in
                let found = built func in
                if (fault && found <= expected) || found = expected then true
                else
                  QCheck2.Test.fail_reportf
                    "%s: %d instructions, tail calls and self jumps for %d \
                     bindings:\n\
                     %s"
                    (Core_name.func_text core.name)
                    found expected (Ssa_print.program ssa))
              core.functions ssa.functions)

let generated name self =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 45 |])
    (QCheck2.Test.make ~name ~count:2_000
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       Program_gen.program (builds_and_counts self))

let generator_reaches () =
  Alcotest.(check bool)
    "functions built from the generator's programs" true
    (!functions_built > 1_000)

let () =
  Alcotest.run "ssa"
    [
      ( "check",
        Alcotest.test_case "the hand-built program" `Quick accepted
        :: List.map
             (fun (name, invariant, program) ->
               Alcotest.test_case name `Quick (refused_by invariant program))
             forbidden );
      ( "build",
        [
          Alcotest.test_case "listing of a loop" `Quick loop_listing;
          Alcotest.test_case "a self tail call is a jump" `Quick self_jump;
          Alcotest.test_case "the off switch keeps the tail call" `Quick
            self_tail_call_off;
          Alcotest.test_case "a decision that continues" `Quick continuation;
          Alcotest.test_case "a case reads its payload" `Quick payload_case;
        ] );
      ( "generator",
        [
          generated "jump to entry" Ssa_build.Jump_to_entry;
          generated "tail call" Ssa_build.Tail_call;
          Alcotest.test_case "the generator reaches construction" `Quick
            generator_reaches;
        ] );
    ]
