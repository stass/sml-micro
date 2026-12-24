(* Load_sinking: field loads at their first use (see the interface).

   Per function: drop the dead parameters and reads of refs; mark each
   instruction with what a load may not pass; then take the blocks a
   constructor case enters, each after those it dominates, find the places of
   each of its parameters' loads and put them there.  An object matched inside
   another's field is so handled first, and the loads from it are then the
   uses of that field. *)

type switch = Sink | Keep_loads

module Var_set = Liveness.Var_set
module Label_set = Set.Make (Int)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

(* What a load may not pass: a point that may collect, where its field is
   [read] below and its object is not [kept], live there for another use; or
   a region's entry or leave, where its field is read below.  [read] follows
   every edge the terminators name, as the places of the loads and the
   dominators do, so a read in code that a known case never lets run counts;
   [kept] follows only the edges the code takes, as the root maps do. *)
type barrier =
  | No_barrier
  | Collects of { read : Var_set.t; kept : Var_set.t }
  | Region_edge of { read : Var_set.t }

type step = { instruction : Ssa_ir.instruction; barrier : barrier }

type block = {
  parameters : Core_name.var list;
  steps : step list;
  terminator : Ssa_ir.terminator;
  place : Place.t;
}

(* Whether [operation] may collect: a call, whose callee may, or a
   selection with a collection point, its reservation's or a step's. *)
let may_collect layout operation =
  match Select.computation layout operation with
  | By_convention -> true
  | Selected selection -> Option.is_some (Select.reserved selection) || Select.collects selection

let barrier layout (operation : Ssa_ir.operation) ~read ~kept =
  match operation with
  | Enter_region _ | Leave_region _ -> Region_edge { read }
  | Compute _ | Load_field _ ->
      if may_collect layout operation then Collects { read; kept } else No_barrier

(* Dead parameters and reads *)

(* The blocks whose parameters are given: the entry's by the function's
   callers, and those of a block an exit enters by the exit. *)
let given_parameters (blocks : Ssa_ir.block array) =
  Array.fold_left
    (fun given (block : Ssa_ir.block) ->
      match block.terminator with
      | Exit { target; _ } -> Label_set.add target given
      | Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
      | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
          given)
    (Label_set.singleton 0) blocks

(* The value that [instruction] gives, and what it is made of, where giving it
   is all that the instruction does: a read of a ref, or an object built in the
   heap.  One built in a region takes some of the region's memory, which a
   program can see run out. *)
let only_gives (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field _ | Enter_region _ | Leave_region _ -> None
  | Compute computation -> (
      match (computation, instruction.defined) with
      | Read_ref { ref; leaf = _ }, [ value ] -> Some (value, [ ref ])
      | Construct { payload; constructor = _; placement = Heap }, [ value ] ->
          Some (value, payload)
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct { placement = Heap | In _; _ }
          | New_ref _ | Read_ref _
          | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
          | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _
          | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ),
          _ ) ->
          None)

(* The values something reads.  A jump's argument is read only where the
   parameter it is passed to is, or is given, and what a value is read from
   or built of only where that value is, so the set grows to its least fixed point, and a parameter
   a loop only passes back to itself is not in it.  It counts a read in code
   that a known case never lets run, which liveness does not: the value must be
   defined there too. *)
let values_read ~given (blocks : Ssa_ir.block array) =
  let passed_to = Hashtbl.create 16 in
  let read = ref Var_set.empty in
  let rec add var =
    if not (Var_set.mem var !read) then begin
      read := Var_set.add var !read;
      List.iter add (Hashtbl.find_all passed_to var)
    end
  in
  (* [operand] is read where [value], which is made of it, is *)
  let add_with value (operand : Core_ir.operand) =
    match operand with
    | Constant _ -> ()
    | Var var ->
        if Var_set.mem value !read then add var else Hashtbl.add passed_to value var
  in
  let pass target parameter argument =
    if Label_set.mem target given then Var_set.iter add (Liveness.var_set [ argument ])
    else add_with parameter argument
  in
  Array.iter
    (fun (block : Ssa_ir.block) ->
      List.iter
        (fun (instruction : Ssa_ir.instruction) ->
          match only_gives instruction with
          | Some (value, operands) -> List.iter (add_with value) operands
          | None ->
              Var_set.iter add
                (Liveness.var_set
                   (Liveness.operands (Place.span instruction.place) ~parameters:block.parameters
                      instruction.operation)))
        block.instructions;
      match block.terminator with
      | Jump { target; arguments } | Exit { target; arguments } ->
          List.iter2 (pass target) blocks.(target).parameters arguments
      | (Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
        | Tail_call_value _ | Fault _) as terminator ->
          Var_set.iter add (Liveness.var_set (Ssa_operands.of_terminator terminator)))
    blocks;
  !read

