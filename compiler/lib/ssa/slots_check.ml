(* Slots_check: the independent check of a slot assignment.  A validated
   SSA program, its Layout and an assignment (Slots_ir) in; the checked
   assignment or the first invariant it breaks out.

   Liveness is recomputed here by walking up from each use to its
   definition (block by block through the predecessors), not by the
   dataflow over blocks that Slots runs, so a fault in either shows as a
   disagreement.  Every placement is run as the moves it lists, one after
   another, on symbolic slot contents, and its result compared with the
   simultaneous assignment it must give.  Each invariant is one pass over
   the function, in the order Slots_check.invariant declares them;
   [check] is the entry.  It is independent of Slots, not of Select: which
   operand is placed at a result and which constants are loaded is the one
   selection both read. *)

type invariant =
  | Shape
  | Value_slots
  | Frame_bound
  | Entry_parameters
  | No_clobber
  | Operand_overlap
  | Call_window
  | Result_run
  | Simultaneous
  | Root_maps

type failure = { invariant : invariant; func : Core_name.func; what : string }
type t = { program : Ssa_ir.program; slots : Slots_ir.program }

exception Broken of failure

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Int_set = Set.Make (Int)
module Int_map = Map.Make (Int)

let invariant_name = function
  | Shape -> "shape"
  | Value_slots -> "value slots"
  | Frame_bound -> "frame bound"
  | Entry_parameters -> "entry parameters"
  | No_clobber -> "no clobber"
  | Operand_overlap -> "operand overlap"
  | Call_window -> "call window"
  | Result_run -> "result run"
  | Simultaneous -> "simultaneous"
  | Root_maps -> "root maps"

(* The function being checked. *)
type fx = {
  layout : Layout.t;
  names : Core_print.names;
  name : Core_name.func;
  role : Ssa_ir.role;
  frame : int;
  blocks : Ssa_ir.block array;
  assigned : Slots_ir.block array;
  instructions : Slots_ir.instruction array array;
  first : int Var_map.t;
      (* the first slot of each value, from [value_slots]; empty while
         Shape and Value_slots run, which read none *)
  before : Var_set.t array array;
      (* live before each instruction; the last entry, before the
         terminator *)
  out : Var_set.t array;  (* live after each terminator *)
}

let fail fx invariant what = raise (Broken { invariant; func = fx.name; what })
let failf fx invariant format = Printf.ksprintf (fail fx invariant) format

(* The core IR's leaves *)

let operand_leaf = Select.operand_leaf

let width fx var = Layout.count fx.layout [ Core_name.var_type var ]
let operand_width fx operand = Layout.count fx.layout [ operand_leaf operand ]

let total_width fx operands =
  Layout.count fx.layout (List.map operand_leaf operands)

let vars operands =
  List.filter_map
    (fun (operand : Core_ir.operand) ->
      match operand with Var var -> Some var | Constant _ -> None)
    operands

(* [operands ~parameters operation]: what [operation] reads, in an
   instruction of the block whose parameters are [parameters], which a
   leave gives. *)
let operands ~parameters (operation : Ssa_ir.operation) =
  match operation with
  | Load_field { subject; constructor = _; field = _ }
  | Read_flat { subject; constructor = _; field = _ } ->
      [ Core_ir.Var subject ]
  | Write_flat { subject; constructor = _; field = _; value } -> [ Core_ir.Var subject; value ]
  | Enter_region { region = _; limit } -> Core_tree.limit_operands limit
  | Leave_region { region = _ } -> List.map (fun var -> Core_ir.Var var) parameters
  | Compute computation -> (
  match computation with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      [ left; right ]
  | Convert { operand; _ } | Reverse_bytes { operand; _ } | Check_field { operand; _ } ->
      [ operand ]
  | Load_window { owner; offset; _ } -> [ owner; offset ]
  | Build build -> Core_ir.build_operands build
  | Build_step step -> Core_ir.build_step_operands step
  | Message_step step -> Core_ir.message_step_operands step
  | Call { arguments; _ } -> arguments
  | Call_value { callee; arguments; _ } -> callee :: arguments
  | Call_with_environment { environment; arguments; _ } -> environment :: arguments
  | Fn { captures; _ } -> captures
  | Construct { payload; _ } -> payload
  | New_ref { contents; _ } -> contents
  | Read_ref { ref; _ } -> [ ref ]
  | Write_ref { ref; value; _ } -> [ ref; value ]
  | New_array { length; initial; placement = _ } -> length :: initial
  | New_zeroed_array { length; _ } -> [ length ]
  | Freeze array -> [ array ]
  | Read_element { indexed; index; addend = _ } -> [ indexed; index ]
  | Write_element { array; index; addend = _; value } -> array :: index :: value
  | Length indexed -> [ indexed ]
  | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ -> [])

(* Liveness, by walking up from each use *)

(* Marks [var] live before instruction [point] of block [label] (before
   its terminator when [point] is its count of instructions), and up from
   there to its definition: through the block, and from the block's start
   into the end of each predecessor, unless it is the block's
   parameter.  A jump's argument is no use of its own: it becomes live
   before the jump only once the parameter it is passed to is live on
   entry to the target, so an argument passed to a dead parameter is
   dead there, and a parameter a loop only passes back to itself stays
   dead.  A terminator's edges and the operands it reads are those its
   [flows] entry gives (Select.flow): what its code can do. *)
let liveness (flows : Select.flow array) (blocks : Ssa_ir.block array) =
  let count = Array.length blocks in
  let instructions =
    Array.map (fun (block : Ssa_ir.block) -> Array.of_list block.instructions) blocks
  in
  let before =
    Array.map
      (fun instructions -> Array.make (Array.length instructions + 1) Var_set.empty)
      instructions
  in
  let out = Array.make count Var_set.empty in
  let predecessors = Array.make count [] in
  Array.iteri
    (fun label (flow : Select.flow) ->
      List.iter
        (fun target -> predecessors.(target) <- label :: predecessors.(target))
        (List.sort_uniq Int.compare flow.targets))
    flows;
  let pending = ref [] in
  let defines label index var =
    List.exists (Core_name.same_var var) instructions.(label).(index).defined
  in
  let before_terminator var label =
    pending := (var, label, Array.length instructions.(label)) :: !pending
  in
  let passed_to label position predecessor =
    match blocks.(predecessor).terminator with
    | (Jump { target; arguments } | Exit { target; arguments }) when target = label ->
        List.iter
          (fun argument -> before_terminator argument predecessor)
          (vars [ List.nth arguments position ])
    | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
    | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        ()
  in
  let enter_block var label =
    match List.find_index (Core_name.same_var var) blocks.(label).parameters with
    | Some position -> List.iter (passed_to label position) predecessors.(label)
    | None ->
        List.iter
          (fun predecessor ->
            if not (Var_set.mem var out.(predecessor)) then begin
              out.(predecessor) <- Var_set.add var out.(predecessor);
              before_terminator var predecessor
            end)
          predecessors.(label)
  in
  let rec up var label point =
    if not (Var_set.mem var before.(label).(point)) then begin
      before.(label).(point) <- Var_set.add var before.(label).(point);
      if point = 0 then enter_block var label
      else if not (defines label (point - 1) var) then up var label (point - 1)
    end
  in
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      Array.iteri
        (fun index (instruction : Ssa_ir.instruction) ->
          List.iter
            (fun var -> pending := (var, label, index) :: !pending)
            (vars (operands ~parameters:block.parameters instruction.operation)))
        instructions.(label);
      match block.terminator with
      | Jump _ | Exit _ -> ()
      | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _
      | Fault _ ->
          List.iter
            (fun var -> before_terminator var label)
            (vars flows.(label).reads))
    blocks;
  while !pending <> [] do
    match !pending with
    | [] -> ()
    | (var, label, point) :: rest ->
        pending := rest;
        up var label point
  done;
  (before, out)

