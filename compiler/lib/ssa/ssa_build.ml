(* Construction of the SSA form.  One walk over each function's body
   fills an open block with instructions until a binding or the block's
   end gives it a terminator.  Where the walk needs a block it has not
   built yet (a join point, a switch case's subtree, a decision's
   continuation) it reserves the block's label first and fills the block
   when it gets there, so labels follow the order blocks are first named
   and two builds of one program give one listing.

   The walk covers each function the root alone dominates
   (One_continuation's [Own]).  A function with one continuation
   ([In_place]) is built where the walk first reaches a call of it
   (contification): its entry block takes its parameters, its body
   follows as blocks of the same function, every call of it is a jump to
   that entry, and its result goes where the call that first reached it
   would have given it, since every call of it returns there.  Nothing
   reaches it from anywhere else: whatever dominates it lies in the
   function being walked, and the walk meets its outermost dominator
   first (the consequence One_continuation's interface states).  It has
   no function of its own in the SSA
   program, and neither has a function that never runs.

   Once a function's blocks are built, its trivial block parameters are
   removed (Trivial_parameters). *)

type self_tail_call = Jump_to_entry | Tail_call

type not_compiled = { operation : Device_kind.call; span : Span.t }

exception Not_compiled of not_compiled

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* Where a core block's result goes when the block ends: returned from
   the function, passed to a block that continues after a decision or a
   call built in place, given by a function built in place to [exit],
   where the call that built it would have given it, or given by a
   region block's body to the block that leaves its region
   ([Exit_region]).  A block another block may go to once it ends (a
   continuation, a guard's pass and fail trees, a decision's join points)
   is reserved, and a tree built, only
   when a block reaches it ([lazy]): code that never ends (a fault, a
   decision whose every join body faults, a loop that never ends) names
   no successor, so every block built is reachable.
   A block ending at [Return_result] or [Leave] is in tail position in
   the function as written, the host or one built in place; one ending
   at [Return_result], or at a [Leave] whose exit leads to it, returns
   from the host. *)
type continuation =
  | Return_result
  | Continue of Ssa_ir.label Lazy.t
  | Leave of { given : bool; exit : continuation }
      (* [given]: the function built in place is a copy given to a call
         (Core_name.given_to_call) *)
  | Exit_region of { opened : Core_ir.region_block; exit : Ssa_ir.label Lazy.t }
      (* the body of the region block [opened]: its result is passed by an
         exit to [exit], which leaves the region *)
  | Branch of { pass : Ssa_ir.label Lazy.t; fail : Ssa_ir.label Lazy.t }
      (* a guard's: its first leaf, a [bool], picks [pass] or [fail], and
         the leaves after it are passed to [pass] *)

(* The function being built: its name, the role of every function of the
   program (Core_check.role), the self-tail-call switch, the supply that
   names the program's values, the
   program's functions with one continuation; the function whose body the
   walk is in, the host or one built in place, and the call the copy that
   holds it was entered by, as Place has them; the entry block of each
   one built in this function so far, the region parameter of each one
   built so far that takes one standing for the region its call passes,
   and its blocks by label, each filled once. *)
type fx = {
  name : Core_name.func;
  role : Core_name.func -> Core_check.role;
  self : self_tail_call;
  names : Core_name.supply;
  in_place : Core_ir.func Func_map.t;
  written_in : Core_name.func;
  entered_at : Place.t option;
  reached_by : Place.t option;
  shared : Core_name.func -> bool;  (* calls from elsewhere, not one, reach it *)
  entries : Ssa_ir.label Func_map.t ref;
  blocks : Ssa_ir.block option Dynarray.t;
}

(* A block being filled: its label and parameters, and its instructions
   so far, last first. *)
type open_block = {
  label : Ssa_ir.label;
  parameters : Core_name.var list;
  mutable instructions : Ssa_ir.instruction list;
}

let reserve fx =
  Dynarray.add_last fx.blocks None;
  Dynarray.length fx.blocks - 1

let start label parameters = { label; parameters; instructions = [] }

let finish fx (block : open_block) place terminator =
  Dynarray.set fx.blocks block.label
    (Some
       ({
          parameters = block.parameters;
          instructions = List.rev block.instructions;
          terminator;
          place;
        }
         : Ssa_ir.block))

(* [end_block fx block place continuation result]: the core block's
   result goes where its continuation says. *)
let rec end_block fx block place continuation result =
  match continuation with
  | Return_result -> finish fx block place (Return result)
  | Continue label ->
      finish fx block place (Jump { target = Lazy.force label; arguments = result })
  | Leave { exit; given = _ } -> end_block fx block place exit result
  | Exit_region { opened; exit } ->
      finish fx block place
        (Exit (Ssa_region.exit opened ~target:(Lazy.force exit) result))
  | Branch { pass; fail } -> (
      match result with
      | subject :: leaves ->
          let pass = passing fx place (Lazy.force pass) leaves in
          let fail = Lazy.force fail in
          let case value target : Ssa_ir.case =
            Value_case { value = Bool value; target }
          in
          finish fx block place
            (Switch
               { subject; cases = [ case true pass; case false fail ]; default = None })
      | [] -> Internal_error.at (Place.span place) "a guard of no leaf")

(* [passing fx place target leaves] is the label a switch's case reaches
   [target] at, passing it [leaves]: [target] itself where there are
   none, as a case passes nothing, and otherwise a block of its own that
   jumps there with them. *)
and passing fx place target leaves =
  if List.is_empty leaves then target
  else
    let label = reserve fx in
    finish fx (start label []) place (Jump { target; arguments = leaves });
    label

(* [written_tail continuation]: a block ending there is in tail position
   in the function as written. *)
let written_tail = function
  | Return_result | Leave _ -> true
  | Continue _ | Exit_region _ | Branch _ -> false

(* [returns continuation]: a block ending there returns from the host. *)
let rec returns = function
  | Return_result -> true
  | Continue _ | Exit_region _ | Branch _ -> false
  | Leave { exit; given = _ } -> returns exit

(* [ends_frame continuation]: a block ending there gives up the frame it
   would run in were every copy a function called: it returns from the host,
   or from a copy. *)
let rec ends_frame = function
  | Return_result | Leave { given = true; exit = _ } -> true
  | Leave { given = false; exit } -> ends_frame exit
  | Continue _ | Exit_region _ | Branch _ -> false

(* What a call is where it stands. *)
type call_kind =
  | Build_here of Core_ir.func
      (* the first call reached of a function with one continuation: it
         is built in place *)
  | Enter of Ssa_ir.label
      (* any later call of such a function, which is in tail position
         as every call but the first reached is: a jump to its entry *)
  | Tail  (* a call of a function of its own, in tail position in the
             function as written, which returns from the host *)
  | Instruction  (* any other call *)

(* [returning_tail continuation ~passes]: a call of a function built on its
   own is a tail call, in tail position in the function as written and
   returning from the host.  A call of closure code, through a function
   value or with an environment, is always such a call: closure code is
   entered from the root of One_continuation's graph, so it is never
   built in place. *)
let returning_tail continuation ~passes =
  passes && written_tail continuation && returns continuation

(* [call_kind fx continuation ~passes place callee] classifies a call of
   [callee] in a block whose result goes to [continuation]; [passes]
   says the call passes on its block's position
   (One_continuation.passes_position).  Every call of a function with one
   continuation but the first reached returns to it as that first did,
   so it is in tail position in a function built in this host: anything
   else is a call One_continuation would have counted as a second
   continuation. *)
let call_kind fx continuation ~passes place callee =
  let tail = passes && written_tail continuation in
  match (Func_map.find_opt callee fx.in_place, Func_map.find_opt callee !(fx.entries)) with
  | None, _ -> if returning_tail continuation ~passes then Tail else Instruction
  | Some func, None -> Build_here func
  | Some _, Some entry ->
      if tail then Enter entry
      else
        Internal_error.at (Place.span place)
          ("a second continuation of " ^ Core_name.func_text callee
         ^ ", which has one")

(* [tail_call fx callee arguments] is a call of a function of its own in
   tail position that returns from the host. *)
let tail_call fx callee arguments : Ssa_ir.terminator =
  match fx.self with
  | Jump_to_entry when Core_name.same_func callee fx.name ->
      Jump { target = 0; arguments }
  | Jump_to_entry | Tail_call -> Tail_call { callee; arguments }

(* [sure_joins tree] are the join points [tree] reaches on a path that
   passes no guard: the tree's switches go to every case, so building the
   tree jumps to each of them, while a guard may never give its result. *)
let rec sure_joins (tree : Core_ir.tree) =
  match tree with
  | Jump { join; _ } -> [ join ]
  | Switch { cases; default; _ } ->
      List.concat_map
        (fun (case : Core_ir.case) ->
          match case with
          | Value_case { tree; _ } | Constructor_case { tree; _ } -> sure_joins tree)
        cases
      @ Option.fold ~none:[] ~some:sure_joins default
  | Step { next; _ } -> sure_joins next
  | Guard _ | Test _ -> []

(* [bindings fx block place continuation bindings result] fills [block]
   with the rest of a core block: [bindings], then [result] given to
   [continuation].  [place] locates the construct the block ends with. *)
let rec bindings fx block place continuation (rest : Core_ir.binding list)
    result =
  match rest with
  | [] -> end_block fx block place continuation result
  | binding :: rest -> (
      let place =
        Place.v binding.span ~written_in:fx.written_in ~entered_at:fx.entered_at
          ~reached_by:fx.reached_by
      in
      let passes = One_continuation.passes_position ~rest binding ~result in
      match binding.computation with
      | Call { callee; region = _; arguments; contract = _ } as computation -> (
          (match fx.role callee with
          | Direct -> ()
          | Closure ->
              Internal_error.at (Place.span place)
                ("a plain call of " ^ Core_name.func_text callee
               ^ ", which is closure code"));
          match call_kind fx continuation ~passes place callee with
          | Enter entry -> finish fx block place (Jump { target = entry; arguments })
          | Build_here func ->
              end_with fx place continuation binding ~passes rest result
                (fun exit -> in_place fx block place exit func computation arguments)
          | Tail -> finish fx block place (tail_call fx callee arguments)
          | Instruction ->
              instruction fx block place continuation binding computation rest result)
      | ( Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _
        | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ ) as computation ->
          instruction fx block place continuation binding computation rest result
      | Fault fault -> finish fx block place (Fault fault)
      | Decide { joins; tree } ->
          end_with fx place continuation binding ~passes rest result
            (fun exit -> decision fx block place exit joins tree)
      | Fn _ as computation ->
          instruction fx block place continuation binding computation rest result
      | Call_value
          { callee; applied = _; region = _; arguments } as computation ->
          if returning_tail continuation ~passes then
            finish fx block place (Tail_call_value { callee; arguments })
          else instruction fx block place continuation binding computation rest result
      | Call_with_environment { callee; region = _; environment; arguments } as computation ->
          if returning_tail continuation ~passes then
            finish fx block place
              (Tail_call_with_environment { callee; environment; arguments })
          else instruction fx block place continuation binding computation rest result
      | Match _ ->
          invalid_arg "Ssa_build: a match is left after match compilation"
      | Scoped_call { operation; need = _; device = _; arguments = _; callback = _ } ->
          raise (Not_compiled { operation; span = binding.span })
      | Region_block opened ->
          region_block fx block place continuation binding opened rest result)

(* [instruction fx block place continuation binding computation rest
   result]: [binding] is an instruction of [block], and the rest of the
   core block follows in it. *)
and instruction fx block place continuation (binding : Core_ir.binding)
    computation rest result =
  block.instructions <-
    {
      defined = binding.defined;
      operation =
        Compute computation;
      place;
    }
    :: block.instructions;
  bindings fx block place continuation rest result

(* [region_block fx block place continuation binding opened rest result]:
   [block] enters the region of the region block [opened], its body
   follows, and every way out of it is an exit to a new block, made only
   if the body reaches it, whose parameters take the leaves the body
   gives, one new value for each leaf [binding] defines.  That block
   leaves the region, defining [binding]'s leaves from its parameters,
   before the rest of the core block.  The body's result never goes
   straight to [continuation], even where [binding] passes on its block's
   position: the region must still be left, so a call the body ends with
   is no tail call, as One_continuation already counts it. *)
and region_block fx block place continuation (binding : Core_ir.binding)
    (opened : Core_ir.region_block) rest result =
  let body = opened.body in
  block.instructions <-
    { defined = []; operation = Enter_region (Ssa_region.enter opened); place }
    :: block.instructions;
  let exit = lazy (reserve fx) in
  bindings fx block place (Exit_region { opened; exit }) body.bindings body.result;
  if Lazy.is_val exit then begin
    let given =
      List.map
        (fun var ->
          Core_name.var fx.names (Core_name.var_name var) (Core_name.var_type var)
            (Core_name.var_span var))
        binding.defined
    in
    let after = start (Lazy.force exit) given in
    after.instructions <-
      [
        {
          defined = binding.defined;
          operation = Leave_region (Ssa_region.leave opened);
          place;
        };
      ];
    bindings fx after place continuation rest result
  end

(* [end_with fx place continuation binding ~passes rest result build]:
   [build exit] ends the open block with [binding], a decision or a call
   built in place, whose result goes to [exit].  [exit] is
   [continuation] when [binding] passes on its block's position;
   otherwise it is a new block with the leaves [binding] defines, made
   only if [build] reaches it, where [rest] follows. *)
and end_with fx place continuation (binding : Core_ir.binding) ~passes rest
    result build =
  if passes then build continuation
  else
    let label = lazy (reserve fx) in
    build (Continue label);
    if Lazy.is_val label then
      bindings fx
        (start (Lazy.force label) binding.defined)
        place continuation rest result

(* [in_place fx block place exit func call arguments]: [block] ends with
   [call], the first call reached of [func], a function with one
   continuation, passing [arguments]: a jump to a new entry block with
   [func]'s parameters, where [func]'s body follows as built in place of
   [call] (Core_ir.body_in_place: its region parameter standing for the
   region [call] passes), and [func]'s result goes to [exit].  A copy
   given to a call that would return, had it been made, is entered at
   [place]; one given to a call in tail position where its caller's frame
   ends, and a function that is no copy, where the caller is. *)
and in_place fx block place exit (func : Core_ir.func) call arguments =
  let entry = reserve fx in
  fx.entries := Func_map.add func.name entry !(fx.entries);
  let body =
    try Core_ir.body_in_place func call
    with Invalid_argument message -> Internal_error.at (Place.span place) message
  in
  finish fx block place (Jump { target = entry; arguments });
  let given = Core_name.given_to_call func.name in
  let entered_at = if given && not (ends_frame exit) then Some place else fx.entered_at in
  let is_loop = Core_name.is_loop func.name in
  let written_in = if is_loop then fx.written_in else func.name in
  let reached_by =
    if is_loop then fx.reached_by
    else if fx.shared func.name then
      Some (Place.v (Core_name.func_span fx.name) ~written_in:fx.name ~entered_at:None)
    else Some place
  in
  bindings
    { fx with written_in; entered_at; reached_by }
    (start entry func.parameters) place
    (Leave { given; exit })
    body.bindings body.result

(* [decision fx block place continuation joins tree]: [block] ends with the
   decision's tree, and the body of each join point the tree reaches gets
   a block, whose result goes to [continuation].  The join points the
   tree surely reaches ([sure_joins]) are reserved first, in join order;
   any other is reserved when a guard's pass or fail tree first jumps
   there, so one reached only past a guard that faults gets none.  The
   whole tree, every guard's pass and fail trees within it included, is
   built before the loop over the join points, so the join points reached
   are known by then. *)
and decision fx block place continuation joins tree =
  let labels = Array.of_list (List.map (fun (_ : Core_ir.join) -> lazy (reserve fx)) joins) in
  let sure = sure_joins tree in
  Array.iteri
    (fun index label -> if List.mem index sure then ignore (Lazy.force label : Ssa_ir.label))
    labels;
  end_with_tree fx block place labels tree;
  List.iteri
    (fun index (join : Core_ir.join) ->
      if Lazy.is_val labels.(index) then
        bindings fx
          (start (Lazy.force labels.(index)) join.join_parameters)
          place continuation join.join_body.bindings join.join_body.result)
    joins

(* [end_with_tree fx block place labels tree]: [block] ends with [tree]; a
   guard's or a test's instructions go in [block], and its result picks the block of
   its pass or of its fail tree, each built when the guard's code first
   gives its result. *)
and end_with_tree fx block place labels (tree : Core_ir.tree) =
  match tree with
  | Jump { join; arguments } ->
      finish fx block place (Jump { target = Lazy.force labels.(join); arguments })
  | Switch { subject; cases; default } ->
      finish fx block place (switch fx place labels subject cases default)
  | Guard { guard = { test; gives }; pass; fail } ->
      let pass = lazy (subtree fx place labels gives pass) in
      let fail = lazy (subtree fx place labels [] fail) in
      bindings fx block place (Branch { pass; fail }) test.bindings test.result
  | Test { test; pass; fail } ->
      let pass = lazy (subtree fx place labels [] pass) in
      let fail = lazy (subtree fx place labels [] fail) in
      bindings fx block place (Branch { pass; fail }) test.bindings test.result
  | Step { step; gives; next } ->
      let next = lazy (subtree fx place labels gives next) in
      bindings fx block place (Continue next) step.bindings step.result

and switch fx place labels subject cases default : Ssa_ir.terminator =
      let case (case : Core_ir.case) : Ssa_ir.case =
        match case with
        | Value_case { value; tree } ->
            Value_case { value; target = subtree fx place labels [] tree }
        | Constructor_case { constructor; fields; tree } ->
            let indexes =
              List.concat
                (List.mapi
                   (fun index field ->
                     match field with Some _ -> [ index ] | None -> [])
                   fields)
            in
            Constructor_case
              {
                constructor;
                fields = indexes;
                target =
                  subtree fx place labels (List.filter_map Fun.id fields) tree;
              }
      in
      let cases = List.map case cases in
      Switch
        {
          subject;
          cases;
          default = Option.map (subtree fx place labels []) default;
        }

(* [subtree fx place labels parameters tree] is the label an edge passing
   [parameters] reaches [tree] at: the join point's block itself for a
   jump that passes exactly what the edge passes, in its order, and
   otherwise a block of its own that ends with the tree. *)
and subtree fx place labels parameters (tree : Core_ir.tree) =
  match tree with
  | Jump { join; arguments }
    when One_continuation.gives_exactly parameters arguments ->
      Lazy.force labels.(join)
  | Jump _ | Switch _ | Guard _ | Test _ | Step _ ->
      let label = reserve fx in
      end_with_tree fx (start label parameters) place labels tree;
      label

(* [entry_role role func]: [func]'s role in the SSA program and its entry
   block's parameters.  Closure code takes its own parameters there and
   reads its captured ones from its closure. *)
let entry_role (role : Core_check.role) (func : Core_ir.func) =
  match role with
  | Direct -> (Ssa_ir.Direct, func.parameters)
  | Closure -> (
      match Core_check.split_by_capture func func.parameters with
      | Some (own, captured) ->
          (Ssa_ir.Closure { captures = List.concat captured }, own)
      | None ->
          Internal_error.at
            (Core_name.func_span func.name)
            "a function with fewer parameters than its captures' leaves")

let func self names role in_place shared (func : Core_ir.func) : Ssa_ir.func =
  let fx =
    {
      name = func.name;
      role;
      self;
      names;
      in_place;
      written_in = func.name;
      entered_at = None;
      reached_by = None;
      shared;
      entries = ref Func_map.empty;
      blocks = Dynarray.create ();
    }
  in
  let ssa_role, parameters = entry_role (role func.name) func in
  let entry = start (reserve fx) parameters in
  bindings fx entry
    (Place.v (Core_name.func_span func.name) ~written_in:func.name ~entered_at:None)
    Return_result func.body.bindings func.body.result;
  let blocks =
    List.map
      (function
        | Some block -> block
        | None -> invalid_arg "Ssa_build: a reserved block is never built")
      (Dynarray.to_list fx.blocks)
  in
  {
    name = func.name;
    role = ssa_role;
    results = func.results;
    marks = func.marks;
    region = func.region;
    blocks = Trivial_parameters.removed blocks;
  }

(* The callee of each call in [block], one for each. *)
let rec callees (block : Core_ir.block) =
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      (match binding.computation with
      | Call { callee; _ } | Call_with_environment { callee; _ } -> [ callee ]
      | Fn _ | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call_value _ | Construct _
      | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Length _ | Load_window _ | Reverse_bytes _
      | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _
      | Region_block _ | Scoped_call _ -> [])
      @ List.concat_map (fun (_, nested) -> callees nested) (Core_tree.sub_blocks binding.computation))
    block.bindings