(* [blocks] without the parameters nothing reads, and what each edge passes
   them, and without the reads of refs and the objects built whose value
   nothing reads. *)
let without_dead_values (blocks : Ssa_ir.block array) =
  let given = given_parameters blocks in
  let read = values_read ~given blocks in
  let kept label parameter = Label_set.mem label given || Var_set.mem parameter read in
  (* of [passed] to [target], what its kept parameters take *)
  let passed target passed =
    List.concat
      (List.map2
         (fun parameter value -> if kept target parameter then [ value ] else [])
         blocks.(target).parameters passed)
  in
  let case (case : Ssa_ir.case) : Ssa_ir.case =
    match case with
    | Constructor_case { constructor; fields; target } ->
        Constructor_case { constructor; fields = passed target fields; target }
    | Value_case _ -> case
  in
  Array.mapi
    (fun label (block : Ssa_ir.block) ->
      let terminator : Ssa_ir.terminator =
        match block.terminator with
        | Jump { target; arguments } -> Jump { target; arguments = passed target arguments }
        | Switch { subject; cases; default } ->
            Switch { subject; cases = List.map case cases; default }
        | ( Compare_branch _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
          | Tail_call_value _ | Fault _ ) as terminator ->
            terminator
      in
      let stays instruction =
        match only_gives instruction with
        | Some (value, _) -> Var_set.mem value read
        | None -> true
      in
      {
        block with
        parameters = List.filter (kept label) block.parameters;
        instructions = List.filter stays block.instructions;
        terminator;
      })
    blocks

(* The function being changed *)

(* [children] are each block's in the dominator tree, whose parents are
   [idom]; [predecessors] the blocks with an edge to it; [looped] every
   block on a cycle, and maybe others; and [read] the
   values read in a block or further on along the edges the terminators
   name, before any load moved.  [readers] are the blocks that may read a
   value now, those of the moved loads among them; and [pinned] the values
   an exit passes, which keep their names. *)
type cx = {
  layout : Layout.t;
  names : Core_name.supply;
  blocks : block array;
  children : int list array;
  idom : int array;
  predecessors : int list array;
  looped : Label_set.t;
  read : Var_set.t array;
  mutable readers : Label_set.t Var_map.t;
  pinned : Var_set.t;
}

let readers cx var = Option.value (Var_map.find_opt var cx.readers) ~default:Label_set.empty

let add_reader label readers var =
  Var_map.update var
    (fun labels -> Some (Label_set.add label (Option.value labels ~default:Label_set.empty)))
    readers

(* The blocks from [label] up the dominator tree to [top], which dominates
   it, or to the entry where [top] does not. *)
let rec chain cx ~top label chained =
  let chained = Label_set.add label chained in
  if label = top || label = 0 then chained else chain cx ~top cx.idom.(label) chained

let reads_operand var (operand : Core_ir.operand) =
  match operand with Var read -> Core_name.same_var read var | Constant _ -> false

let reads var block (step : step) =
  List.exists (reads_operand var)
    (Liveness.operands (Place.span step.instruction.place) ~parameters:block.parameters
       step.instruction.operation)

let terminator_reads var terminator =
  List.exists (reads_operand var) (Ssa_operands.of_terminator terminator)

(* Places *)

(* Where in a block a load goes: before a step or before the terminator. *)
type position = Before of int | Last

type place = { label : int; position : position }

(* What a block and those it dominates need of a field: nothing; its loads
   at these places, each path passing one of them at most once; or one load
   above the block, which stands where no load may. *)
type found = Unread | Placed of place list | Above

