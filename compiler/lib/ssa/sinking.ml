(* Sinking: work done where a path first needs it (see the interface).

   Per function: leave out what nothing reads (Dead_values); write the fields
   a match binds as loads at the head of its case; then take each block after
   those it dominates and its instructions from the last, find the places of
   each one that may move and put it there (sink_block).  What reads a value
   has so moved before the value does.  The loads that would leave the block
   wait until the others have their places, and go beside a neighbor there. *)

type switch = Sink | Sink_loads | Keep_places

(* What moves: all the work that may, or the loads of matches alone, each to
   its own first need. *)
type moved = All_work | Loads

module Var_set = Liveness.Var_set
module Label_set = Set.Make (Int)
module Label_map = Map.Make (Int)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Func_set = Set.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

(* What work may not pass: a point that may collect, unless all it reads is
   in [kept], live there for another use; or, whatever it reads, a region's
   entry or leave, a build or a step of one, since nothing else may stand
   between the reservation and the seal, and the freezing of an array, after
   which no access may name it as an array.  Loads that move alone read no
   array, and go past a build whole: so each stops at its reserve where a
   step of it, among [in_steps], reads what is loaded, or as at any point
   that may collect. *)
type barrier =
  | No_barrier
  | Collects of { kept : Var_set.t }
  | Opens of { kept : Var_set.t; in_steps : Var_set.t }
  | Closed

(* [moved]: put where it stands by this pass, as part of a run of such steps,
   which keep the order they had. *)
type step = { instruction : Ssa_ir.instruction; barrier : barrier; moved : bool }

type block = {
  parameters : Core_name.var list;
  steps : step list;
  terminator : Ssa_ir.terminator;
  place : Place.t;
}

(* Points that collect *)

(* Whether [operation] may collect: a selection with a collection point, its
   reservation's or a step's, a call through a value, whatever it runs, and a
   call of one of the functions [collecting]. *)
let may_collect layout collecting (operation : Ssa_ir.operation) =
  match operation with
  | Compute (Call { callee; _ } | Call_with_environment { callee; _ }) ->
      Func_set.mem callee collecting
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Call_value _
      | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
      | Freeze _ | Read_element _ | Write_element _ | Length _ | Load_window _ | Reverse_bytes _
      | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _
      | Region_block _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> (
      match Select.computation layout operation with
      | By_convention -> true
      | Selected selection ->
          Option.is_some (Select.reserved selection) || Select.collects selection)

let ends_in_collection collecting (terminator : Ssa_ir.terminator) =
  match terminator with
  | Tail_call { callee; _ } | Tail_call_with_environment { callee; _ } ->
      Func_set.mem callee collecting
  | Tail_call_value _ -> true
  | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Fault _ -> false

(* The functions of [functions] a call of which may collect, themselves or
   through what they call: the least set, grown until it stays. *)
let collecting_functions layout (functions : Ssa_ir.func list) =
  let collects collecting (block : Ssa_ir.block) =
    ends_in_collection collecting block.terminator
    || List.exists
         (fun (instruction : Ssa_ir.instruction) ->
           may_collect layout collecting instruction.operation)
         block.instructions
  in
  let rec grow collecting others =
    let found, others =
      List.partition
        (fun (func : Ssa_ir.func) -> List.exists (collects collecting) func.blocks)
        others
    in
    match found with
    | [] -> collecting
    | _ :: _ ->
        let add collecting (func : Ssa_ir.func) = Func_set.add func.name collecting in
        grow (List.fold_left add collecting found) others
  in
  grow Func_set.empty functions

let barrier layout collecting moved ~in_steps (operation : Ssa_ir.operation) ~kept =
  match operation with
  | Enter_region _ | Leave_region _ -> Closed
  | Compute (Build _ | Build_step _ | Freeze _) when moved = All_work -> Closed
  | Compute (Build_step (Reserve _)) -> Opens { kept; in_steps }
  | Compute (Build_step (Copy _ | Put _ | Seal _)) -> No_barrier
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
      | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Build _
      | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Message_step _ | Match _
      | Decide _ | Region_block _ )
  | Load_field _ | Read_flat _ | Write_flat _ ->
      if may_collect layout collecting operation then Collects { kept } else No_barrier