(* Words and contents *)

let words fx var =
  match Var_map.find_opt var fx.first with
  | None -> Int_set.empty
  | Some first ->
      Int_set.of_list (List.init (width fx var) (fun offset -> first + offset))

let set_words fx vars =
  Var_set.fold (fun var words_so_far -> Int_set.union (words fx var) words_so_far) vars
    Int_set.empty

let text_of_words words =
  String.concat ", " (List.map string_of_int (Int_set.elements words))

(* What a slot holds while a placement runs: the word it held before, or
   a word of a constant.  Constants compare as values, never by their
   printed form, which alike-named constructors of two datatypes share. *)
type content = Original of int | Loaded of { constant : Core_ir.constant; word : int }

let same_content a b =
  match (a, b) with
  | Original a, Original b -> a = b
  | Loaded a, Loaded b -> Core_tree.same_constant a.constant b.constant && a.word = b.word
  | Original _, Loaded _ | Loaded _, Original _ -> false

let text_of_content fx = function
  | Original slot -> Printf.sprintf "slot %d" slot
  | Loaded { constant; word } ->
      Printf.sprintf "word %d of %s" word (Core_print.constant fx.names constant)

(* The contents an operand's words must have after a placement. *)
let expected fx (operand : Core_ir.operand) =
  match operand with
  | Var var -> (
      match Var_map.find_opt var fx.first with
      | None -> []
      | Some first -> List.init (width fx var) (fun offset -> Original (first + offset)))
  | Constant constant ->
      List.init (operand_width fx operand) (fun word -> Loaded { constant; word })

(* Runs [moves] one after another, from slots that hold what they are but
   where [holding] says otherwise, and checks that each destination of
   [wanted] then holds its content, and that no slot of [preserve] was
   written. *)
let placement fx what ?(holding = Int_map.empty) ~preserve ~wanted (moves : Slots_ir.move list) =
  let content state slot =
    Option.value (Int_map.find_opt slot state) ~default:(Original slot)
  in
  let state =
    List.fold_left
      (fun state (move : Slots_ir.move) ->
        if Int_set.mem move.destination preserve then
          failf fx Simultaneous "%s write slot %d, live across them" what
            move.destination;
        let value =
          match move.source with
          | Slot slot -> content state slot
          | Constant_word { constant; word } -> Loaded { constant; word }
        in
        Int_map.add move.destination value state)
      holding moves
  in
  List.iter
    (fun (slot, wanted) ->
      let found = content state slot in
      if not (same_content found wanted) then
        failf fx Simultaneous "after %s, slot %d holds %s, not %s" what slot
          (text_of_content fx found) (text_of_content fx wanted))
    wanted

(* The walks *)

let iter_instructions fx visit =
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      List.iteri
        (fun index instruction ->
          visit label index instruction fx.instructions.(label).(index))
        block.instructions)
    fx.blocks

let iter_terminators fx visit =
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      visit label block fx.assigned.(label).terminator)
    fx.blocks

