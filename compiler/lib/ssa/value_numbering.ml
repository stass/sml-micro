(* Value_numbering: values the program has already (see the interface).

   Per function, over its blocks in the dominator tree, a parent before its
   children: what holds at the end of a block holds at the entry of each block
   it dominates, but for what was read from places that a path between them may
   write.  A value left out is renamed the one found for it as the walk goes,
   so an operand is compared by the value it stands for. *)

type switch = Reuse_values | Compute_again

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Liveness.Var_set
module Label_set = Set.Make (Int)

(* The first variable a computation reads, or none where it reads constants
   alone: what it is looked up by. *)
module Key_map = Map.Make (struct
  type t = Core_name.var option

  let compare = Option.compare Core_name.compare_var
end)

(* A computation that has run, and what it gave: the result leaves of a pure
   one, or what a place holds. *)
type found = { computation : Core_ir.computation; values : Core_ir.operand list }

(* What a case above says of a value it switched on, or the construction above
   of the value it built. *)
type settled =
  | Equal_to of Core_ir.constant
  | Built_by of { constructor : Core_ir.constructor; fields : (int * Core_ir.operand) list }
      (* and the payload leaves read from it so far, or built into it, by their
         number *)

(* What holds at a place: [pure] and [held], the computations found, the
   reads of refs and arrays apart from the others; and the values settled. *)
type facts = {
  pure : found list Key_map.t;
  held : found list Key_map.t;
  settled : settled Var_map.t;
}

let nothing = { pure = Key_map.empty; held = Key_map.empty; settled = Var_map.empty }

(* Where a value that is read once is wanted in a slot of the reader's choice:
   passed on, or beside the array or vector it is the index into. *)
type wanted = Passed | Index_into of Core_ir.operand

type cx = {
  written : Written_places.functions;
  blocks : Ssa_ir.block array;
  children : int list array;
  idom : int array;
  predecessors : int list array;
  writes : Written_places.t array;  (* of each block's instructions *)
  pinned : Var_set.t;  (* what an exit passes, which keeps its name *)
  mutable wanted : wanted Var_map.t;
  mutable renamed : Core_ir.operand Var_map.t;
}

let resolve cx (operand : Core_ir.operand) =
  match operand with
  | Var var -> Option.value (Var_map.find_opt var cx.renamed) ~default:operand
  | Constant _ -> operand

let vars = List.map (fun var -> Core_ir.Var var)

(* The same computation, of two that the pass keeps: any other is the same as
   none. *)
let same_computation (a : Core_ir.computation) (b : Core_ir.computation) =
  let same = Core_tree.same_operand in
  match (a, b) with
  | Operation a, Operation b ->
      a.operation = b.operation
      && Core_type.compare a.at b.at = 0
      && same a.left b.left && same a.right b.right
  | Integer_operation a, Integer_operation b ->
      a.operation = b.operation && a.at = b.at && same a.left b.left && same a.right b.right
  | Convert a, Convert b ->
      Core_type.compare a.from b.from = 0
      && Core_type.compare a.into b.into = 0
      && a.misfit = b.misfit && same a.operand b.operand
  | Read_ref a, Read_ref b -> a.leaf = b.leaf && same a.ref b.ref
  | Read_element a, Read_element b -> same a.indexed b.indexed && same a.index b.index && a.addend = b.addend
  | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
      | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
      | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ),
      _ ) ->
      false

let first_variable operands =
  List.find_map
    (fun (operand : Core_ir.operand) ->
      match operand with Var var -> Some var | Constant _ -> None)
    operands

let find found key computation =
  List.find_opt
    (fun found -> same_computation found.computation computation)
    (Option.value (Key_map.find_opt key found) ~default:[])

let add found key computation values =
  Key_map.update key
    (fun others -> Some ({ computation; values } :: Option.value others ~default:[]))
    found

(* [held] without what [places] may have changed. *)
let unwritten functions places held =
  Key_map.filter_map
    (fun _ found ->
      match
        List.filter (fun found -> not (Written_places.holds functions places found.computation)) found
      with
      | [] -> None
      | kept -> Some kept)
    held

(* Uses *)

(* Where each value of [func] that is read once is wanted, if a reader wants
   it in a slot of its choice. *)