(* Where [block] needs [field] of [subject] loaded, if it does: at its
   first read of it, or at the first barrier it may not pass.  A leave is its
   block's first instruction, so what it needs is loaded above the block. *)
let needed ~subject field label block =
  let needs (step : step) =
    reads field block step
    ||
    match step.barrier with
    | No_barrier -> false
    | Collects { read; kept } -> Var_set.mem field read && not (Var_set.mem subject kept)
    | Region_edge { read } -> Var_set.mem field read
  in
  let rec first index = function
    | [] ->
        if terminator_reads field block.terminator then
          Placed [ { label; position = Last } ]
        else Unread
    | step :: rest -> (
        if not (needs step) then first (index + 1) rest
        else
          match step.instruction.operation with
          | Leave_region _ -> Above
          | Compute _ | Load_field _ | Enter_region _ ->
              Placed [ { label; position = Before index } ])
  in
  first 0 block.steps

(* Whether a path from the block of one of [places] comes to the block of
   one, itself included, without entering [top], which dominates them: found
   backward from the places, so only the blocks between [top] and them are
   visited.  Of places none of which meets itself, a path from one to
   another enters no block that dominates both, or it would come back to
   the first, so their nearest one serves as [top]. *)
let meet cx ~top places =
  let labels = Label_set.of_list (List.map (fun place -> place.label) places) in
  let rec visit seen = function
    | [] -> false
    | label :: rest when label = top || Label_set.mem label seen -> visit seen rest
    | label :: rest ->
        Label_set.mem label labels
        || visit (Label_set.add label seen) (List.rev_append cx.predecessors.(label) rest)
  in
  visit Label_set.empty
    (List.concat_map (fun label -> cx.predecessors.(label)) (Label_set.elements labels))

(* The places of [field]'s loads, where the case enters [top].  Places that hold for one child hold for
   the block; those of several are kept apart only where they do not meet,
   and a value an exit passes has one load, since the exit names it. *)
let places cx ~top ~subject field =
  (* The blocks with a read of [field] in one they dominate.  No other is
     looked at but where the field was read further on when no load had
     moved, past a barrier in it that the load may not pass. *)
  let above_reads =
    Label_set.fold (fun label blocks -> chain cx ~top label blocks) (readers cx field) Label_set.empty
  in
  let matters label =
    Label_set.mem label above_reads || Var_set.mem field cx.read.(label)
  in
  let rec from label =
    let here place =
      if label <> top && Label_set.mem label cx.looped && meet cx ~top [ place ] then Above
      else Placed [ place ]
    in
    match needed ~subject field label cx.blocks.(label) with
    | Placed [ place ] -> here place
    | (Placed _ | Above) as found -> found
    | Unread -> (
        let last = { label; position = Last } in
        let below = List.map from (List.filter matters cx.children.(label)) in
        if List.mem Above below then here last
        else
          match List.filter (fun found -> found <> Unread) below with
          | [] -> Unread
          | [ found ] -> found
          | several ->
              let all =
                List.concat_map
                  (function Placed places -> places | Unread | Above -> [])
                  several
              in
              if Var_set.mem field cx.pinned || meet cx ~top:label all then here last else Placed all)
  in
  from top

(* Changes *)

let rec insert index step steps =
  match steps with
  | rest when index = 0 -> step :: rest
  | first :: rest -> first :: insert (index - 1) step rest
  | [] -> Internal_error.unlocated "load sinking placed a load past the end of a block"

(* [field] renamed [copy] in [label] and the blocks it dominates. *)
let rename cx field copy label =
  let operand (operand : Core_ir.operand) : Core_ir.operand =
    if reads_operand field operand then Var copy else operand
  in
  Label_set.iter
    (fun reader ->
      if Label_set.mem label (chain cx ~top:label reader Label_set.empty) then begin
        let block = cx.blocks.(reader) in
        cx.blocks.(reader) <-
          {
            block with
            steps =
              List.map
                (fun step ->
                  { step with instruction = Ssa_operands.instruction operand step.instruction })
                block.steps;
            terminator = Ssa_operands.terminator operand block.terminator;
          };
        cx.readers <- add_reader reader cx.readers copy
      end)
    (readers cx field)

(* The load [operation] of [field] at [place], defining [field] itself where
   it is the [only] one, else a copy. *)
let put cx place ~subject operation field ~only { label; position } =
  let defined =
    if only then field
    else begin
      let copy =
        Core_name.var cx.names (Core_name.var_name field) (Core_name.var_type field)
          (Core_name.var_span field)
      in
      rename cx field copy label;
      copy
    end
  in
  let block = cx.blocks.(label) in
  let index =
    match position with
    | Before index -> index
    | Last -> List.length block.steps
  in
  let load = { instruction = { defined = [ defined ]; operation; place }; barrier = No_barrier } in
  cx.readers <- add_reader label cx.readers subject;
  cx.blocks.(label) <- { block with steps = insert index load block.steps }

(* The loads of the case of [constructor] on [subject], whose edge from a
   block at [place] passes [fields], moved from the edge into its [target]
   and below. *)
let sink cx place ~subject constructor fields target =
  let block = cx.blocks.(target) in
  cx.blocks.(target) <- { block with parameters = [] };
  List.iter2
    (fun field parameter ->
      match places cx ~top:target ~subject parameter with
      | Unread -> ()
      | Placed places ->
          let only = List.compare_length_with places 1 = 0 in
          List.iter
            (put cx place ~subject (Ssa_ir.Load_field { subject; constructor; field }) parameter ~only)
            places
      | Above -> Internal_error.at (Place.span place) "load sinking found no place for a load")
    fields block.parameters

(* The case that alone leads into [target], from [block]. *)
let case_into target (block : block) =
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

(* The block [target] with its loads moved, where one constructor case
   alone enters it, from [from]; and that case's switch as a jump where
   nothing is left of it. *)
let enter cx ~from target =
  let block = cx.blocks.(from) in
  (match case_into target block with
  | Some (subject, constructor, (_ :: _ as fields)) -> (
      match Select.payload_source cx.layout constructor with
      | Fields _ ->
          cx.blocks.(from) <-
            { block with terminator = passing_nothing target block.terminator };
          sink cx block.place ~subject constructor fields target
      | Subject_words -> ())
  | Some (_, _, []) | None -> ());
  let block = cx.blocks.(from) in
  cx.blocks.(from) <- { block with terminator = known_jump cx.layout block.terminator }

(* The blocks on a cycle, and maybe others: those between the ends of each
   edge that does not go forward in [order], a reverse postorder, since
   every cycle has such an edge. *)
let looped predecessors order =
  let place = Array.make (Array.length predecessors) 0 in
  List.iteri (fun index label -> place.(label) <- index) order;
  let rec back ~into looped = function
    | [] -> looped
    | label :: rest when Label_set.mem label looped -> back ~into looped rest
    | label :: rest ->
        let further = if label = into then [] else predecessors.(label) in
        back ~into (Label_set.add label looped) (List.rev_append further rest)
  in
  List.fold_left
    (fun looped into ->
      List.fold_left
        (fun looped from ->
          if place.(from) < place.(into) then looped
          else Label_set.union looped (back ~into Label_set.empty [ from ]))
        looped predecessors.(into))
    Label_set.empty order

(* The blocks that read each value, before any load has moved. *)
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

let func layout names ~constructor_of (func : Ssa_ir.func) =
  let blocks =
    Array.map
      (fun (block : Ssa_ir.block) ->
        { block with terminator = known_jump layout block.terminator })
      (without_dead_values (Array.of_list func.blocks))
  in
  let read = Liveness.of_named_edges blocks in
  let kept = Liveness.of_blocks layout ~constructor_of blocks in
  let successors =
    Array.map (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator) blocks
  in
  let { Dominators.order; idom } = Dominators.of_successors successors in
  let children = Array.make (Array.length blocks) [] in
  List.iter
    (fun label ->
      if label <> 0 then children.(idom.(label)) <- label :: children.(idom.(label)))
    (List.rev order);
  let marked label (block : Ssa_ir.block) =
    {
      parameters = block.parameters;
      steps =
        List.mapi
          (fun index (instruction : Ssa_ir.instruction) ->
            {
              instruction;
              barrier =
                barrier layout instruction.operation ~read:read.after.(label).(index)
                  ~kept:kept.after.(label).(index);
            })
          block.instructions;
      terminator = block.terminator;
      place = block.place;
    }
  in
  let predecessors = Array.make (Array.length blocks) [] in
  Array.iteri
    (fun label targets ->
      List.iter (fun target -> predecessors.(target) <- label :: predecessors.(target)) targets)
    successors;
  let cx =
    {
      layout;
      names;
      blocks = Array.mapi marked blocks;
      children;
      idom;
      predecessors;
      looped = looped predecessors order;
      read = read.entry;
      readers = first_readers blocks;
      pinned = Liveness.passed_by_exits blocks;
    }
  in
  List.iter
    (fun label ->
      (* the entry has the function's callers besides *)
      match predecessors.(label) with
      | [ from ] when label <> 0 -> enter cx ~from label
      | [ _ ] | [] | _ :: _ :: _ -> ())
    (List.rev order);
  let written (block : block) : Ssa_ir.block =
    {
      parameters = block.parameters;
      instructions = List.map (fun step -> step.instruction) block.steps;
      terminator = block.terminator;
      place = block.place;
    }
  in
  { func with blocks = List.map written (Array.to_list cx.blocks) }

let program switch layout names checked =
  match switch with
  | Keep_loads -> Ok checked
  | Sink ->
      let program = Ssa_check.program checked in
      let constructor_of = Select.object_constructor program.objects in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func layout names ~constructor_of) program.functions }