let all_moves fx =
  let moves = ref [] in
  iter_instructions fx (fun _ _ _ (instruction : Slots_ir.instruction) ->
      match instruction with
      | Call { moves = instruction_moves; _ } | Compute { moves = instruction_moves; _ } ->
          moves := instruction_moves @ !moves);
  iter_terminators fx (fun _ _ (terminator : Slots_ir.terminator) ->
      match terminator with
      | Jump { moves = jump_moves }
      | Return { moves = jump_moves; _ }
      | Tail_call { moves = jump_moves; _ } ->
          moves := jump_moves @ !moves
      | Switch _ | Compare_branch _ | Fault -> ());
  !moves

(* The scratch words of every instruction and switch, each with what it
   is of. *)
let all_scratch fx =
  let found = ref [] in
  iter_instructions fx (fun label index _ (instruction : Slots_ir.instruction) ->
      match instruction with
      | Compute { scratch = Some scratch; _ } ->
          found := (Printf.sprintf "instruction %d of block %d" index label, scratch) :: !found
      | Compute { scratch = None; _ } | Call _ -> ());
  iter_terminators fx (fun label _ (terminator : Slots_ir.terminator) ->
      match terminator with
      | Switch { branches = _; scratch = Some scratch } ->
          found := (Printf.sprintf "the switch of block %d" label, scratch) :: !found
      | Compare_branch { scratch = Some scratch } ->
          found := (Printf.sprintf "the branch of block %d" label, scratch) :: !found
      | Switch { branches = _; scratch = None } | Compare_branch { scratch = None }
      | Jump _ | Return _ | Tail_call _ | Fault -> ());
  !found

let scratch_slots (scratch : Slots_ir.scratch option) =
  match scratch with
  | Some { first; words } -> Int_set.of_list (List.init words (fun offset -> first + offset))
  | None -> Int_set.empty

let call_parts computation = Option.map Select.window_operands (Select.call_window computation)

(* Shape *)

(* An allocation's kind names the words it reserves, so a reservation
   missing, extra or of other words breaks the shape. *)
let allocation_kind words = Printf.sprintf "an allocation reserving %d words" words

let instruction_kind layout (instruction : Ssa_ir.instruction) =
  match Select.computation layout instruction.operation with
  | By_convention -> "a call"
  | Selected selection -> (
      match Select.reserved selection with
      | Some words -> allocation_kind words
      | None -> "a computation")

let assigned_kind (instruction : Slots_ir.instruction) =
  match instruction with
  | Compute { reservation = Some { words; _ }; _ } -> allocation_kind words
  | Compute { reservation = None; _ } -> "a computation"
  | Call _ -> "a call"