let wanted (func : Ssa_ir.func) =
  let read_once = Switch_folding.read_once func in
  let want place wanted (operand : Core_ir.operand) =
    match operand with
    | Var var when read_once var -> Var_map.add var place wanted
    | Var _ | Constant _ -> wanted
  in
  let of_computation wanted (computation : Core_ir.computation) =
    match computation with
    | Call { arguments = passed; _ }
    | Call_with_environment { arguments = passed; _ }
    | Call_value { arguments = passed; _ }
    | Construct { payload = passed; _ }
    | New_ref { contents = passed; _ } ->
        List.fold_left (want Passed) wanted passed
    | Read_element { indexed; index; addend = _ } | Write_element { array = indexed; index; addend = _; value = _ } ->
        want (Index_into indexed) wanted index
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Read_ref _ | Write_ref _
    | New_array _ | New_zeroed_array _ | Freeze _ | Length _ | Load_window _ | Reverse_bytes _
    | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _
    | Region_block _ | Scoped_call _ ->
        wanted
  in
  let of_terminator wanted (terminator : Ssa_ir.terminator) =
    match terminator with
    | Jump { target = _; arguments = passed }
    | Return passed
    | Tail_call { callee = _; arguments = passed }
    | Tail_call_with_environment { callee = _; environment = _; arguments = passed }
    | Tail_call_value { callee = _; arguments = passed } ->
        List.fold_left (want Passed) wanted passed
    | Exit _ | Switch _ | Compare_branch _ | Fault _ -> wanted
  in
  List.fold_left
    (fun wanted (block : Ssa_ir.block) ->
      of_terminator
        (List.fold_left
           (fun wanted (instruction : Ssa_ir.instruction) ->
             match instruction.operation with
             | Compute computation -> of_computation wanted computation
             | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> wanted)
           wanted block.instructions)
        block.terminator)
    Var_map.empty func.blocks

