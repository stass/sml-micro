(* Tests of the SSA form: Ssa_check on a
   hand-built program it accepts and on that program changed to break
   each invariant once, refused with that invariant; Ssa_build on small
   programs, one for each shape construction meets (a loop by self tail
   call with the switch on and off, a tail call of another function, a
   decision that continues, a constructor case reading its payload), with
   one listing worked out by hand; and, over the programs of the
   generator (Program_gen) with the switch on and off, every program lowered,
   match-compiled and built is accepted by Ssa_check, the same each time,
   with exactly one instruction, tail call or self jump for each
   operation, conversion, call and constructor binding of the core
   program (no copy, no binding dropped or doubled) and no trivial block
   parameter (no value with a second name). *)

(* The leaf computation of an instruction these tests build or read; none
   of them meets a region's entry or exit. *)
let leaf_of (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute computation -> computation
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      Alcotest.fail "an instruction that is no leaf computation of the core program"

let at line =
  { Span.file = Source_text.path "test.sml";
    start = { line; column = 1 };
    stop = { line; column = 2 } }
let names, authority = Core_name.program_names ()

(* The SSA form of a program that makes no scoped call. *)
let built_exn self names checked =
  match Ssa_build.program self names checked with
  | Ok ssa -> ssa
  | Error { operation; _ } -> invalid_arg (Device_kind.spelled operation ^ " has no SSA form")
let datatypes = Core_type.supply ()
let u32 n = Core_ir.Constant (Integer { integer = U32; value = Exact.of_int n })
let i32 n = Core_ir.Constant (Integer { integer = I32; value = Exact.of_int n })

(* The place of a construct at [span], in no copy. *)
let placed =
  let supply, (_ : Core_name.authority) = Core_name.program_names () in
  fun span ->
    Place.v span ~written_in:(Core_name.func supply "written" span) ~entered_at:None

(* A branch comparing 1 with [right] by [operation], to block 1 or [fails]. *)
let branch operation right fails : Ssa_ir.terminator =
  Compare_branch
    {
      comparison = { operation; at = Integer U32; left = u32 1; right; place = placed (at 11) };
      holds = 1;
      fails;
    }

(* The hand-built program *)

let opt = Core_type.datatype datatypes "opt" (at 1) ~enumeration:false
let n = Core_name.var names "n" (Integer U32) (at 2)
let x = Core_name.var names "x" Bool (at 3)
let m = Core_name.var names "m" (Integer U32) (at 4)
let o = Core_name.var names "o" (Datatype opt) (at 5)

(* The marks of a function of one parameter leaf and one result leaf. *)
let one_to_one = Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
let v = Core_name.var names "v" (Integer U32) (at 6)
let f = Core_name.func names "f" (at 7)
let g = Core_name.func names "g" (at 8)

let block ?(parameters = []) ?(instructions = []) terminator : Ssa_ir.block =
  { parameters; instructions; terminator; place = placed (at 9) }

let instruction defined computation : Ssa_ir.instruction =
  { defined; operation = Compute computation; place = placed (at 10) }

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

(* Constant objects: a table of u32, and a table of tables whose element
   references the first. *)
let u32_table : Core_type.leaf = Vector [ Integer U32 ]

let table_object : Core_ir.constant_object =
  {
    object_id = 0;
    object_type = u32_table;
    contents =
      Elements [ [ Integer { integer = U32; value = Exact.of_int 1 } ] ];
    span = at 40;
  }

let reference object_id object_type : Core_ir.constant = Object { object_id; object_type }

let rows_object element : Core_ir.constant_object =
  {
    object_id = 1;
    object_type = Vector [ u32_table ];
    contents = Elements [ [ element ] ];
    span = at 41;
  }

let i32_table : Core_type.leaf = Vector [ Integer I32 ]

let base ?(f_blocks = f_blocks) ?(g_blocks = g_blocks)
    ?(objects = [ table_object; rows_object (reference 0 u32_table) ]) () : Ssa_ir.program =
  {
    objects;
    flat_refs = [];
    datatypes =
      [
        {
          declared = opt;
          exemption = Not_exempt;
          constructors =
            [
              { constructor_name = "None_"; payload_types = [] };
              { constructor_name = "Some_"; payload_types = [ Integer U32 ] };
            ];
        };
      ];
    functions =
      [
        {
          name = f;
          role = Direct;
          results = [ Integer U32 ];
          marks = one_to_one;
          region = None;
          blocks = f_blocks;
        };
        {
          name = g;
          role = Direct;
          results = [ Integer U32 ];
          marks = one_to_one;
          region = None;
          blocks = g_blocks;
        };
      ];
  }

let accepted () =
  match Ssa_check.check Ssa_check.no_captures (base ()) with
  | Ok _ -> ()
  | Error failure ->
      Alcotest.failf "refused (%s: %s):\n%s"
        (Ssa_check.invariant_name failure.invariant)
        failure.what
        (Ssa_print.program (base ()))

let refused_by ~captures expected program () =
  match Ssa_check.check captures program with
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

(* The leaves of a view that a build defines. *)
let owner = Core_name.var names "o" Owner (at 12)
let offset = Core_name.var names "p" (Integer I32) (at 12)
let length = Core_name.var names "l" (Integer I32) (at 12)

(* The program with a build into the heap before [f]'s first instruction. *)
let with_build ?(defined = [ owner; offset; length ]) ?length string fields =
  let length =
    match length with
    | Some length -> length
    | None ->
        let bits (field : Core_ir.build_field) =
          match field with Integer_bits { width; value = _ } -> width | Copied _ | Zeros _ -> 0
        in
        i32 (List.fold_left (fun sum field -> sum + bits field) 0 fields)
  in
  let build =
    Core_ir.build authority ~place:(Made { placement = Core_ir.heap authority; string }) ~length ~fields
  in
  with_f_block 0
    { (f_block 0) with instructions = instruction defined build :: (f_block 0).instructions }

let u32_field width : Core_ir.build_field = Integer_bits { value = u32 1; width }

let u64_field : Core_ir.build_field =
  Integer_bits { value = Constant (Integer { integer = U64; value = Exact.zero }); width = 64 }

let whole_builds =
  [
    ("a build of whole bytes", with_build Bytes_view [ u32_field 1; u32_field 7; u64_field ]);
    ("a build of bits", with_build Bits_view [ u32_field 13 ]);
    ("a build of no field", with_build Bytes_view []);
    ("a build of zeros", with_build ~length:(i32 80) Bytes_view [ Zeros (i32 80) ]);
    ("a build at the limit", with_build Bytes_view (List.init 32_767 (fun _ -> u64_field)));
  ]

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
    ("a build of bytes of 12 bits", Whole_build, with_build Bytes_view [ u32_field 12 ]);
    ("a build field of no bits", Whole_build, with_build Bytes_view [ u32_field 8; u32_field 0 ]);
    ("a build field wider than its value", Whole_build, with_build Bytes_view [ u32_field 40 ]);
    ( "a build longer than its fields",
      Whole_build,
      with_build ~length:(i32 16) Bytes_view [ u32_field 8 ] );
    ("a build of a length of type u32", Whole_build, with_build ~length:(u32 8) Bytes_view [ Zeros (i32 8) ]);
    ( "a build field of a character",
      Whole_build,
      with_build Bytes_view
        [ Integer_bits
            { value = Constant (Char (Option.get (Source_text.of_ordinal 97))); width = 8 } ] );
    ("a build of a u32 of zeros", Whole_build, with_build ~length:(i32 8) Bytes_view [ Zeros (u32 8) ]);
    ( "a build that copies a view of no owner",
      Whole_build,
      with_build ~length:(i32 8) Bytes_view
        [ Copied { owner = i32 0; offset = i32 0; length = i32 8 } ] );
    ( "a build above the limit",
      Whole_build,
      with_build Bytes_view (List.init 32_768 (fun _ -> u64_field)) );
    ( "a build that defines no length",
      Exact_leaves,
      with_build ~defined:[ owner; offset ] Bytes_view [ u32_field 8 ] );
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
    ( "a branch on an addition",
      Operand_type,
      with_f_block 0 { (f_block 0) with terminator = branch (Arithmetic Add) (u32 1) 2 } );
    ( "a branch on a comparison of two types",
      Operand_type,
      with_f_block 0
        {
          (f_block 0) with
          terminator = branch (Equality Equal_to) (Constant (Bool true)) 2;
        } );
    ( "a branch to a block with a parameter",
      Exact_edges,
      with_f_block 1 (block (branch (Equality Equal_to) (u32 1) 0)) );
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
    ( "a reference to a constant object declared after it",
      Declared,
      base
        ~objects:[ { (rows_object (reference 1 u32_table)) with object_id = 0 }; { table_object with object_id = 1 } ]
        () );
    ( "a reference to a constant object at another type",
      Operand_type,
      base ~objects:[ table_object; rows_object (reference 0 i32_table) ] () );
    ( "a block no edge reaches",
      Reachable,
      base ~f_blocks:(f_blocks @ [ block (Return [ u32 2 ]) ]) () );
  ]

(* Regions: f's return arm opens a region r, places a ref in it and
   leaves it, which Ssa_check accepts, as it accepts the ref placed outside
   any block in a function whose region parameter is r.  Each forbidden
   sample breaks the region stack one way. *)
let region = Core_name.region authority names (Block "r") (at 11)
let inner = Core_name.region authority names (Block "s") (at 15)
let cell = Core_name.var names "cell" (Ref [ Integer U32 ]) (at 12)
let kept = Core_name.var names "kept" (Ref [ Integer U32 ]) (at 16)
let given = Core_name.var names "given" (Ref [ Integer U32 ]) (at 18)
let count = Core_name.var names "count" (Integer U32) (at 19)
let total = Core_name.var names "total" (Integer U32) (at 20)
let held = Core_name.var names "held" (Integer U32) (at 17)

(* A region block of [region], as lowering makes one: an SSA region
   instruction or exit is made only from one. *)
let opened region : Core_ir.region_block =
  match
    Core_ir.region_block authority ~region ~limit:(Stated (Exact.of_int 64))
      ~body:{ bindings = []; result = [] }
  with
  | Region_block opened -> opened
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
  | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
  | Decide _ | Scoped_call _ ->
      Alcotest.fail "a region block maker made another operation"

let enter_region region : Ssa_ir.instruction =
  { defined = []; operation = Enter_region (Ssa_region.enter (opened region)); place = placed (at 13) }

(* [leave_instruction region defined]: the leave of [region], defining
   [defined] from its block's parameters. *)
let leave_instruction region defined : Ssa_ir.instruction =
  { defined; operation = Leave_region (Ssa_region.leave (opened region)); place = placed (at 14) }

(* [exit_to region target arguments]: an exit of [region]'s block to
   [target], passing [arguments]. *)
let exit_to region target arguments : Ssa_ir.terminator =
  Exit (Ssa_region.exit (opened region) ~target arguments)

(* A step of a region sample's straight-line code: an instruction, or
   the leave of [region], which ends the block before it with an exit
   passing [gives] to a new block, whose parameters take them and whose
   leave defines [defined] from them. *)
type step =
  | Run of Ssa_ir.instruction
  | Leave of { region : Core_name.region; gives : Core_ir.operand list; defined : Core_name.var list }

let leaving region ~gives defined = Leave { region; gives; defined }
let leave_region region = leaving region ~gives:[] []

(* [chain ~parameters ~next steps terminator]: the blocks [steps] then
   [terminator] make, the first taking [parameters] and each leave
   starting a new one, labeled from [next] on. *)
let chain ~parameters ~next steps terminator =
  let rec blocks next parameters instructions steps =
    match steps with
    | [] -> [ block ~parameters ~instructions:(List.rev instructions) terminator ]
    | Run instruction :: rest -> blocks next parameters (instruction :: instructions) rest
    | Leave { region; gives; defined } :: rest ->
        let given =
          List.map
            (fun var ->
              Core_name.var names (Core_name.var_name var) (Core_name.var_type var) (at 21))
            defined
        in
        block ~parameters ~instructions:(List.rev instructions)
          (exit_to region next gives)
        :: blocks (next + 1) given [ leave_instruction region defined ] rest
  in
  blocks next parameters [] steps

(* [in_f_block steps terminator]: f's return arm runs [steps], then
   [terminator]. *)
let in_f_block steps terminator =
  match chain ~parameters:[] ~next:(List.length f_blocks) steps terminator with
  | first :: rest -> base ~f_blocks:(replace 1 first f_blocks @ rest) ()
  | [] -> Alcotest.fail "a chain of no block"

let returning steps = in_f_block steps (Return [ u32 1 ])

let enter = Run (enter_region region)
let leave = leave_region region
let placed_in region =
  instruction [ cell ] (Core_ir.new_ref authority
    ~placement:(Core_ir.in_region authority region) ~contents:[ u32 1 ])
let placed_ref = placed_in region
let read_cell = instruction [ held ] (Read_ref { ref = Var cell; leaf = 0 })
let heap_ref =
  instruction [ cell ]
    (Core_ir.new_ref authority ~placement:(Core_ir.heap authority) ~contents:[ u32 1 ])

(* [call callee region]: a call of [callee] passing [region] and 0. *)
let call callee region =
  instruction [ held ]
    (Core_ir.call authority ~callee ~region ~arguments:[ u32 0 ] ~contract:None)

let region_accepted program () =
  match Ssa_check.check Ssa_check.no_captures program with
  | Ok _ -> ()
  | Error failure ->
      Alcotest.failf "refused (%s: %s):\n%s"
        (Ssa_check.invariant_name failure.invariant)
        failure.what (Ssa_print.program program)

(* [taking_region names program]: [program] with each function in [names]
   taking the region r. *)
let taking_region taking (program : Ssa_ir.program) =
  { program with
    functions =
      List.map
        (fun (func : Ssa_ir.func) ->
          if List.exists (Core_name.same_func func.name) taking then
            { func with region = Some region }
          else func)
        program.functions }

(* f's return arm opens r, places [cell] on the heap and goes to a new
   block 3 by [edge] (an exit by default), passing [passed]; block 3 takes it as
   [given], leaves r, defining [defined] (by default [kept]), then runs
   [after]. *)
let exit_block ?(edge = exit_to region 3) ?(defined = [ kept ]) ~passed after =
  base
    ~f_blocks:
      (replace 1
         (block ~instructions:[ enter_region region; heap_ref ] (edge [ passed ]))
         f_blocks
      @ [
          block ~parameters:[ given ]
            ~instructions:(leave_instruction region defined :: after)
            (Return [ u32 1 ]);
        ])
    ()

let read_kept = instruction [ held ] (Read_ref { ref = Var kept; leaf = 0 })

(* f's arms 1 and 2 each open a region, [first] and [second], and exit to
   a new block 3, which leaves [first]. *)
let joined first second =
  base
    ~f_blocks:
      (replace 1
         (block ~instructions:[ enter_region first ] (exit_to first 3 []))
         (replace 2
            (block ~instructions:[ enter_region second ] (exit_to second 3 []))
            f_blocks)
      @ [ block ~instructions:[ leave_instruction first [] ] (Return [ u32 1 ]) ])
    ()

let in_g_block steps =
  let second = List.nth g_blocks 1 in
  match
    chain ~parameters:second.parameters ~next:(List.length g_blocks) steps
      second.terminator
  with
  | first :: rest -> base ~g_blocks:(replace 1 first g_blocks @ rest) ()
  | [] -> Alcotest.fail "a chain of no block"

let region_programs =
  [
    ( "a balanced region block",
      returning [ enter; Run placed_ref; leave ] );
    ( "a placement outside a block in a function taking a region",
      taking_region [ f; g ] (returning [ Run placed_ref ]) );
    ( "nested region blocks, each placement in the innermost",
      returning
        [
          enter;
          Run (enter_region inner);
          Run (placed_in inner);
          leave_region inner;
          leave;
        ] );
    ( "a scalar read in a region used after its leave",
      in_f_block [ enter; Run placed_ref; Run read_cell; leave ] (Return [ Var held ]) );
    ( "a heap reference an exit gives, used after the leave",
      exit_block ~passed:(Var cell) [ read_kept ] );
    ( "nested exits giving a reference and a constant",
      in_f_block
        [
          enter;
          Run (enter_region inner);
          Run heap_ref;
          leaving inner ~gives:[ Var cell; u32 2 ] [ given; count ];
          leaving region ~gives:[ Var given; Var count ] [ kept; total ];
          Run read_kept;
        ]
        (Return [ Var total ]) );
    ( "a tail call passing the function's region",
      taking_region [ f; g ] (base ()) );
    ( "a call passing the innermost region",
      in_g_block
        [ Run (enter_region inner); Run (call f (Some inner)); leave_region inner ]
      |> taking_region [ f; g ] );
  ]

let region_forbidden =
  [
    ( "a join reached inside a region and outside it",
      Ssa_check.Region_stack,
      with_f_block 2
        { (f_block 2) with instructions = enter_region region :: (f_block 2).instructions } );
    ( "a join reached inside two regions at the same depth",
      Region_stack,
      joined region inner );
    ( "a return inside a region",
      Region_stack,
      returning [ enter; Run placed_ref ] );
    ( "a tail call inside a region",
      Region_stack,
      base
        ~g_blocks:
          (replace 1
             { (List.nth g_blocks 1) with instructions = [ enter_region region ] }
             g_blocks)
        () );
    ( "a region's leave with none open",
      Region_stack,
      returning [ leave ] );
    ( "a leave of the function's region parameter",
      Region_stack,
      taking_region [ f; g ] (returning [ leave ]) );
    ( "a leave of a region that is not the innermost",
      Region_stack,
      returning [ enter; Run (enter_region inner); leave; leave_region inner ] );
    ( "a region entered twice",
      Region_stack,
      returning [ enter; leave; enter; leave ] );
    ( "one region entered on each of two edges into a join",
      Region_stack,
      joined region region );
    ( "an entry of the function's region parameter",
      Region_stack,
      taking_region [ f; g ] (returning [ enter; leave ]) );
    ( "a placement outside a block in a function taking no region",
      Region_stack,
      returning [ Run placed_ref ] );
    ( "a placement in a region already left",
      Region_stack,
      returning [ Run (enter_region inner); enter; leave; Run placed_ref; leave_region inner ] );
    ( "a placement in an outer region",
      Region_stack,
      returning [ enter; Run (enter_region inner); Run placed_ref; leave_region inner; leave ] );
    ( "a reference used after its region's leave",
      Region_stack,
      exit_block ~passed:(Var cell)
        [ instruction [ held ] (Read_ref { ref = Var cell; leaf = 0 }) ] );
    ( "a reference the exit's block takes, used after the exit",
      Region_stack,
      exit_block ~passed:(Var cell)
        [ instruction [ held ] (Read_ref { ref = Var given; leaf = 0 }) ] );
    ( "a leave defining more values than its block's parameters",
      Exact_leaves,
      exit_block ~passed:(Var cell) ~defined:[ kept; total ] [ read_kept ] );
    ( "an exit passing a leaf at another type than its target takes",
      Exact_edges,
      exit_block ~passed:(u32 1) [ read_kept ] );
    ( "a jump into a block that leaves a region",
      Exits,
      exit_block
        ~edge:(fun arguments -> Jump { target = 3; arguments })
        ~passed:(Var cell) [ read_kept ] );
    ( "an exit into a block that leaves no region",
      Exits,
      base
        ~f_blocks:
          (replace 1
             (block ~instructions:[ enter_region region ] (exit_to region 3 []))
             f_blocks
          @ [
              block (exit_to region 4 []);
              block ~instructions:[ leave_instruction region [] ] (Return [ u32 1 ]);
            ])
        () );
    ( "a leave that is not its block's first instruction",
      Exits,
      with_f_block 1
        (block
           ~instructions:[ enter_region region; leave_instruction region [] ]
           (Return [ u32 1 ])) );
    ( "a call passing no region to a callee that takes one",
      Region_stack,
      in_g_block [ Run (call f None) ] |> taking_region [ f; g ] );
    ( "a call passing a region to a callee that takes none",
      Region_stack,
      in_g_block [ Run (call f (Some region)) ] |> taking_region [ g ] );
    ( "a call passing a region that is not the innermost",
      Region_stack,
      in_g_block
        [ Run (enter_region inner); Run (call f (Some region)); leave_region inner ]
      |> taking_region [ f; g ] );
    ( "a tail call of a callee taking a region from a function taking none",
      Region_stack,
      taking_region [ f ] (base ()) );
  ]

(* Builds whose parts a loop copies *)

let heap = Core_ir.heap authority

let reserve placement =
  Run (instruction [] (Core_ir.reserve authority ~placement ~length:(i32 16)))

let seal ?(defined = [ owner; offset; length ]) placement =
  Run (instruction defined (Core_ir.seal authority ~placement))

(* A copy of the value [seal] defined. *)
let copy =
  Run
    (instruction []
       (Core_ir.copy_view authority ~owner:(Var owner) ~offset:(Var offset)
          ~length:(Var length)))

(* A write of [width] bits of a u32. *)
let put ?(value = u32 7) width = Run (instruction [] (Core_ir.put authority ~value ~width))

(* The leaves of a second value. *)
let second_view () =
  List.map
    (fun var -> Core_name.var names (Core_name.var_name var ^ "2") (Core_name.var_type var) (at 28))
    [ owner; offset; length ]

(* A build of [bits] bits in one instruction, which reserves and seals too. *)
let whole_build bits fields =
  Run
    (instruction (second_view ())
       (Core_ir.build authority ~place:(Made { placement = heap; string = Bytes_view }) ~length:(i32 bits) ~fields))

(* A value of no copy, then a build open around [steps]. *)
let around ?(sealed = heap) steps =
  returning
    ([ reserve heap; seal heap; reserve heap ]
    @ steps
    @ [ seal ~defined:(second_view ()) sealed ])

(* f with its return arm a loop of copies: block 1 makes a value and opens a
   build, block 3 [turn]s and goes round or on, and block 4 ends as [last]
   says. *)
let loop_of_copies ?(turn = [ copy ]) last =
  let steps_of steps =
    List.map
      (function Run instruction -> instruction | Leave _ -> Alcotest.fail "a leave in a loop")
      steps
  in
  base
    ~f_blocks:
      (replace 1
         (block
            ~instructions:(steps_of [ reserve heap; seal heap; reserve heap ])
            (Jump { target = 3; arguments = [] }))
         f_blocks
      @ [
          block ~instructions:(steps_of turn)
            (Compare_branch
               {
                 comparison =
                   {
                     operation = Equality Equal_to;
                     at = Integer U32;
                     left = u32 1;
                     right = u32 2;
                     place = placed (at 11);
                   };
                 holds = 3;
                 fails = 4;
               });
          block ~instructions:(steps_of last) (Return [ u32 1 ]);
        ])
    ()

let build_programs =
  [
    ("a build of one copy", around [ copy ]);
    ("a build of a copy and a write", around [ copy; put 8 ]);
    ("a loop of copies", loop_of_copies [ seal ~defined:(second_view ()) heap ]);
    ( "a build in a region",
      let placement = Core_ir.in_region authority region in
      returning [ enter; reserve placement; seal placement; leave ] );
  ]

let build_forbidden =
  let refused name program = (name, Ssa_check.Open_build, program) in
  [
    refused "an allocation while a build is open" (around [ Run heap_ref ]);
    refused "a call while a build is open" (around [ Run (call g None) ]);
    refused "a second reserve while a build is open" (around [ reserve heap ]);
    refused "a whole build of integers while a build is open"
      (around [ whole_build 32 [ u32_field 32 ] ]);
    refused "a whole build of a copied view and zeros while a build is open"
      (around
         [
           whole_build 24
             [ Copied { owner = Var owner; offset = Var offset; length = Var length };
               Zeros (i32 8) ];
         ]);
    refused "a region opened while a build is open" (around [ enter; leave ]);
    refused "an operation that can fault while a build is open"
      (around
         [
           Run
             (instruction [ held ]
                (Operation
                   { operation = Arithmetic Add; at = Integer U32; left = u32 1; right = u32 2 }));
         ]);
    refused "a seal at another placement than its reserve"
      (returning
         [
           enter; reserve heap; seal (Core_ir.in_region authority region); leave;
         ]);
    refused "a seal in another region than its reserve"
      (returning
         [
           enter;
           Run (enter_region inner);
           reserve (Core_ir.in_region authority inner);
           seal (Core_ir.in_region authority region);
           leave_region inner;
           leave;
         ]);
    refused "a copy where no build is open" (returning [ reserve heap; seal heap; copy ]);
    refused "a write where no build is open" (returning [ reserve heap; seal heap; put 8 ]);
    ("a write wider than its value", Whole_build, around [ put 40 ]);
    ( "a write of seven bits of a character",
      Whole_build,
      around [ put ~value:(Constant (Char (Option.get (Source_text.of_ordinal 97)))) 7 ] );
    refused "a seal where no build is open" (returning [ seal heap ]);
    refused "a return while a build is open" (returning [ reserve heap ]);
    refused "a fault while a build is open" (in_f_block [ reserve heap ] (Fault Bounds));
    refused "a tail call while a build is open"
      (in_f_block [ reserve heap ] (Tail_call { callee = f; arguments = [ u32 1 ] }));
    refused "a loop whose turn seals its build"
      (loop_of_copies ~turn:[ copy; seal ~defined:(second_view ()) heap ] []);
    refused "an allocation in a loop of copies"
      (loop_of_copies ~turn:[ Run heap_ref; copy ] [ seal ~defined:(second_view ()) heap ]);
  ]

(* The pipeline from source *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let typed ?(basis = []) text =
  match Infer.program ~basis text with
  | Error error -> Error (Type_error.describe error)
  | Ok closed -> (
      match Match_check.closed closed with
      | Ok checked -> Ok checked
      | Error errors ->
          Error
            (String.concat "\n" (List.map Match_check.describe errors)))

(* [verdicts checked] is how each function of [checked] is built, in
   order (One_continuation). *)
let verdicts checked =
  let continuations = One_continuation.derive checked in
  List.map
    (fun (func : Core_ir.func) ->
      match One_continuation.verdict continuations func.name with
      | Own -> "own"
      | In_place -> "in place"
      | Unreached -> "unreached")
    (Core_check.program checked).functions

(* [built_and_folded self closed] is the core program match compilation
   leaves of [closed], validated, the captures of the program the locality
   verdict accepted before it, its SSA form, and that form with its
   switches folded, each accepted by Ssa_check, or the stage that refused;
   [compiled self closed] leaves out the folded form.  The
   verdict of One_continuation on each function is the same before match
   compilation and after it, as the compiler requires of every lowering pass. *)
let built_and_folded ?(program_names = Core_name.program_names ()) self
    (closed : Match_check.checked) =
  let names, authority = program_names in
  let ( let* ) = Result.bind in
  let* written =
    Result.map_error Eval.describe_stop (Write_back.program closed)
  in
  let* mono =
    Result.map_error Mono.describe_error
      (Mono.program names written [ { qualifiers = []; name = "main" } ])
  in
  let* lowered =
    Result.map_error Lower.describe_error (Lower.program authority
          (Combinator_expansion.of_checked closed)
          mono)
  in
  let core_refused (failure : Core_check.failure) =
    "Core_check: " ^ Core_check.invariant_name failure.invariant ^ ": " ^ failure.what
  in
  let* checked = Result.map_error core_refused (Core_check.check lowered) in
  let locality_refused (_facts, findings) =
    "Locality_check: "
    ^ String.concat "; " (List.map Locality_check.text findings)
  in
  let* accepted =
    Result.map_error locality_refused
      (Locality_check.verdict (Mono.layout mono) checked)
  in
  let verdict = Ssa_check.captures accepted in
  let* () =
    Result.map_error Call_limits.describe_error
      (Call_limits.check (Mono.layout mono) checked)
  in
  let* checked =
    Result.map_error core_refused
      (Core_check.check (Known_closures.direct_calls All checked))
  in
  let* decided =
    Result.map_error Match_compile.describe_error
      (Match_compile.program names Heuristic Shared
         ~limit:Match_compile.max_work
         checked)
  in
  let* decided = Result.map_error core_refused (Core_check.check decided) in
  let* () =
    if List.equal String.equal (verdicts checked) (verdicts decided) then Ok ()
    else Error "One_continuation: match compilation changed a verdict"
  in
  let ssa = built_exn self names decided in
  (* [refused stage failure] names the program [stage] gave Ssa_check: the
     SSA form, or the folding of that form, which is listed. *)
  let refused stage (failure : Ssa_check.failure) =
    Error
      (Printf.sprintf "Ssa_check refuses %s (%s: %s):\n%s" stage
         (Ssa_check.invariant_name failure.invariant)
         failure.what (Ssa_print.program ssa))
  in
  match Ssa_check.check verdict ssa with
  | Error failure -> refused "the SSA form" failure
  | Ok checked -> (
      match Switch_folding.program Fold checked with
      | Ok folded -> Ok (Core_check.program decided, verdict, ssa, Ssa_check.program folded)
      | Error failure -> refused "the folding of the SSA form" failure)

let compiled self closed =
  Result.map (fun (core, _, ssa, _folded) -> (core, ssa)) (built_and_folded self closed)

(* [held_exn text]: the supply [text]'s names were made from, the captures
   the verdict on [text] read, and the validated SSA form of [text]. *)
let held_exn ?basis text =
  let ((names, _) as program_names) = Core_name.program_names () in
  match Result.bind (typed ?basis (parse_exn text)) (built_and_folded ~program_names Jump_to_entry) with
  | Ok (_, verdict, ssa, _) -> (names, verdict, ssa)
  | Error message -> Alcotest.fail message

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
   fun main () = sum (3, 0) + sum (4, 0)\n"

let loop_listing () =
  let _, ssa = compiled_exn loop_text in
  Alcotest.(check string)
    "listing"
    (String.concat "\n"
       [
         "fun main.0 : (int)";
         "  block 0 ():";
         "    let t.2 : int = call sum.1 (3:int, 0:int)";
         "    let t.3 : int = call sum.1 (4:int, 0:int)";
         "    let t.4 : int = add@int t.2 t.3";
         "    return (t.4)";
         "fun sum.1 : (int)";
         "  block 0 (n.5 : int, acc.6 : int):";
         "    let t.7 : bool = eq@int n.5 0:int";
         "    switch t.7";
         "      | false => block 2";
         "      | true => block 1";
         "  block 1 ():";
         "    return (acc.6)";
         "  block 2 ():";
         "    let t.8 : int = sub@int n.5 1:int";
         "    let t.9 : int = add@int acc.6 n.5";
         "    jump 0 (t.8, t.9)";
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
        | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ -> (jumps, calls + 1)
        | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _
        | Fault _ -> (jumps, calls))
      (0, 0) (terminators sum)
  in
  Alcotest.(check (pair int int)) "self jumps, tail calls" (1, 0) (self_jumps, tail_calls);
  let main = function_named ssa "main" in
  Alcotest.(check int)
    "main's calls of sum" 2
    (List.length
       (List.concat_map
          (fun (block : Ssa_ir.block) ->
            List.filter
              (fun (instruction : Ssa_ir.instruction) ->
                match (leaf_of instruction) with
                | Call { callee; _ } -> Core_name.same_func callee sum.name
                | Fn _ | Call_value _ | Call_with_environment _ ->
                    invalid_arg "Test_ssa: a function value is not compiled yet"
                | Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
                | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
                | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
                    false)
              block.instructions)
          main.blocks))

let self_tail_call_off () =
  let _, ssa = compiled_exn ~self:Tail_call loop_text in
  let sum = function_named ssa "sum" in
  Alcotest.(check bool)
    "no jump to the entry" false
    (List.exists
       (fun (terminator : Ssa_ir.terminator) ->
         match terminator with
         | Jump { target = 0; _ } -> true
         | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
         | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> false)
       (terminators sum));
  Alcotest.(check bool)
    "a tail call of itself" true
    (List.exists
       (fun (terminator : Ssa_ir.terminator) ->
         match terminator with
         | Tail_call { callee; _ } -> Core_name.same_func callee sum.name
         | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _
         | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> false)
       (terminators sum))

(* A decision that is not the last binding continues in a block of one
   parameter, which both join bodies jump to; the function returns from
   it. *)
let continuation () =
  let _, ssa =
    compiled_exn "fun f (n : int) = (if n = 0 then 1 else 2) + n\nfun main () = f 3 + f 4\n"
  in
  let f = function_named ssa "f" in
  let jumps_to label =
    List.length
      (List.filter
         (fun (terminator : Ssa_ir.terminator) ->
           match terminator with
           | Jump { target; _ } -> target = label
           | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
           | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> false)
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

(* Guards that always fault: the guard's code never gives its result, so
   neither its pass nor its fail tree, nor a join point reached only past
   it, gets a block, and every block built is reachable. [blocks] counts
   f's blocks as construction makes them: a guard that faults directly is
   f's one block; one whose nested decision faults on every branch adds
   that decision's two join points; in a join body, f has its switch on k,
   the default's block that passes k to j, the join bodies 5 and the
   guard's, and the continuation that adds 1, which only the first join
   body reaches. *)
let faulting_guards () =
  let blocks text =
    let program = parse_exn (text ^ "fun main () = f 3 + f 4\n") in
    match Ssa_pipeline.typed ~basis:true program with
    | Error message -> Alcotest.fail message
    | Ok closed -> (
        match Ssa_pipeline.compiled ~switches:Keep_switches Ssa_build.Jump_to_entry closed with
        | Error message -> Alcotest.fail message
        | Ok (_, _, checked) ->
            List.length (function_named (Ssa_check.program checked) "f").blocks)
  in
  Alcotest.(check int) "a guard that faults" 1
    (blocks "fun f (k : int) = case k of _ if General.unreachable () => 1 | _ => 2\n");
  Alcotest.(check int) "a guard whose every branch faults" 3
    (blocks
       "fun f (k : int) =\n\
       \  case k of\n\
       \    n if (case n of 0 => General.unreachable () | _ => General.unreachable ()) => 1\n\
       \  | _ => 2\n");
  Alcotest.(check int) "a guard in a join body" 5
    (blocks
       "fun f (k : int) =\n\
       \  (case k of\n\
       \     0 => 5\n\
       \   | j => (case j of i if General.unreachable () => i | i => i + 1)) + 1\n")

(* A constructor case reads only the payload leaf its rule binds, into
   its target's parameter; the nullary case goes straight to its join
   point's block. *)
let payload_case () =
  let _, ssa =
    compiled_exn
      "datatype t = A of int * int | B\n\
       fun g (x : t) = case x of A (k, _) => k | B => 0\n\
       fun main () = g B + g B\n"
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
  | Switch _ | Jump _ | Exit _ | Compare_branch _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      Alcotest.failf "not a switch on t:\n%s" (Ssa_print.program ssa)

(* While loops, built as blocks of the function they stand in *)

(* [jumps func] is every jump of [func], as its target and arguments. *)
let jumps (func : Ssa_ir.func) =
  List.filter_map
    (fun (terminator : Ssa_ir.terminator) ->
      match terminator with
      | Jump { target; arguments } -> Some (target, arguments)
      | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> None)
    (terminators func)

(* [loop_entries func] are the labels other than the entry that a jump
   from a block at or after them reaches: a loop's back edge, since
   construction reserves a loop's entry before its body's blocks, but also
   a jump to a decision's continuation, reserved when the first join body
   reaches it; the programs given it here have no such continuation. *)
let loop_entries (func : Ssa_ir.func) =
  List.sort_uniq Int.compare
    (List.concat
       (List.mapi
          (fun label (block : Ssa_ir.block) ->
            match block.terminator with
            | Jump { target; _ } when target > 0 && target <= label -> [ target ]
            | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
            | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> [])
          func.blocks))

(* [parameters_after_entry func] are the parameters of [func]'s blocks
   other than its entry, block by block. *)
let parameters_after_entry (func : Ssa_ir.func) =
  List.concat
    (List.mapi
       (fun label (block : Ssa_ir.block) -> if label = 0 then [] else block.parameters)
       func.blocks)

(* [calls func] counts the call instructions and tail calls of [func]. *)
let calls (func : Ssa_ir.func) =
  List.fold_left
    (fun count (block : Ssa_ir.block) ->
      let instructions =
        List.length
          (List.filter
             (fun (instruction : Ssa_ir.instruction) ->
               match (leaf_of instruction) with
               | Call _ -> true
               | Fn _ | Call_value _ | Call_with_environment _ ->
                   invalid_arg "Test_ssa: a function value is not compiled yet"
               | Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
               | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
               | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
                   false)
             block.instructions)
      in
      count + instructions
      +
      match block.terminator with
      | Tail_call _ -> 1
      | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> 0)
    0 func.blocks

let function_names (program : Ssa_ir.program) =
  List.map
    (fun (func : Ssa_ir.func) ->
      List.hd (String.split_on_char '.' (Core_name.func_text func.name)))
    program.functions

(* The counting test of contification: a [while] over 13 words of
   variables, more than the 12 argument words of a call, is no function
   of its own and makes no call; its entry is a block of [f] that takes
   no parameter, since the loop passes its variables back unchanged and
   so uses [f]'s own, and one jump enters it.  Two builds give one
   listing. *)
let while_words_text =
  "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) =\n\
  \  let val h = 7 in\n\
  \  (while a + b + c + d + e + g < 0 andalso h < 0 do (); 0) end\n\
   fun main () = f (1, 2, 3, 4, 5, 6) + f (6, 5, 4, 3, 2, 1)\n"

let while_in_place () =
  let _, ssa = compiled_exn while_words_text in
  let _, again = compiled_exn while_words_text in
  Alcotest.(check string)
    "two builds" (Ssa_print.program ssa) (Ssa_print.program again);
  Alcotest.(check (list string))
    "functions" [ "main"; "f" ] (function_names ssa);
  let f = function_named ssa "f" in
  Alcotest.(check int) "calls in f" 0 (calls f);
  match loop_entries f with
  | [ entry ] ->
      Alcotest.(check int)
        "loop parameters" 0
        (List.length (List.nth f.blocks entry).parameters);
      Alcotest.(check int)
        "jumps into the loop" 2
        (List.length (List.filter (fun (target, _) -> target = entry) (jumps f)))
  | entries ->
      Alcotest.failf "%d loop entries:\n%s" (List.length entries)
        (Ssa_print.program ssa)

(* The self-tail-call switch leaves a [while] alone: under [Tail_call]
   the loop is still blocks of [f], with no call. *)
let while_under_switch () =
  let _, ssa = compiled_exn ~self:Tail_call while_words_text in
  Alcotest.(check (list string))
    "functions" [ "main"; "f" ] (function_names ssa);
  Alcotest.(check int) "calls in f" 0 (calls (function_named ssa "f"))

(* A chain against label order: a loop whose back edge passes the
   parameter of a join point after its entry, a join point passed only
   the loop's own parameter.  The loop's entry (1) is checked first and is
   passed [q] and [r], two operands; only once [r] is removed as [p] is
   the entry passed [q] and itself, so it is removed too, and no block
   but the caller's entry takes a parameter.  Built by hand because
   lowering's [while] passes its own parameters back. *)
let chain_against_label_order () =
  let loop = Core_name.func names "while" (at 50) in
  let caller = Core_name.func names "caller" (at 51) in
  let var name line = Core_name.var names name (Integer U32) (at line) in
  let p = var "p" 50 and q = var "q" 51 and r = var "r" 52 in
  let s = var "s" 53 and t = var "t" 54 and u = var "u" 55 in
  let binding defined computation line : Core_ir.binding =
    { defined = [ defined ]; computation; span = at line }
  in
  let call argument : Core_ir.computation =
    Core_ir.call authority
      ~callee:loop ~region:None ~arguments:[ Var argument ] ~contract:None
  in
  let func name parameter binding result : Core_ir.func =
    Core_ir.func authority ~region:None
      ~name
      ~parameters:[ parameter ]
      ~captured:[]
      ~results:[ Integer U32 ]
      ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
      ~annotations:[]
      ~body:({ bindings = [ binding ]; result = [ Var result ] })
  in
  let join : Core_ir.join =
    {
      join_parameters = [ r ];
      join_body = { bindings = [ binding s (call r) 53 ]; result = [ Var s ] };
    }
  in
  let decide : Core_ir.computation =
    Decide { joins = [ join ]; tree = Jump { join = 0; arguments = [ Var p ] } }
  in
  let program : Core_ir.program =
    {
      datatypes = [];
      functions =
        [
          func caller q (binding u (call q) 51) u;
          func loop p (binding t decide 54) t;
        ];
      entries = [ caller ];
      objects = [];
    }
  in
  match Core_check.check program with
  | Error failure -> Alcotest.fail failure.what
  | Ok checked -> (
      let ssa = built_exn Jump_to_entry names checked in
      match (Ssa_check.check Ssa_check.no_captures ssa, ssa.functions) with
      | Error failure, _ -> Alcotest.fail failure.what
      | Ok _, [ func ] ->
          Alcotest.(check (list int))
            "parameters of the blocks" [ 1; 0; 0 ]
            (List.map
               (fun (block : Ssa_ir.block) -> List.length block.parameters)
               func.blocks)
      | Ok _, functions ->
          Alcotest.failf "%d functions:\n%s" (List.length functions)
            (Ssa_print.program ssa))

(* A [while] inside a [while]: both are blocks of [f], each with its own
   back edge.  The inner loop's variables are passed the outer loop's,
   which are passed [f]'s, so the chain resolves to [f]'s and neither
   entry takes a parameter; the one parameter left is the [andalso]'s
   join, passed a comparison or [false]. *)
let nested_while () =
  let _, ssa =
    compiled_exn
      "fun f (x : int, b : bool) =\n\
      \  (while b do (while b andalso x < 0 do (); ()); x)\n\
       fun main () = f (1, false) + f (2, true)\n"
  in
  Alcotest.(check (list string))
    "functions" [ "main"; "f" ] (function_names ssa);
  let f = function_named ssa "f" in
  Alcotest.(check int) "calls in f" 0 (calls f);
  let entries = loop_entries f in
  Alcotest.(check int) "loop entries" 2 (List.length entries);
  Alcotest.(check (list int))
    "parameters of the loop entries" [ 0; 0 ]
    (List.map
       (fun entry -> List.length (List.nth f.blocks entry).parameters)
       entries);
  Alcotest.(check (list string))
    "parameters after the entry" [ "bool" ]
    (List.map
       (fun var -> Core_type.text (Core_name.var_type var))
       (parameters_after_entry f))

(* Match compilation passes the join point of [n] the operand [n] is bound
   to, [x], so [n] is [x] and no block but the entry takes a parameter. *)
let match_join () =
  let _, ssa =
    compiled_exn
      "fun f (x : int) = case x of 0 => 1 | n => n * x\nfun main () = f 2 + f 3\n"
  in
  let f = function_named ssa "f" in
  Alcotest.(check int)
    "parameters after the entry" 0
    (List.length (parameters_after_entry f))

(* The steps of a decision's tree: each window is loaded in one block that
   dominates every reader of its fields, the guard, the block of the rule
   and the test of the next, so the step's value is an operand there and
   no block but the entry takes a parameter; what the clauses share is
   loaded once. *)
let tree_steps () =
  let _, _, ssa =
    held_exn ~basis:(Basis.declarations ())
      "val frame = Bytes.buildHeap <<1:u8, 2:u8>>\n\
       fun f (b : bytes, k : u8) =\n\
      \  case b of <<x:u8, y:u8, _:bytes>> if x > k => y | <<_:u8, 2:u8, _:bytes>> => k | _ => 0\n\
       fun main () = U8.toInt (f (frame, 1)) + U8.toInt (f (frame, 0))\n"
  in
  let f = function_named ssa "f" in
  Alcotest.(check int)
    "parameters after the entry" 0
    (List.length (parameters_after_entry f));
  let loads =
    List.concat_map
      (fun (block : Ssa_ir.block) ->
        List.filter
          (fun (instruction : Ssa_ir.instruction) ->
            match leaf_of instruction with
            | Load_window _ -> true
            | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
            | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
            | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
            | Read_element _ | Write_element _ | Length _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
            | Decide _ | Region_block _ | Scoped_call _ ->
                false)
          block.instructions)
      f.blocks
  in
  Alcotest.(check int) "window loads" 1 (List.length loads)

(* A join point passed two different values keeps its parameter: the
   continuation of the [if] receives [n] from one branch and [m] from the
   other. *)
let changing_parameter () =
  let _, ssa =
    compiled_exn
      "fun f (n : int, m : int) = (if n = 0 then n else m) + n\n\
       fun main () = f (1, 2) + f (3, 4)\n"
  in
  let f = function_named ssa "f" in
  Alcotest.(check int)
    "parameters after the entry" 1
    (List.length (parameters_after_entry f))

(* A constant that reaches a loop unchanged becomes an operand of its uses
   there: the loop's entry (1) takes no parameter for [k], and the
   comparison reads 3 itself. *)
let constant_into_loop () =
  let _, ssa =
    compiled_exn
      "fun f (b : bool) = let val k = 3 in (while b andalso k < 0 do (); k) end\n\
       fun main () = f false + f true\n"
  in
  Alcotest.(check string)
    "listing"
    (String.concat "\n"
       [
         "fun main.0 : (int)";
         "  block 0 ():";
         "    let t.2 : int = call f.1 (false)";
         "    let t.3 : int = call f.1 (true)";
         "    let t.4 : int = add@int t.2 t.3";
         "    return (t.4)";
         "fun f.1 : (int)";
         "  block 0 (b.5 : bool):";
         "    jump 1 ()";
         "  block 1 ():";
         "    switch b.5";
         "      | false => block 3";
         "      | true => block 2";
         "  block 2 ():";
         "    let t.9 : bool = lt@int 3:int 0:int";
         "    jump 4 (t.9)";
         "  block 3 ():";
         "    jump 4 (false)";
         "  block 4 (t.10 : bool):";
         "    switch t.10";
         "      | false => block 6";
         "      | true => block 5";
         "  block 5 ():";
         "    jump 1 ()";
         "  block 6 ():";
         "    jump 7 ()";
         "  block 7 ():";
         "    return (3:int)";
       ]
    ^ "\n")
    (Ssa_print.program ssa)

(* A [while] that is not the last of its block leaves the loop by a jump
   to a continuation block (7), where the rest of [f] follows; the loop
   is entered once (1), its entry takes no parameter, since the loop
   passes x and b back unchanged, and it reads f's own. *)
let while_continues () =
  let _, ssa =
    compiled_exn
      "fun f (x : int, b : bool) = (while b andalso x < 0 do (); x)\n\
       fun main () = f (1, false) + f (2, true)\n"
  in
  Alcotest.(check string)
    "listing"
    (String.concat "\n"
       [
         "fun main.0 : (int)";
         "  block 0 ():";
         "    let t.2 : int = call f.1 (1:int, false)";
         "    let t.3 : int = call f.1 (2:int, true)";
         "    let t.4 : int = add@int t.2 t.3";
         "    return (t.4)";
         "fun f.1 : (int)";
         "  block 0 (x.5 : int, b.6 : bool):";
         "    jump 1 ()";
         "  block 1 ():";
         "    switch b.6";
         "      | false => block 3";
         "      | true => block 2";
         "  block 2 ():";
         "    let t.10 : bool = lt@int x.5 0:int";
         "    jump 4 (t.10)";
         "  block 3 ():";
         "    jump 4 (false)";
         "  block 4 (t.11 : bool):";
         "    switch t.11";
         "      | false => block 6";
         "      | true => block 5";
         "  block 5 ():";
         "    jump 1 ()";
         "  block 6 ():";
         "    jump 7 ()";
         "  block 7 ():";
         "    return (x.5)";
       ]
    ^ "\n")
    (Ssa_print.program ssa)

(* A [while] in tail position returns from [f] where the loop ends (6). *)
let while_in_tail () =
  let _, ssa =
    compiled_exn
      "fun f (x : int, b : bool) = while b andalso x < 0 do ()\n\
       fun main () = (f (1, false); f (2, true))\n"
  in
  Alcotest.(check string)
    "listing"
    (String.concat "\n"
       [
         "fun main.0 : ()";
         "  block 0 ():";
         "    let () = call f.1 (1:int, false)";
         "    tailcall f.1 (2:int, true)";
         "fun f.1 : ()";
         "  block 0 (x.2 : int, b.3 : bool):";
         "    jump 1 ()";
         "  block 1 ():";
         "    switch b.3";
         "      | false => block 3";
         "      | true => block 2";
         "  block 2 ():";
         "    let t.7 : bool = lt@int x.2 0:int";
         "    jump 4 (t.7)";
         "  block 3 ():";
         "    jump 4 (false)";
         "  block 4 (t.8 : bool):";
         "    switch t.8";
         "      | false => block 6";
         "      | true => block 5";
         "  block 5 ():";
         "    jump 1 ()";
         "  block 6 ():";
         "    return ()";
       ]
    ^ "\n")
    (Ssa_print.program ssa)

(* One continuation: each with the seeded
   fault that shows it ran, recorded in tracker while_contification. *)

(* [refused_text text] is the refusal of [text] before SSA, or a failure
   when it is accepted. *)
let refused_text text =
  match typed (parse_exn text) with
  | Error message -> Alcotest.fail message
  | Ok closed -> (
      match compiled Jump_to_entry closed with
      | Ok (_, ssa) -> Alcotest.failf "accepted:\n%s" (Ssa_print.program ssa)
      | Error message -> message)

(* [instruction_calls func] counts the call instructions of [func]. *)
let instruction_calls (func : Ssa_ir.func) =
  List.length
    (List.concat_map
       (fun (block : Ssa_ir.block) ->
         List.filter
           (fun (instruction : Ssa_ir.instruction) ->
             match (leaf_of instruction) with
             | Call _ -> true
             | Fn _ | Call_value _ | Call_with_environment _ ->
                 invalid_arg "Test_ssa: a function value is not compiled yet"
             | Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
             | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _
             | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
                 false)
           block.instructions)
       func.blocks)

(* A nested [fun loop] of n iterations over 16 argument words, its own and
   the seven variables of [f] it uses, is accepted and makes no CALL or
   TAILCALL: the counting test of contification.  [f] is called from two
   places that continue differently, so it stays a function. *)
let helper_text call =
  "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) =\n\
  \  let val h : i64 = 7\n\
  \      fun loop (n : i64) =\n\
  \        if n = 0 then a + b + c + d + e + g + h else loop (n - 1)\n\
  \  in " ^ call ^ " end\n\
   fun main () = f (1, 2, 3, 4, 5, 6) + f (6, 5, 4, 3, 2, 1)\n"

let nested_loop_in_place () =
  let _, ssa = compiled_exn (helper_text "loop 10") in
  Alcotest.(check (list string)) "functions" [ "main"; "f" ] (function_names ssa);
  Alcotest.(check int) "calls in f" 0 (calls (function_named ssa "f"))

(* The same helper called from two places that continue differently is
   refused at its declaration with its count and variables. *)
let two_continuations_refused () =
  Alcotest.(check string)
    "refusal"
    "loop uses a (2 words), b (2 words), c (2 words), d (2 words), e (2 \
     words), g (2 words) and 1 more of enclosing functions, which with its \
     own 2 words are 16 argument words, more than the 12 a call passes; use \
     fewer of them, group them in a datatype, call loop from one place, or \
     write loop as a val-bound fn, which holds them in a closure"
    (refused_text (helper_text "loop 10 + loop 20"))

(* Two local functions that tail-call one another, entered at one place,
   make no call; a recursion that is not a tail recursion keeps its CALL. *)
let mutual_tail_calls () =
  let _, ssa =
    compiled_exn
      "fun f (k : int) =\n\
      \  let fun ev (n : int) = if n = 0 then true else od (n - 1)\n\
      \      and od (n : int) = if n = 0 then false else ev (n - 1)\n\
      \  in ev k end\n\
       fun fact (n : int) = if n = 0 then 1 else n * fact (n - 1)\n\
       fun main () = (f 3, f 4, fact 5)\n"
  in
  Alcotest.(check (list string))
    "functions" [ "main"; "f"; "fact" ] (function_names ssa);
  Alcotest.(check int) "calls in f" 0 (calls (function_named ssa "f"));
  Alcotest.(check int)
    "the CALL of fact" 1
    (instruction_calls (function_named ssa "fact"))

(* With [g] over the limits and reached only by [f]'s tail call, and [f]
   called from two places, every call of [g] returns to [f]'s return: [g]
   is built in [f] and the program is accepted. *)
let dominated_by_a_function () =
  let _, ssa =
    compiled_exn
      "fun f 0 = 0\n\
      \  | f n = g (n, 1, 2, 3, 4, 5, 6)\n\
       and g (n : int, a : i64, b : i64, c : i64, d : i64, e : i64, h : i64) =\n\
      \  f (n - 1)\n\
       fun main () = f 3 + f 4\n"
  in
  Alcotest.(check (list string)) "functions" [ "main"; "f" ] (function_names ssa);
  Alcotest.(check int) "calls in f" 0 (calls (function_named ssa "f"))

(* [f], built in [main], keeps its call of [g] as a call that returns into
   it, though [f] returns to [main]'s return: [g x + 1] needs [g]'s result
   back.  The evaluator gives 5. *)
let other_call_in_place_text =
  "fun g (x : int) = x * 2\n\
   fun main () = let fun f (x : int) = g x + 1 in f (g 1) end\n"

let other_call_in_place () =
  let _, ssa = compiled_exn other_call_in_place_text in
  Alcotest.(check (list string)) "functions" [ "g"; "main" ]
    (List.sort String.compare (function_names ssa));
  let main = function_named ssa "main" in
  Alcotest.(check int) "calls of g" 2 (instruction_calls main);
  Alcotest.(check int) "no tail call" 2 (calls main)

(* A recursive helper over 12 words whose self tail calls stand in the
   rules of a [case] and an [if] is accepted and built with no call: tail
   position passes into a match's rules. *)
let tail_through_case_and_if () =
  let _, ssa =
    compiled_exn
      "fun f (a : i64, b : i64, c : i64, d : i64, e : i64, g : i64) =\n\
      \  let fun go (n : int) =\n\
      \        case n of\n\
      \          0 => a + b + c + d + e + g\n\
      \        | _ => if n < 5 then go (n - 1) else go (n - 2)\n\
      \  in go 9 end\n\
       fun main () = f (1, 2, 3, 4, 5, 6) + f (6, 5, 4, 3, 2, 1)\n"
  in
  Alcotest.(check int) "calls in f" 0 (calls (function_named ssa "f"))

(* The generator *)

(* [leaf_bindings block] counts the operation, conversion, call and
   constructor bindings of a core block and the blocks inside it, and
   whether it holds a fault, after which nothing is built. *)
let rec leaf_bindings (block : Core_ir.block) =
  List.fold_left
    (fun (count, fault) (binding : Core_ir.binding) ->
      match binding.computation with
      | Operation _ | Integer_operation _ | Convert _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ->
          (count + 1, fault)
      | Fault _ -> (count, true)
      | Decide _ | Region_block _ | Scoped_call _ ->
          List.fold_left
            (fun (count, fault) (_, inner) ->
              let inner, inner_fault = leaf_bindings inner in
              (count + inner, fault || inner_fault))
            (count, fault) (Core_tree.sub_blocks binding.computation)
      | Fn _ | Call_value _ | Call_with_environment _ ->
          invalid_arg "Test_ssa: a function value is not compiled yet"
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
      | Exit _ | Jump _ | Switch _ | Compare_branch _ | Return _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> 0)
    0 func.blocks

(* [case_targets func] are the labels a constructor case of [func] jumps
   to, whose parameters are payload reads. *)
let case_targets (func : Ssa_ir.func) =
  List.concat_map
    (fun (block : Ssa_ir.block) ->
      match block.terminator with
      | Switch { cases; _ } ->
          List.filter_map
            (fun (case : Ssa_ir.case) ->
              match case with
              | Constructor_case { target; _ } -> Some target
              | Value_case _ -> None)
            cases
      | Compare_branch _ | Exit _ | Jump _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          [])
    func.blocks

(* The jumps of [func], passing nothing, to a block that runs nothing and
   that no other edge enters: each should be that block's terminator. *)
let idle_jumps (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let targets =
    List.concat_map
      (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator)
      func.blocks
  in
  let alone target = List.compare_length_with (List.filter (Int.equal target) targets) 1 = 0 in
  List.filter_map
    (fun (block : Ssa_ir.block) ->
      match block.terminator with
      | Jump { target; arguments = [] }
        when target <> 0 && alone target && List.is_empty blocks.(target).instructions ->
          Some (Printf.sprintf "to block %d of %s" target (Core_name.func_text func.name))
      | Jump _ | Switch _ | Compare_branch _ | Exit _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          None)
    func.blocks

(* [trivial_parameters names func] are the parameters of [func], other
   than the entry's and a constructor case target's, whose incoming
   arguments other than themselves are one operand, by its printed
   text. *)
let trivial_parameters names (func : Ssa_ir.func) =
  let targets = case_targets func in
  let incoming label index =
    List.filter_map
      (fun (target, arguments) ->
        if target = label then List.nth_opt arguments index else None)
      (jumps func)
  in
  let trivial label index parameter =
    let others =
      List.filter_map
        (fun (operand : Core_ir.operand) ->
          match operand with
          | Var var when Core_name.same_var var parameter -> None
          | Var _ | Constant _ -> Some (Core_print.operand names operand))
        (incoming label index)
    in
    List.length (List.sort_uniq String.compare others) = 1
  in
  List.concat
    (List.mapi
       (fun label (block : Ssa_ir.block) ->
         if label = 0 || List.mem label targets then []
         else
           List.filteri (fun index parameter -> trivial label index parameter)
             block.parameters)
       func.blocks)

(* [calls_in_place verdict block] counts the calls in a core block, and
   the blocks inside it, of a function with one continuation, each of
   which construction builds as a jump. *)
let rec calls_in_place verdict (block : Core_ir.block) =
  List.fold_left
    (fun count (binding : Core_ir.binding) ->
      match binding.computation with
      | Call { callee; _ } -> (
          match verdict callee with
          | One_continuation.In_place -> count + 1
          | Own | Unreached -> count)
      | Decide _ | Region_block _ | Scoped_call _ ->
          List.fold_left
            (fun count (_, inner) -> count + calls_in_place verdict inner)
            count (Core_tree.sub_blocks binding.computation)
      | Fn _ | Call_value _ | Call_with_environment _ ->
          invalid_arg "Test_ssa: a function value is not compiled yet"
      | Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fault _
      | Match _ ->
          count)
    0 block.bindings

(* [expected_instructions core] is the instructions, tail calls and self
   jumps construction makes of [core]: a leaf binding each, in every
   function that runs, less the calls built as jumps into a function
   with one continuation; and whether a fault may have cut that short. *)
let expected_instructions (core : Core_ir.program) =
  match Core_check.check core with
  | Error failure -> Alcotest.fail failure.what
  | Ok checked ->
      let continuations = One_continuation.derive checked in
      let verdict = One_continuation.verdict continuations in
      List.fold_left
        (fun (count, fault) (func : Core_ir.func) ->
          match verdict func.name with
          | Unreached -> (count, fault)
          | Own | In_place ->
              let bindings, faults = leaf_bindings func.body in
              (count + bindings - calls_in_place verdict func.body, fault || faults))
        (0, false) core.functions

let functions_built = ref 0

let builds_and_counts self (generated : Program_gen.t) =
  match typed generated.program with
  | Error message -> QCheck2.Test.fail_report message
  | Ok closed
    when Option.is_some
           (Eval.program (Match_check.closed_program closed).typed).stopped ->
      true
  | Ok closed -> (
      match (built_and_folded self closed, built_and_folded self closed) with
      | Error message, _
        when String.starts_with ~prefix:"Ssa_check" message
             || String.starts_with ~prefix:"Core_check" message
             || String.starts_with ~prefix:"One_continuation" message ->
          QCheck2.Test.fail_report message
      | Error _, _ ->
          (* a refusal before SSA, which the tests of lowering cover *)
          true
      | Ok _, Error message -> QCheck2.Test.fail_report message
      | Ok (core, _, ssa, folded), Ok (_, _, again, _) -> (
          let names = Core_print.names ssa.datatypes in
          let trivial =
            List.concat_map
              (fun (func : Ssa_ir.func) ->
                incr functions_built;
                trivial_parameters names func)
              ssa.functions
            @ List.concat_map (trivial_parameters names) folded.functions
          in
          let expected, fault = expected_instructions core in
          let found =
            List.fold_left (fun sum func -> sum + built func) 0 ssa.functions
          in
          match trivial with
          | _ when Ssa_print.program ssa <> Ssa_print.program again ->
              QCheck2.Test.fail_report "two builds differ"
          | _ :: _ ->
              QCheck2.Test.fail_reportf "trivial parameters %s:\n%s\nfolded:\n%s"
                (String.concat ", " (List.map Core_name.var_text trivial))
                (Ssa_print.program ssa) (Ssa_print.program folded)
          | [] when List.concat_map idle_jumps folded.functions <> [] ->
              QCheck2.Test.fail_reportf "jumps to blocks that run nothing: %s\n%s"
                (String.concat ", " (List.concat_map idle_jumps folded.functions))
                (Ssa_print.program folded)
          | [] ->
              if (fault && found <= expected) || found = expected then true
              else
                QCheck2.Test.fail_reportf
                  "%d instructions, tail calls and self jumps for %d \
                   bindings:\n\
                   %s"
                  found expected (Ssa_print.program ssa)))

let generated name self =
  QCheck_alcotest.to_alcotest
    ~rand:(Random.State.make [| 45 |])
    (QCheck2.Test.make ~name ~count:2_000
       ~print:(fun (generated : Program_gen.t) -> Pretty.program generated.program)
       (Program_gen.generate ~floats:true ~objects:false) (builds_and_counts self))

let generator_reaches () =
  Alcotest.(check bool)
    "functions built from the generator's programs" true
    (!functions_built > 1_000)

(* Function values *)

let all_instructions (program : Ssa_ir.program) =
  List.concat_map
    (fun (func : Ssa_ir.func) ->
      List.concat_map (fun (block : Ssa_ir.block) -> block.instructions) func.blocks)
    program.functions

let all_terminators (program : Ssa_ir.program) =
  List.concat_map
    (fun (func : Ssa_ir.func) ->
      List.map (fun (block : Ssa_ir.block) -> block.terminator) func.blocks)
    program.functions

(* The forms of function values a program's SSA form holds, each counted:
   closure allocations, calls through a value, direct calls with an
   environment, the two tail calls of closure code, and closure code. *)
type form = Allocation | Value_call | Environment_call | Value_tail | Environment_tail

let instruction_form (i : Ssa_ir.instruction) =
  match (leaf_of i) with
  | Fn _ -> Some Allocation
  | Call_value _ -> Some Value_call
  | Call_with_environment _ -> Some Environment_call
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Construct _
  | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      None

let terminator_form (t : Ssa_ir.terminator) =
  match t with
  | Tail_call_value _ -> Some Value_tail
  | Tail_call_with_environment _ -> Some Environment_tail
  | Exit _ | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
  | Fault _ -> None

let function_value_counts program =
  let forms =
    List.filter_map instruction_form (all_instructions program)
    @ List.filter_map terminator_form (all_terminators program)
  in
  let count form = List.length (List.filter (( = ) form) forms) in
  List.map count [ Allocation; Value_call; Environment_call; Value_tail; Environment_tail ]
  @ [
      List.length
        (List.filter
           (fun (func : Ssa_ir.func) ->
             match func.role with Closure _ -> true | Direct -> false)
           program.functions);
    ]

(* Each program reaches a validated SSA form (compiled_exn fails on any
   refusal), with the forms counted as [function_value_counts] lists
   them: fns, value calls, calls with an environment, value tail calls,
   tail calls with an environment, closure code. *)
let function_value_forms () =
  let forms name expected text =
    let _, ssa = compiled_exn text in
    Alcotest.(check (list int))
      (name ^ "\n" ^ Ssa_print.program ssa)
      expected (function_value_counts ssa)
  in
  forms "a fn applied where it stands" [ 0; 0; 1; 0; 0; 1 ]
    "fun main () = (fn (x : int) => x + 1) 2 + 0\n";
  forms "a fn passed and called through, in tail position" [ 1; 0; 0; 1; 0; 1 ]
    "fun app (f : int -> int, x : int) = f x\n\
     fun main () = let val k = 3 in app (fn x => x + k, 4) end\n";
  forms "a known closure called directly" [ 1; 0; 2; 0; 0; 1 ]
    "fun main () =\n\
    \  let val k = 5 val f = fn (x : int) => x + k in f 1 + f 2 end\n";
  forms "a partial application" [ 1; 0; 0; 1; 0; 1 ]
    "fun add (a : int) (b : int) = a + b\n\
     fun app (f : int -> int) = f 2\n\
     fun main () = app (add 1)\n";
  forms "a fun used both ways" [ 0; 1; 0; 0; 0; 1 ]
    "fun inc (x : int) = x + 1\n\
     fun app (f : int -> int) = f 1\n\
     fun main () = inc 2 + app inc\n";
  forms "a member of a recursive group used as a value" [ 0; 1; 0; 0; 0; 1 ]
    "fun app (f : int -> bool) = f 4\n\
     fun main () =\n\
    \  let\n\
    \    fun even 0 = true | even n = odd (n - 1)\n\
    \    and odd 0 = false | odd n = even (n - 1)\n\
    \  in if app even then 1 else 0 end\n";
  forms "a value call not in tail position" [ 0; 1; 0; 0; 0; 1 ]
    "fun app (f : int -> int) = f 1 + 1\n\
     fun main () = app (fn x => x * 2)\n"

(* [with_functions f program]: [program] with each function replaced by
   [f] of it. *)
let with_functions f (program : Ssa_ir.program) =
  { program with functions = List.map f program.functions }

(* [mutated f text]: the captures the verdict on [text] read, and the
   validated SSA form [program] of [text] with each instruction [i]
   replaced by [f program i], which must change one. *)
let mutated f text =
  let _, verdict, ssa = held_exn text in
  let changed = ref 0 in
  let instruction (i : Ssa_ir.instruction) =
    match f ssa i with
    | Some computation ->
        incr changed;
        { i with operation = Compute computation }
    | None -> i
  in
  let mutated =
    with_functions
      (fun (func : Ssa_ir.func) ->
        {
          func with
          blocks =
            List.map
              (fun (block : Ssa_ir.block) ->
                { block with instructions = List.map instruction block.instructions })
              func.blocks;
        })
      ssa
  in
  Alcotest.(check int) "instructions changed" 1 !changed;
  (verdict, mutated)

(* [refused_when_seeded invariant f text]: [text]'s SSA form mutated by
   [f] is refused by [invariant]. *)
let refused_when_seeded invariant f text () =
  let captures, program = mutated f text in
  refused_by ~captures invariant program ()

let known_closure =
  "fun main () =\n\
  \  let val k = 5 val j = 7 val f = fn (x : int) => x + k + j in f 1 + 0 end\n"

(* The name of a function of [program] that is direct code. *)
let direct_code (program : Ssa_ir.program) =
  match
    List.find_opt
      (fun (func : Ssa_ir.func) ->
        match func.role with Direct -> true | Closure _ -> false)
      program.functions
  with
  | Some func -> func.name
  | None -> Alcotest.fail "no function of direct code"

(* The faults planted in one instruction: a closure allocation with its
   last capture dropped, a closure allocation that names direct code, and
   a direct call with an environment made a plain call. *)
type seed = Drop_capture | Closure_of_direct_code | Plain_call

(* [seeded seed program instruction]: [instruction]'s computation with the
   fault [seed] planted, where it applies. *)
let seeded seed program (i : Ssa_ir.instruction) : Core_ir.computation option =
  match (seed, (leaf_of i)) with
  | Drop_capture, Fn { code; placement; captures = _ :: _ as captures } ->
      Some (Core_ir.fn authority
        ~code ~placement ~captures:(List.rev (List.tl (List.rev captures))))
  | Closure_of_direct_code, Fn { code = _; placement; captures } ->
      Some (Core_ir.fn authority
        ~code:(direct_code program) ~placement ~captures)
  | Plain_call, Call_with_environment { callee; region; environment = _; arguments } ->
      Some (Core_ir.call authority ~callee ~region ~arguments ~contract:None)
  | ( (Drop_capture | Closure_of_direct_code | Plain_call),
      ( Fn _ | Call_with_environment _ | Call_value _ | Operation _ | Integer_operation _
      | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
      | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
      | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ) ) ->
      None

let capture_dropped () =
  refused_when_seeded Contents (seeded Drop_capture) known_closure ()

(* Marks are part of a closure's type: the code of a closure over a ref,
   its borrowing parameter alone marked [local] where the variable the
   closure defines is of the unmarked type, is refused.  The capture of k
   keeps the closure an allocation, and main has no own parameter, so the
   closure code is the one function whose marks are exactly [Plain]. *)
let mark_differs () =
  let _, captures, ssa =
    held_exn
      "fun main () =\n\
      \  let val k = 5 val f = fn (x : int ref) => k in f (ref 1) end\n"
  in
  let changed = ref 0 in
  let mark (func : Ssa_ir.func) =
    if func.marks.parameter_marks = [ Plain ] then (
      incr changed;
      { func with marks = { func.marks with parameter_marks = [ Local ] } })
    else func
  in
  let mutated = with_functions mark ssa in
  Alcotest.(check int) "functions changed" 1 !changed;
  refused_by ~captures Operand_type mutated ()

(* A closure allocation names closure code: one that names direct code
   is refused. *)
let closure_of_direct_code () =
  refused_when_seeded Contents (seeded Closure_of_direct_code) known_closure ()

(* A call that names closure code passes a closure of it: the direct call
   with an environment made a plain call is refused. *)
let plain_call_of_closure_code () =
  refused_when_seeded One_entry (seeded Plain_call) known_closure ()

(* No jump enters closure code's entry block, which would skip the reads
   of its captures: closure code whose return is a jump to its entry,
   passing exactly its entry block's parameters, is refused. *)
let closure_entry_jumped_to () =
  let _, captures, ssa = held_exn known_closure in
  let jumped = ref 0 in
  let reentered (func : Ssa_ir.func) =
    match (func.role, func.blocks) with
    | Direct, _ | Closure _, [] -> func
    | Closure _, (entry :: _ as blocks) ->
        let terminator : Ssa_ir.terminator -> Ssa_ir.terminator = function
          | Return _ ->
              incr jumped;
              Jump
                {
                  target = 0;
                  arguments = List.map (fun var -> Core_ir.Var var) entry.parameters;
                }
          | (Exit _ | Jump _ | Switch _ | Compare_branch _ | Tail_call _ | Tail_call_with_environment _
            | Tail_call_value _ | Fault _) as kept ->
              kept
        in
        {
          func with
          blocks =
            List.map
              (fun (block : Ssa_ir.block) ->
                { block with terminator = terminator block.terminator })
              blocks;
        }
  in
  let program = with_functions reentered ssa in
  Alcotest.(check int) "returns made jumps" 1 !jumped;
  refused_by ~captures One_entry program ()

(* A heap closure built inside a region block, over what a ref of the
   region holds: it captures an [int], so it holds nothing of the region
   once the block is left. *)
let size_later =
  "fun sizeLater (k : int) =\n\
  \  region r limit 128 in\n\
  \    let val c = ref k at r val n = !c in fn () => n end\n\
  \  end\n\
   fun main () = sizeLater 3 ()\n"

(* [allocation_of computation]: the code and captures of a closure
   allocation. *)
let allocation_of : Core_ir.computation -> _ = function
  | Fn { code; placement = _; captures } -> Some (code, captures)
  | Call_with_environment _ | Call_value _ | Operation _ | Integer_operation _
  | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
  | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      None

let var_of : Core_ir.operand -> _ = function Var var -> Some var | Constant _ -> None

(* [read_of computation]: the ref variable [computation] reads, where it
   reads one. *)
let read_of : Core_ir.computation -> _ = function
  | Read_ref { ref; leaf = _ } -> var_of ref
  | Fn _ | Call_with_environment _ | Call_value _ | Operation _ | Integer_operation _
  | Convert _ | Fault _ | Call _ | Construct _ | New_ref _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Write_ref _
  | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      None

(* [instructions program]: every instruction of [program]. *)
let instructions (program : Ssa_ir.program) =
  List.concat_map
    (fun (func : Ssa_ir.func) ->
      List.concat_map (fun (block : Ssa_ir.block) -> block.instructions) func.blocks)
    program.functions

(* [the_allocation program]: the code and captures of [program]'s one
   closure allocation. *)
let the_allocation program =
  match List.filter_map (fun i -> allocation_of (leaf_of i)) (List.filter
    (fun (i : Ssa_ir.instruction) ->
      match i.operation with Compute _ -> true | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> false)
    (instructions program)) with
  | [ allocation ] -> allocation
  | _ -> Alcotest.fail "not one closure allocation"

(* [recaptured program ~code ~captures ~entry ~allocated]: [program] as a
   closure conversion seeded to change one closure would leave it: closure
   code [code] reads [captures] from its closure and runs [entry] first,
   and its one allocation gives [allocated].  Code and allocation agree. *)
let recaptured (program : Ssa_ir.program) ~code ~captures ~entry ~allocated =
  let changed = ref 0 in
  let instruction (i : Ssa_ir.instruction) =
    match i.operation with
    | Compute computation -> (
        match allocation_of computation with
        | Some (found, _) when Core_name.same_func found code ->
            incr changed;
            {
              i with
              operation = Compute (Core_ir.fn authority
                ~code ~placement:(Core_ir.heap authority) ~captures:allocated);
            }
        | Some _ | None -> i)
    | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> i
  in
  let recaptured (func : Ssa_ir.func) =
    let blocks =
      List.map
        (fun (block : Ssa_ir.block) ->
          { block with instructions = List.map instruction block.instructions })
        func.blocks
    in
    match blocks with
    | first :: rest when Core_name.same_func func.name code ->
        {
          func with
          role = Closure { captures };
          blocks = { first with instructions = entry @ first.instructions } :: rest;
        }
    | _ :: _ | [] -> { func with blocks }
  in
  let mutated = with_functions recaptured program in
  Alcotest.(check int) "allocations changed" 1 !changed;
  mutated

(* [refused_at_allocation captures program]: [program] is refused for
   [Contents] at its closure allocation. *)
let refused_at_allocation captures program =
  let span =
    List.find_map
      (fun (i : Ssa_ir.instruction) ->
        match i.operation with
        | Compute computation -> Option.map (fun _ -> Place.span i.place) (allocation_of computation)
        | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> None)
      (instructions program)
  in
  match Ssa_check.check captures program with
  | Ok _ -> Alcotest.failf "accepted:\n%s" (Ssa_print.program program)
  | Error failure ->
      Alcotest.(check string)
        "invariant" (Ssa_check.invariant_name Contents)
        (Ssa_check.invariant_name failure.invariant);
      Alcotest.(check bool) "at the closure allocation" true
        (Some failure.span = span)

(* sizeLater as written passes; with its closure seeded to capture the
   region's ref in place of what it holds, the code reading the ref when
   called, it is refused at the closure allocation: the allocation and
   the code agree, the region stack holds, but the closure the verdict
   read captures an [int]. *)
let region_value_captured () =
  let names, captures, ssa = held_exn ~basis:(parse_exn "val ! = Primitive.deref") size_later in
  let code, allocated = the_allocation ssa in
  let held =
    match List.map var_of allocated with
    | [ Some held ] -> held
    | [] | None :: _ | Some _ :: _ :: _ ->
        Alcotest.fail "sizeLater's closure does not capture one variable"
  in
  let cell =
    match
      List.find_map
        (fun (i : Ssa_ir.instruction) ->
          match (i.defined, i.operation) with
          | [ defined ], Compute computation when Core_name.same_var defined held ->
              read_of computation
          | _, (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _) -> None)
        (instructions ssa)
    with
    | Some cell -> cell
    | None -> Alcotest.fail "no read of a ref defines the capture"
  in
  let captured_held =
    match
      (List.find (fun (func : Ssa_ir.func) -> Core_name.same_func func.name code) ssa.functions)
        .role
    with
    | Closure { captures = [ captured ] } -> captured
    | Closure _ | Direct -> Alcotest.fail "the closure code does not capture one leaf"
  in
  let kept = Core_name.var names "c" (Core_name.var_type cell) (Core_name.var_span cell) in
  refused_at_allocation captures
    (recaptured ssa ~code ~captures:[ kept ]
       ~entry:
         [
           {
             defined = [ captured_held ];
             operation = Compute (Read_ref { ref = Var kept; leaf = 0 });
             place = placed (Core_name.var_span cell);
           };
         ]
       ~allocated:[ Var cell ])

(* The case for arity raising: a pass seeded to put a wrapper capturing
   [f]'s parameter [x] (a heap ref here, standing in for a local value) in
   place of [f]'s [fn] is refused, because the [fn] the
   verdict read lists no capture.  That [fn] captures nothing, so it is
   the program's one constant closure, and [f] is built in [main], where
   the ref is [x]; the seed allocates a heap closure of the [fn]'s code
   over that ref in place of the constant, and the code reads it. *)
let capture_added () =
  let names, captures, ssa =
    held_exn
      "fun f (x : int ref) = fn (y : int) => y + 1\n\
       fun main () = f (ref 1) 2\n"
  in
  let id, closure_type, code =
    match ssa.objects with
    | [ { object_id; object_type; contents = Closure code; span = _ } ] ->
        (object_id, object_type, code)
    | [ { contents = Elements _ | Construction _ | Singleton _ | Byte_string _; _ } ]
    | []
    | _ :: _ :: _ ->
        Alcotest.fail "f's fn is not the program's one constant closure"
  in
  let the_closure : Core_ir.operand -> bool = function
    | Constant (Object { object_id; object_type = _ }) -> object_id = id
    | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) | Var _ -> false
  in
  let main = function_named ssa "main" in
  let x =
    match main.blocks with
    | { instructions = { defined = [ x ]; _ } :: _; _ } :: _ -> x
    | _ -> Alcotest.fail "main does not begin by defining the ref"
  in
  let built = Core_name.var names "w" closure_type (Core_name.var_span x) in
  let allocated (block : Ssa_ir.block) =
    match block.terminator with
    | Tail_call_value { callee; arguments } when the_closure callee ->
        {
          block with
          instructions =
            block.instructions
            @ [
                {
                  defined = [ built ];
                  operation = Compute (Core_ir.fn authority
                    ~code ~placement:(Core_ir.heap authority) ~captures:[]);
                  place = block.place;
                };
              ];
          terminator = Tail_call_value { callee = Var built; arguments };
        }
    | Exit _ | Compare_branch _ | Return _ | Jump _ | Switch _ | Tail_call _
    | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        block
  in
  let wrapped =
    with_functions
      (fun (func : Ssa_ir.func) ->
        if Core_name.same_func func.name main.name then
          { func with blocks = List.map allocated func.blocks }
        else func)
      { ssa with objects = []; flat_refs = [] }
  in
  let captured = Core_name.var names "x" (Core_name.var_type x) (Core_name.var_span x) in
  refused_at_allocation captures
    (recaptured wrapped ~code ~captures:[ captured ] ~entry:[] ~allocated:[ Var x ])

(* A lifted local function is direct code with a captured parameter, [x]
   in [g].  A pass seeded to make [g] closure code over [x] and allocate a
   closure of it before its first call is refused at the allocation: the
   verdict read no closure of [g], though [g]'s captured parameter has the
   allocation's count and type. *)
let direct_code_closed () =
  let names, captures, ssa =
    held_exn
      "fun outer (x : int) = let fun g (y : int) = y + x in g 1 + g 2 end\n\
       fun main () = outer 3\n"
  in
  let g = function_named ssa "g" in
  let own, captured =
    match (g.role, g.blocks) with
    | Direct, { parameters = [ own; captured ]; _ } :: _ -> (own, captured)
    | (Direct | Closure _), _ -> Alcotest.fail "g is not direct code of two parameters"
  in
  let closure_type : Core_type.leaf =
    Function
      (Core_type.function_type ~passes_region:false
         ~parameters:(List.combine [ Core_name.var_type own ] g.marks.parameter_marks)
         ~results:(List.combine g.results g.marks.result_marks))
  in
  let call_of : Core_ir.computation -> _ = function
    | Call { callee; arguments; _ } -> Some (callee, arguments)
    | Fn _ | Call_with_environment _ | Call_value _ | Operation _ | Integer_operation _
    | Convert _ | Fault _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
    | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
    | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
        None
  in
  let closure_of_g (block : Ssa_ir.block) =
    let before (i : Ssa_ir.instruction) =
      match i.operation with
      | Compute computation -> (
          match call_of computation with
          | Some (callee, [ _; x ]) when Core_name.same_func callee g.name ->
              [
                {
                  i with
                  defined = [ Core_name.var names "w" closure_type (Place.span i.place) ];
                  operation =
                    Compute (Core_ir.fn authority
                      ~code:g.name ~placement:(Core_ir.heap authority)
                      ~captures:[ x ]);
                };
                i;
              ]
          | Some _ | None -> [ i ])
      | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> [ i ]
    in
    { block with instructions = List.concat_map before block.instructions }
  in
  let seeded =
    with_functions
      (fun (func : Ssa_ir.func) ->
        match func.blocks with
        | entry :: rest when Core_name.same_func func.name g.name ->
            {
              func with
              role = Closure { captures = [ captured ] };
              blocks = { entry with parameters = [ own ] } :: rest;
            }
        | _ :: _ | [] -> { func with blocks = List.map closure_of_g func.blocks })
      ssa
  in
  refused_at_allocation captures seeded

(* A region body whose result is a join's parameter that both arms pass
   the same value, x: the exit passes the parameter, a use no pass may
   rewrite, so trivial-parameter removal keeps it and the program stays
   valid. *)
let trivial_join_exit_text =
  "fun f (x : int, c : bool) =\n\
  \  let\n\
  \    val (a, b) = region r limit 64 in let val y = if c then x else x in (y, 1) end end\n\
  \  in a + b end\n\
   fun main () = f (1, true) + f (2, false)\n"

(* A region body whose result is the parameter of a function built in place,
   which is passed the parameter of another: removing that one leaves what
   the exit passes with one source, and keeps it all the same. *)
let trivial_argument_exit_text =
  "fun main () =\n\
  \  let\n\
  \    fun first (a : int) : int = region r limit 64 in a end\n\
  \    fun second (b : int) : int = first b + 1\n\
  \  in second 3 end\n"

let exit_keeps text name () =
  let _, _, ssa = held_exn text in
  let f = function_named ssa name in
  let parameters = List.concat_map (fun (block : Ssa_ir.block) -> block.parameters) f.blocks in
  let passes_parameter (block : Ssa_ir.block) =
    match block.terminator with
    | Exit { target = _; arguments } ->
        List.exists
          (fun (argument : Core_ir.operand) ->
            match argument with
            | Var var -> List.exists (Core_name.same_var var) parameters
            | Constant _ -> false)
          arguments
    | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
    | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        false
  in
  Alcotest.(check bool)
    ("an exit passes a parameter\n" ^ Ssa_print.program ssa)
    true
    (List.exists passes_parameter f.blocks)

let () =
  Alcotest.run "ssa"
    [
      ( "check",
        Alcotest.test_case "the hand-built program" `Quick accepted
        :: List.map
             (fun (name, invariant, program) ->
               Alcotest.test_case name `Quick
                 (refused_by ~captures:Ssa_check.no_captures invariant program))
             (forbidden @ region_forbidden @ build_forbidden)
        @ List.map
            (fun (name, program) ->
              Alcotest.test_case name `Quick (fun () ->
                  match Ssa_check.check Ssa_check.no_captures program with
                  | Ok _ -> ()
                  | Error failure -> Alcotest.fail failure.what))
            whole_builds
        @ List.map
            (fun (name, program) ->
              Alcotest.test_case name `Quick (region_accepted program))
            (region_programs @ build_programs) );
      ( "build",
        [
          Alcotest.test_case "listing of a loop" `Quick loop_listing;
          Alcotest.test_case "a self tail call is a jump" `Quick self_jump;
          Alcotest.test_case "an exit keeps a trivial join's parameter" `Quick
            (exit_keeps trivial_join_exit_text "f");
          Alcotest.test_case "a region's exit passes an argument passed on" `Quick
            (exit_keeps trivial_argument_exit_text "main");
          Alcotest.test_case "the off switch keeps the tail call" `Quick
            self_tail_call_off;
          Alcotest.test_case "a decision that continues" `Quick continuation;
          Alcotest.test_case "guards that always fault" `Quick faulting_guards;
          Alcotest.test_case "a case reads its payload" `Quick payload_case;
          Alcotest.test_case "a while is blocks of its function" `Quick
            while_in_place;
          Alcotest.test_case "a while inside a while" `Quick nested_while;
          Alcotest.test_case "a chain against label order" `Quick
            chain_against_label_order;
          Alcotest.test_case "a join passed one operand" `Quick match_join;
          Alcotest.test_case "the steps of a tree" `Quick tree_steps;
          Alcotest.test_case "a join passed two values" `Quick changing_parameter;
          Alcotest.test_case "a constant into a loop" `Quick constant_into_loop;
          Alcotest.test_case "the switch leaves a while alone" `Quick
            while_under_switch;
          Alcotest.test_case "a while that continues" `Quick while_continues;
          Alcotest.test_case "a while in tail position" `Quick while_in_tail;
        ] );
      ( "one continuation",
        [
          Alcotest.test_case "a nested loop over the words" `Quick
            nested_loop_in_place;
          Alcotest.test_case "two continuations are refused" `Quick
            two_continuations_refused;
          Alcotest.test_case "mutual tail calls, a non-tail recursion" `Quick
            mutual_tail_calls;
          Alcotest.test_case "dominated by a function" `Quick
            dominated_by_a_function;
          Alcotest.test_case "another call in a function built in place"
            `Quick other_call_in_place;
          Alcotest.test_case "tail position through case and if" `Quick
            tail_through_case_and_if;
        ] );
      ( "function values",
        [
          Alcotest.test_case "the forms of function values" `Quick
            function_value_forms;
          Alcotest.test_case "a closure with a capture dropped" `Quick
            capture_dropped;
          Alcotest.test_case "a closure whose code alone has a mark" `Quick
            mark_differs;
          Alcotest.test_case "a closure of direct code" `Quick
            closure_of_direct_code;
          Alcotest.test_case "a plain call of closure code" `Quick
            plain_call_of_closure_code;
          Alcotest.test_case "a jump to closure code's entry" `Quick
            closure_entry_jumped_to;
          Alcotest.test_case "sizeLater as written" `Quick (fun () ->
              ignore (held_exn ~basis:(parse_exn "val ! = Primitive.deref") size_later));
          Alcotest.test_case "a region value captured in place of its length"
            `Quick region_value_captured;
          Alcotest.test_case "a capture added to a fn that lists none" `Quick
            capture_added;
          Alcotest.test_case "a closure of direct code over its captured parameter" `Quick
            direct_code_closed;
        ] );
      ( "generator",
        [
          generated "jump to entry" Ssa_build.Jump_to_entry;
          generated "tail call" Ssa_build.Tail_call;
          Alcotest.test_case "the generator reaches construction" `Quick
            generator_reaches;
        ] );
    ]