(* Whether calls of a function other than its own are not one. *)
let shared (functions : Core_ir.func list) =
  let count counts callee =
    Func_map.update callee (fun calls -> Some (1 + Option.value calls ~default:0)) counts
  in
  let calls_of counts (func : Core_ir.func) =
    List.fold_left count counts
      (List.filter (fun callee -> not (Core_name.same_func callee func.name)) (callees func.body))
  in
  let counts = List.fold_left calls_of Func_map.empty functions in
  fun name -> Func_map.find_opt name counts <> Some 1

let built self names checked : Ssa_ir.program =
  let program = Core_check.program checked in
  let continuations = One_continuation.derive checked in
  let verdict (func : Core_ir.func) =
    One_continuation.verdict continuations func.name
  in
  let in_place =
    List.fold_left
      (fun in_place (func : Core_ir.func) ->
        match verdict func with
        | In_place -> Func_map.add func.name func in_place
        | Own | Unreached -> in_place)
      Func_map.empty program.functions
  in
  let own (func : Core_ir.func) =
    match verdict func with Own -> true | In_place | Unreached -> false
  in
  {
    datatypes = program.datatypes;
    functions =
      List.map
        (func self names (Core_check.role checked) in_place (shared program.functions))
        (List.filter own program.functions);
    objects = program.objects;
    flat_refs = [];
  }

let program self names checked =
  match built self names checked with
  | program -> Ok program
  | exception Not_compiled refusal -> Error refusal