(* Whether [found] and its repeat [defined] are each only wanted in a slot of
   their reader's choice, not the same one. *)
let wanted_apart cx (found : Core_ir.operand) defined =
  let at var = Var_map.find_opt var cx.wanted in
  match found with
  | Constant _ -> false
  | Var found -> (
      match (at found, at defined) with
      | Some (Index_into a), Some (Index_into b) ->
          not (Core_tree.same_operand (resolve cx a) (resolve cx b))
      | Some (Passed | Index_into _), Some (Passed | Index_into _) -> true
      | None, _ | _, None -> false)

(* Whether [found], what [computation] gave before, costs less than computing
   it again as [defined].  A comparison is the step of the branch on it, so its
   result is worth keeping only where a case above settles it. *)
let worth_reuse cx facts (computation : Core_ir.computation) found defined =
  match computation with
  | Operation { operation = Ordering _ | Equality _; _ } ->
      List.for_all
        (fun (value : Core_ir.operand) ->
          match value with
          | Var var -> Var_map.mem var facts.settled
          | Constant _ -> true)
        found.values
  | Operation { operation = Arithmetic _; _ } | Integer_operation _ | Convert _ | Fault _
  | Call _ | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _
  | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
  | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _
  | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
      not (List.for_all2 (wanted_apart cx) found.values defined)

(* Rewriting *)

let pinned cx defined = List.exists (fun var -> Var_set.mem var cx.pinned) defined

(* [defined] stand for [values] from here on, which more than their one reader
   then read. *)
let rename cx defined values =
  List.iter2
    (fun var (value : Core_ir.operand) ->
      cx.renamed <- Var_map.add var value cx.renamed;
      match value with
      | Var value -> cx.wanted <- Var_map.remove value cx.wanted
      | Constant _ -> ())
    defined values

(* The instruction that defines [defined] by [computation], unless what it
   computes is [found]. *)
let kept cx found (instruction : Ssa_ir.instruction) =
  match found with
  | Some { values; computation = _ } when not (pinned cx instruction.defined) ->
      rename cx instruction.defined values;
      None
  | Some _ | None -> Some instruction

(* The facts after [instruction], whose operands are resolved, and the
   instruction if it stays. *)
let step cx facts (instruction : Ssa_ir.instruction) =
  let pure computation operands =
    let key = first_variable operands in
    match find facts.pure key computation with
    | Some found when worth_reuse cx facts computation found instruction.defined ->
        (facts, kept cx (Some found) instruction)
    | Some _ -> (facts, Some instruction)
    | None ->
        let pure = add facts.pure key computation (vars instruction.defined) in
        ({ facts with pure }, Some instruction)
  in
  let read computation object_ =
    let key = first_variable [ object_ ] in
    match find facts.held key computation with
    | Some _ as found -> (facts, kept cx found instruction)
    | None ->
        let held = add facts.held key computation (vars instruction.defined) in
        ({ facts with held }, Some instruction)
  in
  let written () =
    unwritten cx.written (Written_places.of_operation cx.written instruction.operation) facts.held
  in
  let stored object_ computation values =
    let held = add (written ()) (first_variable [ object_ ]) computation values in
    ({ facts with held }, Some instruction)
  in
  match instruction.operation with
  | Load_field _ | Enter_region _ -> (facts, Some instruction)
  | Leave_region _ -> (nothing, Some instruction)
  | Read_flat _ | Write_flat _ -> ({ facts with held = written () }, Some instruction)
  | Compute computation -> (
      match computation with
      | Operation { left; right; operation = _; at = _ }
      | Integer_operation { left; right; operation = _; at = _ } ->
          pure computation [ left; right ]
      | Convert { operand; from = _; into = _; misfit = _ } -> pure computation [ operand ]
      | Read_ref { ref; leaf = _ } -> read computation ref
      | Read_element { indexed; index = _; addend = _ } -> read computation indexed
      | Write_ref { ref; leaf; value } -> stored ref (Read_ref { ref; leaf }) [ value ]
      | Write_element { array; index; addend; value } ->
          stored array (Read_element { indexed = array; index; addend }) value
      | New_ref { contents; placement = _ } -> (
          match instruction.defined with
          | [ made ] ->
              let held, _ =
                List.fold_left
                  (fun (held, leaf) value ->
                    (add held (Some made) (Core_ir.Read_ref { ref = Var made; leaf }) [ value ], leaf + 1))
                  (facts.held, 0) contents
              in
              ({ facts with held }, Some instruction)
          | [] | _ :: _ :: _ -> (facts, Some instruction))
      | Call _ | Call_with_environment _ | Call_value _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
          ({ facts with held = written () }, Some instruction)
      | Construct { constructor; payload; placement = _ } -> (
          match instruction.defined with
          | [ made ] ->
              let fields = List.mapi (fun number leaf -> (number, leaf)) payload in
              let built = Built_by { constructor; fields } in
              ( { facts with settled = Var_map.add made built facts.settled },
                Some instruction )
          | [] | _ :: _ :: _ -> (facts, Some instruction))
      | Fault _ | Fn _ | New_array _ | New_zeroed_array _ | Freeze _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
      | Message_step _ ->
          (facts, Some instruction))

let same_constructor (a : Core_ir.constructor) (b : Core_ir.constructor) =
  a.index = b.index && Core_type.same_datatype a.datatype b.datatype

(* [terminator] as a jump, where it switches on a value that the cases above
   settle and they read every payload leaf that the case it takes passes.  A
   block that takes leaves from another case too keeps both. *)
let settled_jump cx facts (terminator : Ssa_ir.terminator) : Ssa_ir.terminator =
  match terminator with
  | Switch { subject; cases; default } -> (
      let settled =
        match subject with
        | Var subject -> Var_map.find_opt subject facts.settled
        | Constant ((Integer _ | Bool _ | Char _) as constant) -> Some (Equal_to constant)
        | Constant (Float _ | Constructed _ | Object _) -> None
      in
      match settled with
      | None -> terminator
      | Some settled -> (
          let taken (case : Ssa_ir.case) =
            match (case, settled) with
            | Value_case { value; target }, Equal_to constant
              when Core_tree.same_constant value constant ->
                Some (target, [])
            | Constructor_case { constructor; fields; target }, Built_by built
              when same_constructor constructor built.constructor ->
                Some (target, List.map (fun field -> List.assoc_opt field built.fields) fields)
            | (Value_case _ | Constructor_case _), (Equal_to _ | Built_by _) -> None
          in
          match (List.find_map taken cases, default) with
          | Some (target, leaves), _
            when List.for_all Option.is_some leaves
                 && (List.is_empty leaves || List.compare_length_with cx.predecessors.(target) 1 = 0)
            ->
              Jump { target; arguments = List.filter_map Fun.id leaves }
          | Some _, _ | None, None -> terminator
          | None, Some target -> Jump { target; arguments = [] }))
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      terminator

(* The one case of the switch that ends [block] into [label], with the
   switch's subject, where the switch goes to [label] no other way. *)
let case_into label (block : Ssa_ir.block) =
  match block.terminator with
  | Switch { subject = Var subject; cases; default } when default <> Some label -> (
      let into (case : Ssa_ir.case) =
        match case with
        | Value_case { target; value = _ } | Constructor_case { target; constructor = _; fields = _ }
          ->
            target = label
      in
      match List.filter into cases with
      | [ case ] -> Some (subject, case)
      | [] | _ :: _ :: _ -> None)
  | Switch { subject = Var _ | Constant _; _ }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
  | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
      None

(* The case into [label] from [from] takes only the leaves [kept], each a
   field and the parameter it is passed to. *)
let narrow_case cx ~from label kept =
  let case (case : Ssa_ir.case) : Ssa_ir.case =
    match case with
    | Constructor_case { target; fields = _; constructor } when target = label ->
        Constructor_case { constructor; fields = List.map fst kept; target }
    | Constructor_case _ | Value_case _ -> case
  in
  let block = cx.blocks.(from) in
  match block.terminator with
  | Switch { subject; cases; default } ->
      cx.blocks.(from) <-
        { block with terminator = Switch { subject; cases = List.map case cases; default } };
      cx.blocks.(label) <- { (cx.blocks.(label)) with parameters = List.map snd kept }
  | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      Internal_error.unlocated "a case of no switch enters a block"

(* The facts in [label], which only a case of [constructor] on [subject]
   enters, from [from]: the leaves that an earlier case of that constructor
   read are taken from it.  A case of another is one that never runs, and has
   nothing of those. *)
let taken_apart cx facts ~from label subject (constructor : Core_ir.constructor) fields =
  let read =
    match Var_map.find_opt subject facts.settled with
    | Some (Built_by built) when same_constructor constructor built.constructor -> built.fields
    | Some (Built_by _ | Equal_to _) | None -> []
  in
  let again, first =
    List.partition
      (fun (field, parameter) -> List.mem_assoc field read && not (pinned cx [ parameter ]))
      (List.combine fields cx.blocks.(label).parameters)
  in
  if again <> [] then begin
    List.iter (fun (field, parameter) -> rename cx [ parameter ] [ List.assoc field read ]) again;
    narrow_case cx ~from label first
  end;
  let fields =
    List.map (fun (field, parameter) -> (field, Core_ir.Var parameter)) first @ read
  in
  { facts with settled = Var_map.add subject (Built_by { constructor; fields }) facts.settled }

(* What the blocks on the paths from the immediate dominator of [label] to it
   may write. *)
let written_between cx label =
  let top = cx.idom.(label) in
  let rec visit seen places = function
    | [] -> places
    | block :: rest when block = top || Label_set.mem block seen -> visit seen places rest
    | block :: rest ->
        visit (Label_set.add block seen)
          (Written_places.union places cx.writes.(block))
          (List.rev_append cx.predecessors.(block) rest)
  in
  visit Label_set.empty Written_places.none cx.predecessors.(label)

(* The facts at the entry of [label], from those at the end of its immediate
   dominator. *)
let entered cx facts label =
  match cx.predecessors.(label) with
  | [ from ] when label <> 0 -> (
      match case_into label cx.blocks.(from) with
      | Some (subject, Value_case { value; target = _ }) ->
          { facts with settled = Var_map.add subject (Equal_to value) facts.settled }
      | Some (subject, Constructor_case { constructor; fields; target = _ }) ->
          taken_apart cx facts ~from label subject constructor fields
      | None -> facts)
  | [ _ ] | [] | _ :: _ :: _ ->
      if Key_map.is_empty facts.held then facts
      else { facts with held = unwritten cx.written (written_between cx label) facts.held }

let rec walk cx facts label =
  let facts = entered cx facts label in
  let block = cx.blocks.(label) in
  let facts, instructions =
    List.fold_left
      (fun (facts, kept) instruction ->
        let facts, instruction =
          step cx facts (Ssa_operands.instruction (resolve cx) instruction)
        in
        (facts, Option.to_list instruction @ kept))
      (facts, []) block.instructions
  in
  let terminator = settled_jump cx facts (Ssa_operands.terminator (resolve cx) block.terminator) in
  cx.blocks.(label) <- { block with instructions = List.rev instructions; terminator };
  List.iter (walk cx facts) cx.children.(label)

let func written (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let successors =
    Array.map
      (fun (block : Ssa_ir.block) -> Switch_folding.successors block.terminator)
      blocks
  in
  let { Dominators.order; idom } = Dominators.of_successors successors in
  let children = Array.make (Array.length blocks) [] in
  let predecessors = Array.make (Array.length blocks) [] in
  List.iter
    (fun label ->
      if label <> 0 then children.(idom.(label)) <- label :: children.(idom.(label));
      List.iter
        (fun target -> predecessors.(target) <- label :: predecessors.(target))
        successors.(label))
    (List.rev order);
  let writes (block : Ssa_ir.block) =
    List.fold_left
      (fun places (instruction : Ssa_ir.instruction) ->
        Written_places.union places (Written_places.of_operation written instruction.operation))
      Written_places.none block.instructions
  in
  let cx =
    {
      written;
      blocks;
      children;
      idom;
      predecessors;
      writes = Array.map writes blocks;
      pinned = Liveness.passed_by_exits blocks;
      wanted = wanted func;
      renamed = Var_map.empty;
    }
  in
  walk cx nothing 0;
  Switch_folding.tidied { func with blocks = Array.to_list cx.blocks }

let program switch objects checked =
  match switch with
  | Compute_again -> Ok checked
  | Reuse_values ->
      let program = Ssa_check.program checked in
      let written = Written_places.of_program objects program in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func written) program.functions }