(* The loads of a match *)

(* The case that alone leads into [target], from [block]. *)
let case_into target (block : Ssa_ir.block) =
  match block.terminator with
  | Switch { subject = Var subject; cases; default = _ } ->
      List.find_map
        (fun (case : Ssa_ir.case) ->
          match case with
          | Constructor_case { constructor; fields; target = into } when into = target ->
              Some (subject, constructor, fields)
          | Constructor_case _ | Value_case _ -> None)
        cases
  | Switch { subject = Constant _; _ }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      None

(* [terminator] with its case into [target] passing nothing. *)
let passing_nothing target (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Switch { subject; cases; default } ->
      let case (case : Ssa_ir.case) : Ssa_ir.case =
        match case with
        | Constructor_case { constructor; fields = _; target = into } when into = target ->
            Constructor_case { constructor; fields = []; target }
        | Constructor_case _ | Value_case _ -> case
      in
      Switch { subject; cases = List.map case cases; default }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      terminator

(* The fields that one case alone passes [target], where one enters it, as
   loads at its head. *)
let load_at_head layout (blocks : Ssa_ir.block array) predecessors target =
  match predecessors.(target) with
  | [ from ] when target <> 0 -> (
      let source = blocks.(from) and block = blocks.(target) in
      match case_into target source with
      | Some (subject, constructor, (_ :: _ as fields)) -> (
          match Select.payload_source layout constructor with
          | Fields _ ->
              let load field parameter : Ssa_ir.instruction =
                {
                  defined = [ parameter ];
                  operation = Load_field { subject; constructor; field };
                  place = source.place;
                }
              in
              blocks.(from) <-
                { source with terminator = passing_nothing target source.terminator };
              blocks.(target) <-
                {
                  block with
                  parameters = [];
                  instructions = List.map2 load fields block.parameters @ block.instructions;
                }
          | Subject_words -> ())
      | Some (_, _, []) | None -> ())
  | [] | [ _ ] | _ :: _ :: _ -> ()

(* A switch on a variable with one way to go and nothing to pass, as a
   jump. *)
let known_jump layout (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Switch { subject = Var _ as subject; cases; default = _ } -> (
      let passes (case : Ssa_ir.case) =
        match case with Constructor_case { fields; _ } -> fields <> [] | Value_case _ -> false
      in
      match (Select.switch layout subject, Liveness.successors terminator) with
      | Static, [ target ] when not (List.exists passes cases) -> Jump { target; arguments = [] }
      | (Static | Branch | Compare _ | Tag _), _ -> terminator)
  | Switch { subject = Constant _; _ }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      terminator

(* Blocks of edges *)

(* [terminator] with [edge] of each block it goes to in that block's place,
   but for those it passes a payload or a region's leaves. *)
let retarget edge (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Jump { target; arguments } -> Jump { target = edge target; arguments }
  | Switch { subject; cases; default } ->
      let case (case : Ssa_ir.case) : Ssa_ir.case =
        match case with
        | Constructor_case { constructor; fields = []; target } ->
            Constructor_case { constructor; fields = []; target = edge target }
        | Constructor_case { fields = _ :: _; _ } -> case
        | Value_case { value; target } -> Value_case { value; target = edge target }
      in
      Switch { subject; cases = List.map case cases; default = Option.map edge default }
  | Compare_branch { comparison; holds; fails } ->
      Compare_branch { comparison; holds = edge holds; fails = edge fails }
  | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      terminator

(* The edges of [blocks]: the blocks each goes to, and those that go to it,
   one for each edge, so that a block two cases of one switch share has two. *)
let edges (blocks : Ssa_ir.block array) =
  let successors =
    Array.map
      (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator)
      blocks
  in
  let predecessors = Array.make (Array.length blocks) [] in
  Array.iteri
    (fun label targets ->
      List.iter (fun target -> predecessors.(target) <- label :: predecessors.(target)) targets)
    successors;
  (successors, predecessors)

(* [blocks] and after them an empty one on each edge that passes nothing from
   a block with several ways to go to a block that others enter: work that
   path alone needs has a place there. *)
let with_edge_blocks (blocks : Ssa_ir.block array) =
  let successors, predecessors = edges blocks in
  let count = Array.length blocks in
  let made = ref [] in
  let split label (block : Ssa_ir.block) =
    let on_edge target =
      if target <> 0 && List.compare_length_with predecessors.(target) 1 <= 0 then target
      else begin
        let edge : Ssa_ir.block =
          {
            parameters = [];
            instructions = [];
            terminator = Jump { target; arguments = [] };
            place = block.place;
          }
        in
        made := edge :: !made;
        count + List.length !made - 1
      end
    in
    match successors.(label) with
    | [] | [ _ ] -> block
    | _ :: _ :: _ -> { block with terminator = retarget on_edge block.terminator }
  in
  let blocks = Array.mapi split blocks in
  Array.append blocks (Array.of_list (List.rev !made))

(* [blocks] without those past the first [count] that nothing was put in. *)
let without_empty_edges count (blocks : Ssa_ir.block array) =
  let past label =
    let block = blocks.(label) in
    match (block.instructions, block.terminator) with
    | [], Jump { target; arguments = [] } when label >= count -> Some target
    | ( _,
        ( Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ) ) ->
        None
  in
  let labels = Array.make (Array.length blocks) 0 in
  let kept = ref 0 in
  Array.iteri
    (fun label _ ->
      labels.(label) <- !kept;
      if Option.is_none (past label) then incr kept)
    blocks;
  let written label = labels.(Option.value (past label) ~default:label) in
  List.filteri (fun label _ -> Option.is_none (past label)) (Array.to_list blocks)
  |> List.map (fun (block : Ssa_ir.block) ->
      { block with terminator = retarget written block.terminator })

(* The function being changed *)

(* [readers] are the blocks that may read a value, [pinned] the values an
   exit passes, which keep their names, and [children] each block's in the
   dominator tree. *)
type cx = {
  names : Core_name.supply;
  blocks : block array;
  successors : int list array;
  predecessors : int list array;
  children : int list array;
  mutable readers : Label_set.t Var_map.t;
  pinned : Var_set.t;
}

let readers cx var = Option.value (Var_map.find_opt var cx.readers) ~default:Label_set.empty

let add_reader label readers var =
  Var_map.update var
    (fun labels -> Some (Label_set.add label (Option.value labels ~default:Label_set.empty)))
    readers

let reads_operand var (operand : Core_ir.operand) =
  match operand with Var read -> Core_name.same_var read var | Constant _ -> false

let reads var block (step : step) =
  List.exists (reads_operand var)
    (Liveness.operands (Place.span step.instruction.place) ~parameters:block.parameters
       step.instruction.operation)

let terminator_reads var terminator =
  List.exists (reads_operand var) (Ssa_operands.of_terminator terminator)

(* What may move *)

(* [result] is what the instruction defines, and [operands] what it reads. *)
type work = { result : Core_name.var; operands : Var_set.t; loads_field : bool }

(* Whether [instruction] cannot fault, reads nothing that a program can
   change, and allocates nothing. *)
let harmless layout collecting (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field _ -> true
  | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> false
  | Compute computation -> (
      match computation with
      | Length _ -> true
      | Construct { placement = Heap; _ } ->
          not (may_collect layout collecting instruction.operation)
      | Construct { placement = In _; _ } -> false
      | Operation _ | Integer_operation _ -> (
          match Number_work.work instruction with
          | Calculation { operation; at; _ } ->
              not (Number_work.faults operation at || Number_work.divides operation)
          | Comparison _ | Conversion _ | Bits _ | Field_check _ | Other -> true)
      | Convert { misfit; _ } -> (
          match misfit with
          | Fault_overflow | Rounded _ -> false
          | Keep_low_bits | Always_fits | Keep_high_word | Same_bits | Nearest_float -> true)
      | Fault _ | Call _ | Call_with_environment _ | Fn _ | Call_value _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
      | Read_element _ | Write_element _ | Load_window _ | Reverse_bytes _ | Check_field _
      | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
          false)

let work layout collecting ~parameters (instruction : Ssa_ir.instruction) =
  match instruction.defined with
  | [ result ] when harmless layout collecting instruction ->
      let operands =
        Liveness.operands (Place.span instruction.place) ~parameters instruction.operation
      in
      let loads_field =
        match instruction.operation with
        | Load_field _ -> true
        | Compute _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> false
      in
      Some { result; operands = Liveness.var_set operands; loads_field }
  | [] | [ _ ] | _ :: _ :: _ -> None

(* Places *)

(* The first step of [block] from the one at [from] on that [work], whose
   result is read there or further on, may not pass, by its index: one that
   reads the result, or a barrier.  The count of the steps stands for the
   terminator. *)
let stop work block ~from =
  let stops step =
    reads work.result block step
    ||
    match step.barrier with
    | No_barrier -> false
    | Closed -> true
    | Opens { kept; in_steps } ->
        Var_set.mem work.result in_steps || not (Var_set.subset work.operands kept)
    | Collects { kept } -> not (Var_set.subset work.operands kept)
  in
  let rec first index = function
    | step :: rest -> if index >= from && stops step then Some index else first (index + 1) rest
    | [] -> (
        match block.terminator with
        | Exit _ -> Some index
        | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
            if terminator_reads work.result block.terminator then Some index else None)
  in
  first 0 block.steps

(* The blocks that [var], defined in [home], is live on entry to, but for
   [home] itself. *)
let live_blocks cx ~home var =
  let rec visit live = function
    | [] -> live
    | label :: rest when label = home || Label_set.mem label live -> visit live rest
    | label :: rest ->
        visit (Label_set.add label live) (List.rev_append cx.predecessors.(label) rest)
  in
  visit Label_set.empty (Label_set.elements (readers cx var))

(* Where work leaves its block [home] for: [places], a block and the step it
   goes before, of which each path from [home] meets at most one before it
   comes back; [past], the blocks the result is live on entry to and the work
   is done before; and [spared], whether a path meets none. *)
type route = { places : int Label_map.t; past : Label_set.t; spared : bool }

(* The work is [awaited] at the entry of a live block where it can be passed
   on from the end of every block that leads there: the greatest set.  So a
   block in a loop that [home] is not in is awaited only where the whole loop
   passes the work on, and none moves into a loop. *)
let route cx ~home work =
  let live = live_blocks cx ~home work.result in
  let stops =
    Label_set.fold
      (fun label stops -> Label_map.add label (stop work cx.blocks.(label) ~from:0) stops)
      live Label_map.empty
  in
  let reaches_end awaited label =
    label = home || (Label_set.mem label awaited && Option.is_none (Label_map.find label stops))
  in
  (* whether each way on from [label] that needs the work still awaits it *)
  let passes_on awaited label =
    List.for_all
      (fun next -> Label_set.mem next awaited || not (Label_set.mem next live))
      cx.successors.(label)
  in
  let rec settle awaited =
    (* the blocks that pass the work on along their every edge that needs it *)
    let passing =
      Label_set.filter
        (fun label ->
          reaches_end awaited label
          && (List.compare_length_with cx.successors.(label) 1 = 0 || passes_on awaited label))
        (Label_set.add home awaited)
    in
    let still =
      Label_set.filter
        (fun label ->
          List.for_all (fun from -> Label_set.mem from passing) cx.predecessors.(label))
        awaited
    in
    if Label_set.equal still awaited then awaited else settle still
  in
  let awaited = settle live in
  let ends = Label_set.filter (reaches_end awaited) (Label_set.add home awaited) in
  let at_end = Label_set.filter (fun label -> not (passes_on awaited label)) ends in
  let places =
    Label_set.fold
      (fun label places -> Label_map.add label (List.length cx.blocks.(label).steps) places)
      at_end
      (Label_map.filter_map
         (fun label stop -> if Label_set.mem label awaited then stop else None)
         stops)
  in
  let spared =
    Label_set.exists
      (fun label -> List.exists (fun next -> not (Label_set.mem next live)) cx.successors.(label))
      (Label_set.diff ends at_end)
  in
  { places; past = Label_set.diff live awaited; spared }

(* The children of each block in the dominator tree of [successors]. *)
let dominated successors =
  let { Dominators.idom; order = _ } = Dominators.of_successors successors in
  let children = Array.make (Array.length successors) [] in
  Array.iteri
    (fun label above -> if label <> 0 && above >= 0 then children.(above) <- label :: children.(above))
    idom;
  children

(* Whether a path from one of [labels] comes to one, itself included,
   without entering [home], which dominates them. *)
let meet cx ~home labels =
  let ends = Label_set.of_list labels in
  let rec visit seen = function
    | [] -> false
    | label :: rest when label = home || Label_set.mem label seen -> visit seen rest
    | label :: rest ->
        Label_set.mem label ends
        || visit (Label_set.add label seen) (List.rev_append cx.predecessors.(label) rest)
  in
  visit Label_set.empty (List.concat_map (fun label -> cx.predecessors.(label)) labels)

(* What a block and those it dominates need: nothing; the work at these
   places, which no path meets two of; or the work above the block. *)
type found = Unread | Placed of int Label_map.t | Above

(* The [route] of a load that moves alone, where its places never meet: no
   block takes it as a parameter, so the loads hold no more than on the edge
   of their match.  Where places would meet, or an exit passes the result,
   one place does, at the end of the nearest block that dominates them.  None
   is in a loop that [home] is not in, or before a region's leave, which is
   the first step of its block. *)
let route_apart cx ~home work =
  let live = live_blocks cx ~home work.result in
  let leaves_first label =
    match cx.blocks.(label).steps with
    | { instruction = { operation = Leave_region _; _ }; _ } :: _ -> true
    | { instruction = { operation = Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _; _ }; _ } :: _ | [] ->
        false
  in
  let here label at =
    if label <> home && meet cx ~home [ label ] then Above
    else Placed (Label_map.singleton label at)
  in
  let rec from label =
    match if label = home then None else stop work cx.blocks.(label) ~from:0 with
    | Some 0 when leaves_first label -> Above
    | Some at -> here label at
    | None -> (
        let last () = here label (List.length cx.blocks.(label).steps) in
        let below =
          List.filter (fun child -> Label_set.mem child live) cx.children.(label)
          |> List.map from
        in
        let places = List.filter_map (function Placed places -> Some places | Unread | Above -> None) below in
        if List.mem Above below then last ()
        else
          match places with
          | [] -> Unread
          | [ found ] -> Placed found
          | _ :: _ :: _ ->
              let all =
                List.fold_left (Label_map.union (fun _ at _ -> Some at)) Label_map.empty places
              in
              let labels = List.map fst (Label_map.bindings all) in
              if Var_set.mem work.result cx.pinned || meet cx ~home:label labels then last ()
              else Placed all)
  in
  let places = match from home with Placed places -> places | Unread | Above -> Label_map.empty in
  let rec under past label =
    List.fold_left
      (fun past child -> if Label_set.mem child live then under (Label_set.add child past) child else past)
      past cx.children.(label)
  in
  let past = Label_map.fold (fun label _ past -> under past label) places Label_set.empty in
  { places; past; spared = true }

(* Names *)

(* The name of a result at the entry of a block past its places: that of the
   one place it comes from, or a parameter of the block, where several
   meet. *)
type name = Passed of Core_name.var | Met of Core_name.var

let name_of = function Passed var | Met var -> var

(* The names at the entry of the blocks of [past], where [named] are those
   the places define, or none where a block that several meet in is entered by
   an edge that can pass it nothing.  A block's name is that of the blocks
   before it as far as they are known, until it takes a parameter, which it
   keeps, so this ends. *)
let names_past cx ~copy named past =
  let takes label =
    label <> 0
    && List.for_all
         (fun from ->
           match cx.blocks.(from).terminator with
           | Jump _ -> true
           | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
           | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
               false)
         cx.predecessors.(label)
  in
  let at_end names label =
    match Label_map.find_opt label named with
    | Some _ as name -> name
    | None -> Option.map name_of (Label_map.find_opt label names)
  in
  let visit label (names, changed) =
    let before = Label_map.find_opt label names in
    let same var =
      match before with
      | Some (Passed known) -> Core_name.same_var known var
      | Some (Met _) | None -> false
    in
    match (before, List.filter_map (at_end names) cx.predecessors.(label)) with
    | Some (Met _), _ | _, [] -> (names, changed)
    | (Some (Passed _) | None), first :: rest ->
        if not (List.for_all (Core_name.same_var first) rest) then
          (Label_map.add label (Met (copy ())) names, true)
        else if same first then (names, changed)
        else (Label_map.add label (Passed first) names, true)
  in
  let rec settle names =
    let names, changed = Label_set.fold visit past (names, false) in
    if changed then settle names else names
  in
  let names = settle Label_map.empty in
  let refused label = function Met _ -> not (takes label) | Passed _ -> false in
  if Label_map.exists refused names then None else Some names

(* [block] with [name] read for [result], where it reads it. *)
let renamed ~result name block =
  let operand (operand : Core_ir.operand) : Core_ir.operand =
    if reads_operand result operand then Var name else operand
  in
  {
    block with
    steps =
      List.map
        (fun step -> { step with instruction = Ssa_operands.instruction operand step.instruction })
        block.steps;
    terminator = Ssa_operands.terminator operand block.terminator;
  }

(* Changes *)

(* [step] put before the one at [index] of [steps], and before those that this
   pass put right there. *)
let insert index step steps =
  let rec split before index steps =
    match steps with
    | next :: rest when index > 0 -> split (next :: before) (index - 1) rest
    | [] | _ :: _ -> (before, steps)
  in
  let rec back before after =
    match before with
    | last :: before when last.moved -> back before (last :: after)
    | [] | _ :: _ -> List.rev_append before ({ step with moved = true } :: after)
  in
  let before, after = split [] index steps in
  back before after

let without index steps = List.filteri (fun at _ -> at <> index) steps

(* [step] moved out of [home], where it is the one at [index], to [places],
   each defining the name that [named] gives it there, and the uses of its
   result renamed by those and by [names]. *)
let move cx ~home index step work { places; past; spared = _ } named names =
  let block = cx.blocks.(home) in
  cx.blocks.(home) <- { block with steps = without index block.steps };
  let reading = readers cx work.result in
  let passes_to label name =
    let block = cx.blocks.(label) in
    match block.terminator with
    | Jump { target; arguments } when Label_set.mem target past -> (
        match Label_map.find_opt target names with
        | Some (Met _) ->
            cx.readers <- add_reader label cx.readers name;
            let arguments = arguments @ [ Core_ir.Var name ] in
            cx.blocks.(label) <- { block with terminator = Jump { target; arguments } }
        | Some (Passed _) | None -> ())
    | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
    | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
        ()
  in
  let rename label name =
    if Label_set.mem label reading then begin
      cx.readers <- add_reader label cx.readers name;
      cx.blocks.(label) <- renamed ~result:work.result name cx.blocks.(label)
    end;
    passes_to label name
  in
  Label_map.iter
    (fun label name ->
      (match name with
      | Met parameter ->
          let block = cx.blocks.(label) in
          cx.blocks.(label) <- { block with parameters = block.parameters @ [ parameter ] }
      | Passed _ -> ());
      rename label (name_of name))
    names;
  Label_map.iter
    (fun label at ->
      let name = Label_map.find label named in
      rename label name;
      let instruction = { step.instruction with defined = [ name ] } in
      let block = cx.blocks.(label) in
      cx.blocks.(label) <- { block with steps = insert at { step with instruction } block.steps };
      cx.readers <-
        Var_set.fold (fun var readers -> add_reader label readers var) work.operands cx.readers)
    places

(* The most places that take one piece of work, each a copy of its code: a
   switch of many arms that all read it does it above them. *)
let most_places = 4

(* Whether anything still reads [var]. *)
let is_read cx var =
  Label_set.exists
    (fun label ->
      let block = cx.blocks.(label) in
      List.exists (reads var block) block.steps || terminator_reads var block.terminator)
    (readers cx var)

(* Whether the [work] of the step at [index] of [home] is needed, and first
   past the end of [home]. *)
let leaves cx ~home index work =
  is_read cx work.result && Option.is_none (stop work cx.blocks.(home) ~from:(index + 1))

(* [step], at [index] of [home], put where its [work] is first needed. *)
let sink cx moved ~home index step work =
  let block = cx.blocks.(home) in
  let copy () =
    let var = work.result in
    Core_name.var cx.names (Core_name.var_name var) (Core_name.var_type var)
      (Core_name.var_span var)
  in
  if not (is_read cx work.result) then
    cx.blocks.(home) <- { block with steps = without index block.steps }
  else
    match stop work block ~from:(index + 1) with
    | Some at ->
        if work.loads_field then
          cx.blocks.(home) <-
            { block with steps = insert (at - 1) step (without index block.steps) }
    | None -> (
        let ({ places; past; spared } as route) =
          match moved with
          | All_work -> route cx ~home work
          | Loads -> route_apart cx ~home work
        in
        let copies = Label_map.cardinal places in
        let several =
          moved = Loads
          || (spared || work.loads_field)
             && copies <= most_places
             && not (Var_set.mem work.result cx.pinned)
        in
        if copies = 0 || Label_map.mem home places then ()
        else if copies = 1 then
          let named = Label_map.map (fun _ -> work.result) places in
          move cx ~home index step work route named Label_map.empty
        else if several then
          let named = Label_map.map (fun _ -> copy ()) places in
          match names_past cx ~copy named past with
          | Some names -> move cx ~home index step work route named names
          | None -> ())

(* Fields together *)

(* The most words that one step loads. *)
let most_together = 3

(* A load of a field that leaves the block of its match, and the words it
   loads. *)
type leaving = { load : step; work : work; words : int }

(* Whether [step] loads the field [away] places after the one [other] loads,
   of the same object. *)
let loads_field_away away other step =
  match (other.instruction.operation, step.instruction.operation) with
  | ( Load_field { subject; constructor; field },
      Load_field { subject = from; constructor = built_by; field = at } ) ->
      Core_name.same_var subject from
      && Core_tree.compare_constructor constructor built_by = 0
      && at = field + away
  | (Load_field _ | Read_flat _ | Write_flat _ | Compute _ | Enter_region _ | Leave_region _), _ -> false

(* [step], which stays in its block and loads [words] words, among those of
   [leaving] that load the fields right before and after its own, up to
   [most_together] words in all; and those that still leave. *)
let with_neighbors step ~words leaving =
  let rec onward away words leaving =
    match List.partition (fun { load; _ } -> loads_field_away away step load) leaving with
    | [ next ], others when words + next.words <= most_together ->
        let run, words, leaving = onward (away + Int.compare away 0) (words + next.words) others in
        (next.load :: run, words, leaving)
    | ([] | _ :: _), _ -> ([], words, leaving)
  in
  let after, words, leaving = onward 1 words leaving in
  let before, _, leaving = onward (-1) words leaving in
  (List.rev_append before (step :: after), leaving)

(* The work of [home] put where it is first needed, the last first.  A load
   that would leave the block goes instead beside one of a neighboring field
   that stays: where the two have neighboring slots one step loads both, and
   the path that does not need it pays nothing for it. *)
let sink_block layout collecting moved cx home =
  let { parameters; steps; _ } = cx.blocks.(home) in
  let work step =
    match (moved, work layout collecting ~parameters step.instruction) with
    | Loads, Some { loads_field = false; _ } -> None
    | (All_work | Loads), work -> work
  in
  let words { result; _ } = Layout.count layout [ Core_name.var_type result ] in
  let sink_first leaving (index, step) =
    match work step with
    | Some work when moved = All_work && work.loads_field && leaves cx ~home index work ->
        { load = step; work; words = words work } :: leaving
    | Some work ->
        sink cx moved ~home index step work;
        leaving
    | None -> leaving
  in
  let last_first = List.rev (List.mapi (fun at step -> (at, step)) steps) in
  let leaving = List.fold_left sink_first [] last_first in
  if leaving <> [] then begin
    let block = cx.blocks.(home) in
    (* the loads of a match stand first in their block and read an object
       that an earlier block has, so those that leave can stand first *)
    let waits step =
      List.exists
        (fun { work; _ } -> List.exists (Core_name.same_var work.result) step.instruction.defined)
        leaving
    in
    let beside step (steps, leaving) =
      match work step with
      | Some work when work.loads_field ->
          let run, leaving = with_neighbors step ~words:(words work) leaving in
          (run @ steps, leaving)
      | Some _ | None -> (step :: steps, leaving)
    in
    let staying, leaving =
      List.fold_right beside (List.filter (fun step -> not (waits step)) block.steps) ([], leaving)
    in
    cx.blocks.(home) <-
      { block with steps = List.map (fun { load; _ } -> load) leaving @ staying };
    List.iteri
      (fun back { load; work; words = _ } ->
        sink cx moved ~home (List.length leaving - 1 - back) load work)
      (List.rev leaving)
  end

(* The blocks that read each value, before any work has moved. *)
let first_readers (blocks : Ssa_ir.block array) =
  let readers = ref Var_map.empty in
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      let add operands =
        Var_set.iter
          (fun var -> readers := add_reader label !readers var)
          (Liveness.var_set operands)
      in
      List.iter
        (fun (instruction : Ssa_ir.instruction) ->
          add
            (Liveness.operands (Place.span instruction.place) ~parameters:block.parameters
               instruction.operation))
        block.instructions;
      add (Ssa_operands.of_terminator block.terminator))
    blocks;
  !readers

(* What the steps of builds read. *)
let read_in_build_steps (blocks : Ssa_ir.block array) =
  let add (block : Ssa_ir.block) read (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Compute (Build_step _) ->
        Var_set.union read
          (Liveness.var_set
             (Liveness.operands (Place.span instruction.place) ~parameters:block.parameters
                instruction.operation))
    | Compute
        ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
        | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
        | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
        | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _
        | Message_step _ | Match _ | Decide _ | Region_block _ )
    | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
        read
  in
  Array.fold_left
    (fun read (block : Ssa_ir.block) -> List.fold_left (add block) read block.instructions)
    Var_set.empty blocks

let func layout names collecting moved ~constructor_of (func : Ssa_ir.func) =
  let blocks = Dead_values.left_out (Array.of_list func.blocks) in
  let _, predecessors = edges blocks in
  Array.iteri (fun target _ -> load_at_head layout blocks predecessors target) blocks;
  let count = Array.length blocks in
  let blocks =
    with_edge_blocks
      (Array.map
         (fun (block : Ssa_ir.block) ->
           { block with terminator = known_jump layout block.terminator })
         blocks)
  in
  let live = Liveness.of_blocks layout ~constructor_of blocks in
  let in_steps = read_in_build_steps blocks in
  let marked label (block : Ssa_ir.block) =
    {
      parameters = block.parameters;
      steps =
        List.mapi
          (fun index (instruction : Ssa_ir.instruction) ->
            let kept = live.after.(label).(index) in
            {
              instruction;
              barrier = barrier layout collecting moved ~in_steps instruction.operation ~kept;
              moved = false;
            })
          block.instructions;
      terminator = block.terminator;
      place = block.place;
    }
  in
  let successors, predecessors = edges blocks in
  let cx =
    {
      names;
      blocks = Array.mapi marked blocks;
      successors;
      predecessors;
      children = dominated successors;
      readers = first_readers blocks;
      pinned = Liveness.passed_by_exits blocks;
    }
  in
  List.iter (sink_block layout collecting moved cx) (List.rev (Liveness.reverse_postorder blocks));
  let written (block : block) : Ssa_ir.block =
    {
      parameters = block.parameters;
      instructions = List.map (fun step -> step.instruction) block.steps;
      terminator = block.terminator;
      place = block.place;
    }
  in
  let blocks = without_empty_edges count (Array.map written cx.blocks) in
  { func with blocks = Trivial_parameters.removed blocks }

let program switch layout names checked =
  let moving moved =
    let program = Ssa_check.program checked in
    let constructor_of = Select.object_constructor program.objects in
    let collecting = collecting_functions layout program.functions in
    Ssa_check.check (Ssa_check.captures_held checked)
      {
        program with
        functions = List.map (func layout names collecting moved ~constructor_of) program.functions;
      }
  in
  match switch with
  | Keep_places -> Ok checked
  | Sink -> moving All_work
  | Sink_loads -> moving Loads