let terminator_kind (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump _ | Exit _ -> "a jump"
  | Switch _ -> "a switch"
  | Compare_branch _ -> "a branch on a comparison"
  | Return _ -> "a return"
  | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ -> "a tail call"
  | Fault _ -> "a fault"

let assigned_terminator_kind (terminator : Slots_ir.terminator) =
  match terminator with
  | Jump _ -> "a jump"
  | Switch _ -> "a switch"
  | Compare_branch _ -> "a branch on a comparison"
  | Return _ -> "a return"
  | Tail_call _ -> "a tail call"
  | Fault -> "a fault"

let shape_of_block fx label (block : Ssa_ir.block) =
  let assigned = fx.assigned.(label) in
  if List.length block.instructions <> List.length assigned.instructions then
    failf fx Shape "block %d has %d instructions, its slots %d" label
      (List.length block.instructions) (List.length assigned.instructions);
  List.iteri
    (fun index (instruction, slots) ->
      let expected = instruction_kind fx.layout instruction in
      let found = assigned_kind slots in
      if not (String.equal expected found) then
        failf fx Shape "instruction %d of block %d is %s, its slots %s" index label
          expected found;
      let offered =
        match slots with
        | Slots_ir.Call _ | Compute { form = Chosen; _ } -> true
        | Compute { form = Constant_added; _ } ->
            Option.is_some (Select.added_constant instruction.operation)
        | Compute { form = Exchanged; _ } -> (
            match Select.computation fx.layout instruction.operation with
            | Selected selection -> Option.is_some selection.exchange
            | By_convention -> false)
        | Compute { form = Element_copied; _ } -> (
            match Select.computation fx.layout instruction.operation with
            | Selected selection -> Select.accesses_element selection
            | By_convention -> false)
      in
      if not offered then
        failf fx Shape "instruction %d of block %d takes a form its operation does not have" index
          label)
    (List.combine block.instructions assigned.instructions);
  let expected = terminator_kind block.terminator in
  let found = assigned_terminator_kind assigned.terminator in
  if not (String.equal expected found) then
    failf fx Shape "block %d ends in %s, its slots in %s" label expected found

(* Value slots *)

let defined_vars fx =
  let captures = match fx.role with Direct -> [] | Closure { captures } -> captures in
  Array.fold_left
    (fun defined (block : Ssa_ir.block) ->
      let defined = List.rev_append block.parameters defined in
      List.fold_left
        (fun defined (instruction : Ssa_ir.instruction) ->
          List.rev_append instruction.defined defined)
        defined block.instructions)
    captures fx.blocks

(* The first slot of each value, checked to be one for each value of at
   least one word and none for any other. *)
let value_slots fx (values : Slots_ir.value list) =
  let defined = Var_set.of_list (defined_vars fx) in
  let first =
    List.fold_left
      (fun firsts ({ var; first } : Slots_ir.value) ->
        let name = Core_name.var_text var in
        if not (Var_set.mem var defined) then
          failf fx Value_slots "%s has a slot but no definition" name;
        if width fx var = 0 then
          failf fx Value_slots "%s has no words but a slot" name;
        if Var_map.mem var firsts then failf fx Value_slots "%s has two slots" name;
        Var_map.add var first firsts)
      Var_map.empty values
  in
  Var_set.iter
    (fun var ->
      if width fx var > 0 && not (Var_map.mem var first) then
        failf fx Value_slots "%s has no slot" (Core_name.var_text var))
    defined;
  first

(* Frame bound *)

let in_frame fx what first count =
  if first < 0 || first + count > fx.frame then
    failf fx Frame_bound "%s at slot %d over %d slots lies outside the frame of %d"
      what first count fx.frame

(* The words an instruction writes for [result]: from its first slot, as
   many as Slots.written_width says. *)
let written_run fx (instruction : Ssa_ir.instruction) slots result =
  Option.map
    (fun first ->
      ( first,
        Slots.written_width fx.layout
          (Select.assigned fx.layout instruction.operation slots)
          ~defined:instruction.defined result ))
    (Var_map.find_opt result fx.first)

let frame_bound fx (values : Slots_ir.value list) =
  if fx.frame < 1 || fx.frame > Slots.max_frame then
    failf fx Frame_bound "a frame of %d slots" fx.frame;
  List.iter
    (fun ({ var; first } : Slots_ir.value) ->
      in_frame fx (Core_name.var_text var) first (width fx var))
    values;
  List.iter
    (fun (move : Slots_ir.move) ->
      in_frame fx "a move's destination" move.destination 1;
      match move.source with
      | Slot slot -> in_frame fx "a move's source" slot 1
      | Constant_word _ -> ())
    (all_moves fx);
  iter_instructions fx (fun _ _ instruction (slots : Slots_ir.instruction) ->
      List.iter
        (fun result ->
          Option.iter
            (fun (first, words) -> in_frame fx "the words a step writes" first words)
            (written_run fx instruction slots result))
        instruction.defined;
      match (slots, call_parts instruction.operation) with
      | Call { record; _ }, Some arguments ->
          let window =
            max (total_width fx arguments)
              (Layout.count fx.layout (List.map Core_name.var_type instruction.defined))
          in
          in_frame fx "a call's record and window" record (1 + window)
      | (Call _ | Compute _), _ -> ());
  iter_terminators fx (fun _ _ (terminator : Slots_ir.terminator) ->
      match terminator with
      | Return { first; words; _ } | Tail_call { first; words; _ } ->
          in_frame fx "a span" first words
      | Jump _ | Switch _ | Compare_branch _ | Fault -> ());
  List.iter
    (fun (what, ({ first; words } : Slots_ir.scratch)) ->
      in_frame fx ("the scratch words of " ^ what) first words)
    (all_scratch fx)

(* Entry parameters *)

(* Closure code's closure is slot 0, so its own parameters start at 1,
   and each capture it loads from the closure on entry takes no word of
   the closure, the entry's parameters or a capture loaded before it. *)
let entry_parameters fx =
  let closure = match fx.role with Direct -> 0 | Closure _ -> 1 in
  let top =
    List.fold_left
      (fun expected parameter ->
        (match Var_map.find_opt parameter fx.first with
        | Some first when first <> expected ->
            failf fx Entry_parameters "%s is at slot %d, not %d"
              (Core_name.var_text parameter) first expected
        | Some _ | None -> ());
        expected + width fx parameter)
      closure fx.blocks.(0).parameters
  in
  match fx.role with
  | Direct -> ()
  | Closure { captures } ->
      ignore
        (List.fold_left
           (fun taken capture ->
             let slots = words fx capture in
             let clash = Int_set.inter taken slots in
             if not (Int_set.is_empty clash) then
               failf fx Entry_parameters
                 "the capture %s is loaded into slots %s, which the closure, the entry's \
                  parameters or an earlier capture hold"
                 (Core_name.var_text capture) (text_of_words clash);
             Int_set.union taken slots)
           (Int_set.of_list (List.init top Fun.id))
           captures)

(* No clobber: each definition against what is live across it *)

let disjoint_words fx invariant what defined defined_words live =
  let shared = Int_set.inter defined_words (set_words fx live) in
  if not (Int_set.is_empty shared) then
    failf fx invariant "%s %s takes slots %s of a value live there" what
      (Core_name.var_text defined) (text_of_words shared)

let disjoint fx invariant what defined live =
  disjoint_words fx invariant what defined (words fx defined) live

let written fx instruction slots result =
  match written_run fx instruction slots result with
  | None -> Int_set.empty
  | Some (first, words) -> Int_set.of_list (List.init words (fun offset -> first + offset))

(* The words of an instruction's scratch run that hold already what its
   steps read there: they are not written, as long as the steps only read
   the run. *)
let scratch_in_place fx (selection : Select.selection) (scratch : Slots_ir.scratch option) =
  match (selection, scratch) with
  | Selected selection, Some { first; _ } when Select.keeps_scratch selection ->
      List.concat_map (expected fx) selection.scratch
      |> List.mapi (fun offset content -> (first + offset, content))
      |> List.filter_map (fun (slot, content) ->
             match content with
             | Original original when original = slot -> Some slot
             | Original _ | Loaded _ -> None)
      |> Int_set.of_list
  | (Selected _ | By_convention), (Some _ | None) -> Int_set.empty

(* Scratch words take no word of [avoid]. *)
let scratch_clear fx what scratch ~avoid =
  let shared = Int_set.inter (scratch_slots scratch) avoid in
  if not (Int_set.is_empty shared) then
    failf fx No_clobber "the scratch words of %s take slots %s of a value live there" what
      (text_of_words shared)

(* Definitions made together (a block's parameters, an instruction's
   results) are each live across the others. *)
let define_together fx what ~writes defined live =
  ignore
    (List.fold_left
       (fun earlier var ->
         disjoint_words fx No_clobber what var (writes var)
           (Var_set.union live earlier);
         Var_set.add var earlier)
       Var_set.empty defined)

let no_clobber fx =
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      let parameters = Var_set.of_list block.parameters in
      define_together fx "the parameter" ~writes:(words fx) block.parameters
        (Var_set.diff fx.before.(label).(0) parameters))
    fx.blocks;
  iter_instructions fx
    (fun label index (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) ->
      let defined = Var_set.of_list instruction.defined in
      let across = Var_set.diff fx.before.(label).(index + 1) defined in
      define_together fx "the result" ~writes:(written fx instruction slots)
        instruction.defined across;
      match slots with
      | Compute { scratch; _ } ->
          (* The words of an operand that dies are free to the run, which
             is loaded before the steps, unless a step reads them there. *)
          let selection = Select.assigned fx.layout instruction.operation slots in
          let read =
            match selection with
            | Selected selection -> Var_set.of_list (Select.step_values selection)
            | By_convention -> Var_set.empty
          in
          let results =
            List.fold_left
              (fun results result -> Int_set.union results (written fx instruction slots result))
              Int_set.empty instruction.defined
          in
          scratch_clear fx
            (Printf.sprintf "instruction %d of block %d" index label)
            scratch
            ~avoid:
              (Int_set.union results
                 (Int_set.diff
                    (set_words fx (Var_set.union across read))
                    (scratch_in_place fx selection scratch)))
      | Call _ -> ());
  (* What is live before a terminator: what is live after it and what it
     reads. *)
  let clear label (block : Ssa_ir.block) what scratch =
    scratch_clear fx
      (Printf.sprintf "%s of block %d" what label)
      scratch
      ~avoid:(set_words fx fx.before.(label).(List.length block.instructions))
  in
  iter_terminators fx (fun label (block : Ssa_ir.block) (slots : Slots_ir.terminator) ->
      match slots with
      | Switch { branches = _; scratch } -> clear label block "the switch" scratch
      | Compare_branch { scratch } -> clear label block "the branch" scratch
      | Jump _ | Return _ | Tail_call _ | Fault -> ())

(* Operand overlap *)

(* Whether each word of [parameter] is the very word of [subject] that a
   case of [constructor] passes it as payload leaf [field], so the case's
   edge moves nothing into it. *)
let payload_in_place fx ~subject (constructor : Core_ir.constructor) field parameter =
  match
    ( Select.payload_source fx.layout constructor,
      Var_map.find_opt subject fx.first,
      Var_map.find_opt parameter fx.first )
  with
  | Subject_words, Some subject, Some parameter ->
      parameter
      = subject
        + Select.tag_words fx.layout constructor
        + Select.payload_words_before fx.layout constructor field
  | (Subject_words | Fields _), (Some _ | None), (Some _ | None) -> false

let operand_overlap fx =
  iter_instructions fx (fun label index (instruction : Ssa_ir.instruction) slots ->
      let operand_vars =
        Var_set.of_list
          (vars (operands ~parameters:fx.blocks.(label).parameters instruction.operation))
      in
      let live_after = fx.before.(label).(index + 1) in
      (* The result, or the run of several, may start at the first slot of
         its selection's first operand, the two-address form's, where the
         instruction is its last use. *)
      let first =
        match Select.assigned fx.layout instruction.operation slots with
        | Selected selection -> Select.first selection
        | By_convention -> None
      in
      let first_result =
        match instruction.defined with
        | result :: _ -> Var_map.find_opt result fx.first
        | [] -> None
      in
      let operands_apart =
        match first with
        | Some first
          when (not (Var_set.mem first live_after))
               && Option.equal Int.equal first_result (Var_map.find_opt first fx.first) ->
            Var_set.remove first operand_vars
        | Some _ | None -> operand_vars
      in
      (* A call's results come back in its window, and a leave's are
         placed from its operands by its moves alone, as a jump's
         parameters are: no step reads an operand once a result is
         written. *)
      match (call_parts instruction.operation, instruction.operation) with
      | Some _, _ | None, Leave_region _ -> ()
      | None, (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _) ->
          List.iter
            (fun result ->
              disjoint_words fx Operand_overlap "the result" result
                (written fx instruction slots result) operands_apart)
            instruction.defined);
  Array.iter
    (fun (block : Ssa_ir.block) ->
      match block.terminator with
      | Switch { subject = Var subject; cases; _ } ->
          List.iter
            (fun (case : Ssa_ir.case) ->
              match case with
              | Constructor_case { constructor; fields; target } ->
                  List.iter2
                    (fun field parameter ->
                      if not (payload_in_place fx ~subject constructor field parameter) then
                        disjoint fx Operand_overlap "the case parameter" parameter
                          (Var_set.singleton subject))
                    fields fx.blocks.(target).parameters
              | Value_case _ -> ())
            cases
      | Switch { subject = Constant _; _ } | Compare_branch _ | Jump _ | Exit _
      | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          ())
    fx.blocks

(* Call windows *)

let call_window fx =
  iter_instructions fx
    (fun label index (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) ->
      match slots with
      | Compute _ -> ()
      | Call { record; _ } ->
          let across =
            Var_set.diff fx.before.(label).(index + 1)
              (Var_set.of_list instruction.defined)
          in
          let above =
            Int_set.filter (fun slot -> slot >= record) (set_words fx across)
          in
          if not (Int_set.is_empty above) then
            failf fx Call_window
              "slots %s live across the call of instruction %d of block %d are at or \
               above its record slot %d"
              (text_of_words above) index label record;
          ignore
            (List.fold_left
               (fun expected result ->
                 (match Var_map.find_opt result fx.first with
                 | Some first when first <> expected ->
                     failf fx Call_window "the call's result %s is at slot %d, not %d"
                       (Core_name.var_text result) first expected
                 | Some _ | None -> ());
                 expected + width fx result)
               (record + 1) instruction.defined))

(* Result runs *)

let result_run fx =
  iter_instructions fx
    (fun label index (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) ->
      if not (Select.results_fill_span fx.layout instruction) then
        failf fx Result_run
          "the results of instruction %d of block %d are not the words its step writes" index label;
      match (slots, instruction.operation, instruction.defined) with
      | Compute _, (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _), (_ :: _ :: _ as defined) ->
          ignore
            (List.fold_left
               (fun expected result ->
                 match (Var_map.find_opt result fx.first, expected) with
                 | Some first, Some expected when first <> expected ->
                     failf fx Result_run
                       "the result %s of instruction %d of block %d is at slot %d, not %d"
                       (Core_name.var_text result) index label first expected
                 | Some first, (Some _ | None) -> Some (first + width fx result)
                 | None, expected -> expected)
               None defined)
      (* a leave's results each take their own place, as parameters do *)
      | Compute _, Leave_region _, _ | Compute _, _, ([] | [ _ ]) | Call _, _, _ -> ())

(* Simultaneous placements *)

let wanted_from fx first operands =
  List.mapi
    (fun offset content -> (first + offset, content))
    (List.concat_map (expected fx) operands)

let jump_wanted fx target arguments =
  let live = fx.before.(target).(0) in
  List.concat
    (List.map2
       (fun parameter argument ->
         match Var_map.find_opt parameter fx.first with
         | Some first when Var_set.mem parameter live ->
             wanted_from fx first [ argument ]
         | Some _ | None -> [])
       fx.blocks.(target).parameters arguments)

let span fx label what operands first words moves =
  let operand_words = total_width fx operands in
  if words = 0 && first <> 0 then
    failf fx Simultaneous "%s of block %d moves no word from slot %d, not 0" what
      label first;
  if words <> operand_words then
    failf fx Simultaneous "%s of block %d spans %d words for %d" what label words
      operand_words;
  placement fx
    (Printf.sprintf "the moves of %s of block %d" what label)
    ~preserve:(set_words fx fx.out.(label))
    ~wanted:(wanted_from fx first operands)
    moves

(* Scratch words are as many as the selection loads: none, or one run. *)
let scratch_count fx what (scratch : Slots_ir.scratch option) needed =
  let found = match scratch with Some { words; _ } -> words | None -> 0 in
  if found <> needed then
    failf fx Simultaneous "%s has %d scratch words for the %d its selection loads" what found
      needed

(* What a slot that no value lives in holds of the last run of scratch
   words put there: a word of a value or of a constant. *)
type kept = Word_of of { var : Core_name.var; word : int } | Constant_of of { constant : Core_ir.constant; word : int }

let kept_words fx (operand : Core_ir.operand) =
  List.init (operand_width fx operand) (fun word ->
      match operand with
      | Var var -> Word_of { var; word }
      | Constant constant -> Constant_of { constant; word })

(* [kept] after [instruction] has run in [slots]: each word of a scratch
   run that its steps only read stays until its slot is written.  Nothing
   stays past a call, whose callee writes above its record, a collection,
   which moves the objects that no root map names, or the entry or the
   leave of a region. *)
let kept_after fx kept (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) =
  let without written = Int_map.filter (fun slot _ -> not (Int_set.mem slot written)) in
  match (slots, instruction.operation, Select.assigned fx.layout instruction.operation slots) with
  | ( Compute { reservation = None; step_roots = None; moves; scratch; form = _ },
      (Compute _ | Load_field _ | Read_flat _ | Write_flat _), Selected selection ) ->
      let moved = Int_set.of_list (List.map (fun (move : Slots_ir.move) -> move.destination) moves) in
      let run =
        match scratch with
        | Some { first; words = _ } when Select.keeps_scratch selection ->
            List.mapi
              (fun offset word -> (first + offset, word))
              (List.concat_map (kept_words fx) selection.scratch)
        | Some _ | None -> []
      in
      let results =
        List.fold_left
          (fun results result -> Int_set.union results (written fx instruction slots result))
          Int_set.empty instruction.defined
      in
      without (Int_set.union moved (scratch_slots scratch)) kept
      |> Int_map.union (fun _ word _ -> Some word) (Int_map.of_list run)
      |> without results
  | (Compute _ | Call _), (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _),
    (Selected _ | By_convention) ->
      Int_map.empty

(* What [kept] is worth before instruction [index] of block [label]: a word
   of a value that still lives is in that value's slot too. *)
let holding fx label index kept (slots : Slots_ir.instruction) =
  match slots with
  | Compute { reservation = None; _ } ->
      Int_map.filter_map
        (fun _ word ->
          match word with
          | Constant_of { constant; word } -> Some (Loaded { constant; word })
          | Word_of { var; word } when Var_set.mem var fx.before.(label).(index) ->
              Option.map (fun first -> Original (first + word)) (Var_map.find_opt var fx.first)
          | Word_of _ -> None)
        kept
  | Compute { reservation = Some _; _ } | Call _ -> Int_map.empty

(* A computation's moves place its selection's parts at its result's
   place and its scratch constants in its scratch words, as one
   simultaneous assignment that keeps what is live across it and what
   its steps still read. *)
let compute_placement fx label index (instruction : Ssa_ir.instruction)
    (selection : Select.selection) ~holding moves scratch =
  let what = Printf.sprintf "instruction %d of block %d" index label in
  scratch_count fx what scratch
    (match selection with
    | Selected selection -> Select.scratch_words fx.layout selection
    | By_convention -> 0);
  let wanted, read =
    match selection with
    | Selected selection ->
        let part_contents (part : Select.part) =
          List.filteri (fun word _ -> word < part.words) (expected fx part.operand)
        in
        let result_first =
          match instruction.defined with
          | result :: _ -> Var_map.find_opt result fx.first
          | [] -> None
        in
        let first_wanted =
          match result_first with
          | Some first ->
              List.mapi
                (fun offset content -> (first + offset, content))
                (List.concat_map part_contents selection.parts)
          | None -> []
        in
        let scratch_wanted =
          match scratch with
          | Some { first; _ } ->
              wanted_from fx first
                selection.scratch
          | None -> []
        in
        (first_wanted @ scratch_wanted, Var_set.of_list (Select.step_values selection))
    | By_convention -> ([], Var_set.empty)
  in
  let defined = Var_set.of_list instruction.defined in
  placement fx ("the moves of " ^ what) ~holding
    ~preserve:
      (set_words fx (Var_set.union read (Var_set.diff fx.before.(label).(index + 1) defined)))
    ~wanted moves

(* A region's leave loads nothing into scratch words and places each
   parameter at the result it gives where that result is live, as one
   simultaneous assignment that keeps what is live across it. *)
let leave_placement fx label index (instruction : Ssa_ir.instruction) results moves scratch =
  let what = Printf.sprintf "the leave of instruction %d of block %d" index label in
  scratch_count fx what scratch 0;
  let live_after = fx.before.(label).(index + 1) in
  placement fx ("the moves of " ^ what)
    ~preserve:(set_words fx (Var_set.diff live_after (Var_set.of_list instruction.defined)))
    ~wanted:
      (List.concat
         (List.map2
            (fun result operand ->
              match Var_map.find_opt result fx.first with
              | Some first when Var_set.mem result live_after -> wanted_from fx first [ operand ]
              | Some _ | None -> [])
            instruction.defined results))
    moves

let simultaneous fx =
  let kept = ref Int_map.empty in
  iter_instructions fx
    (fun label index (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) ->
      if index = 0 then kept := Int_map.empty;
      let holding = holding fx label index !kept slots in
      kept := kept_after fx !kept instruction slots;
      match (slots, call_parts instruction.operation) with
      | Call { record; moves; _ }, Some arguments ->
          let across =
            Var_set.diff fx.before.(label).(index + 1)
              (Var_set.of_list instruction.defined)
          in
          placement fx
            (Printf.sprintf "the moves of the call of instruction %d of block %d" index
               label)
            ~preserve:(set_words fx across)
            ~wanted:(wanted_from fx (record + 1) arguments)
            moves
      | Compute { moves; scratch; _ }, None -> (
          match instruction.operation with
          | Leave_region { region = _ } ->
              leave_placement fx label index instruction
                (List.map (fun var -> Core_ir.Var var) fx.blocks.(label).parameters)
                moves scratch
          | Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ ->
              compute_placement fx label index instruction
                (Select.assigned fx.layout instruction.operation slots)
                ~holding moves scratch)
      | (Call _ | Compute _), _ -> ());
  iter_terminators fx (fun label (block : Ssa_ir.block) (slots : Slots_ir.terminator) ->
      match (block.terminator, slots) with
      | (Jump { target; arguments } | Exit { target; arguments }), Jump { moves } ->
          placement fx
            (Printf.sprintf "the moves of the jump of block %d" label)
            ~preserve:(set_words fx fx.out.(label))
            ~wanted:(jump_wanted fx target arguments)
            moves
      | Return operands, Return { first; words; moves } ->
          span fx label "the return" operands first words moves
      | (Tail_call _ | Tail_call_with_environment _ | Tail_call_value _), Tail_call { first; words; moves } ->
          span fx label "the tail call"
            (Select.window_operands (Option.get (Select.tail_call_window block.terminator)))
            first words moves
      | Switch { subject; cases; default = _ }, Switch { branches; scratch } ->
          scratch_count fx
            (Printf.sprintf "the switch of block %d" label)
            scratch
            (Select.switch_words branches fx.layout (Select.switch fx.layout subject) cases)
      | Compare_branch { comparison; holds = _; fails = _ }, Compare_branch { scratch } ->
          scratch_count fx
            (Printf.sprintf "the branch of block %d" label)
            scratch
            (total_width fx (Select.branch fx.layout comparison).scratch)
      | ( ( Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _
          | Tail_call_value _ | Fault _ ),
          (Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Fault) ) ->
          ())

(* Root maps *)

let reference_slots fx live =
  Var_set.fold
    (fun var slots ->
      match Var_map.find_opt var fx.first with
      | None -> slots
      | Some first ->
          List.concat
            (List.mapi
               (fun offset (word : Layout.word) ->
                 match word with
                 | Reference | Nullable_reference -> [ first + offset ]
                 | Scalar -> [])
               (Layout.words fx.layout (Core_name.var_type var)))
          @ slots)
    live []
  |> List.sort_uniq Int.compare

let same_map fx what expected found =
  if not (List.equal Int.equal expected found) then
    failf fx Root_maps "the root map of %s is [%s], not [%s]" what
      (String.concat ", " (List.map string_of_int found))
      (String.concat ", " (List.map string_of_int expected))

(* The root map of a step that collects, once the parts are placed: the
   references live across the instruction or read by the steps from their
   own slots, and the reference words of the parts at the result's place.
   The result's own slots hold the parts then, not its value. *)
let step_map fx label index (instruction : Ssa_ir.instruction) selection
    (scratch : Slots_ir.scratch option) =
  let across =
    Var_set.diff fx.before.(label).(index + 1) (Var_set.of_list instruction.defined)
  in
  if not (Select.collects_first selection) then
    failf fx Root_maps "instruction %d of block %d collects in a step after its first" index label;
  let placed =
    match
      ( Select.placed_references fx.layout selection,
        List.filter_map (fun result -> Var_map.find_opt result fx.first) instruction.defined )
    with
    | [], _ -> []
    | offsets, [ first ] -> List.map (fun offset -> first + offset) offsets
    | _ :: _, _ ->
        failf fx Root_maps
          "instruction %d of block %d collects in a step but has no one placed result" index
          label
  in
  let loaded =
    match scratch with
    | Some { first; words = _ } ->
        List.map (fun offset -> first + offset) (Select.scratch_references fx.layout selection)
    | None -> []
  in
  List.sort_uniq Int.compare
    (reference_slots fx (Var_set.union across (Var_set.of_list (Select.step_values selection)))
    @ placed @ loaded)

let root_maps fx =
  iter_instructions fx (fun label index instruction (slots : Slots_ir.instruction) ->
      let what = Printf.sprintf "instruction %d of block %d" index label in
      (match slots with
      | Compute { reservation = None; _ } | Call _ -> ()
      | Compute { reservation = Some { roots; _ }; _ } ->
          same_map fx what (reference_slots fx fx.before.(label).(index)) roots);
      let collects =
        match Select.assigned fx.layout instruction.operation slots with
        | Selected selection when Select.collects selection -> Some selection
        | Selected _ | By_convention -> None
      in
      match (slots, collects) with
      | Compute { step_roots = Some roots; scratch; _ }, Some selection ->
          same_map fx ("the collecting step of " ^ what)
            (step_map fx label index instruction selection scratch)
            roots
      | Compute { step_roots = None; _ }, Some _ ->
          failf fx Root_maps "%s collects in a step but has no root map for it" what
      | Compute { step_roots = Some _; _ }, None ->
          failf fx Root_maps "%s has a root map for a step but none of its steps collects" what
      | Compute { step_roots = None; _ }, None | Call _, (Some _ | None) -> ());
  iter_instructions fx (fun label index _ (slots : Slots_ir.instruction) ->
      match slots with
      | Compute _ -> ()
      | Call { roots; _ } ->
          same_map fx
            (Printf.sprintf "the continuation of instruction %d of block %d" index
               label)
            (reference_slots fx fx.before.(label).(index + 1))
            roots)

(* The function and the program *)

let check_function layout ~constructor_of names (func : Ssa_ir.func) (slots : Slots_ir.func) =
  let blocks = Array.of_list func.blocks in
  let assigned = Array.of_list slots.blocks in
  let parameters target = blocks.(target).Ssa_ir.parameters in
  let flows =
    Array.map
      (fun (block : Ssa_ir.block) ->
        Select.flow layout ~constructor_of ~parameters block.terminator)
      blocks
  in
  let before, out = liveness flows blocks in
  let fx =
    {
      layout;
      names;
      name = func.name;
      role = func.role;
      frame = slots.frame;
      blocks;
      assigned;
      instructions =
        Array.map
          (fun (block : Slots_ir.block) -> Array.of_list block.instructions)
          assigned;
      first = Var_map.empty;
      before;
      out;
    }
  in
  if not (Core_name.same_func func.name slots.name) then
    failf fx Shape "the slots of %s are for %s" (Core_name.func_text func.name)
      (Core_name.func_text slots.name);
  if Array.length blocks <> Array.length assigned then
    failf fx Shape "%d blocks, the slots of %d" (Array.length blocks)
      (Array.length assigned);
  Array.iteri (shape_of_block fx) blocks;
  let fx = { fx with first = value_slots fx slots.values } in
  frame_bound fx slots.values;
  entry_parameters fx;
  no_clobber fx;
  operand_overlap fx;
  call_window fx;
  result_run fx;
  simultaneous fx;
  root_maps fx

let check layout checked (slots : Slots_ir.program) =
  let program = Ssa_check.program checked in
  let names = Core_print.names program.datatypes in
  let constructor_of = Select.object_constructor program.objects in
  let unmatched func what = raise (Broken { invariant = Shape; func; what }) in
  let rec check_all (functions : Ssa_ir.func list) (assigned : Slots_ir.func list) =
    match (functions, assigned) with
    | [], [] -> ()
    | func :: functions, slots :: assigned ->
        check_function layout ~constructor_of names func slots;
        check_all functions assigned
    | func :: _, [] -> unmatched func.name "the function has no slots"
    | [], slots :: _ -> unmatched slots.name "the slots are of no function"
  in
  match check_all program.functions slots.functions with
  | () -> Ok { program; slots }
  | exception Broken failure -> Error failure

let program (t : t) = t.program
let slots (t : t) = t.slots
