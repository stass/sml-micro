(* Forwarding: what a place holds, followed over joins and loops (see the
   interface).

   Per function, for each read in the order the code runs, the paths to it are
   followed backward to what each last stored in the place or loaded from it.
   Where they part at a join, the join takes the value as a parameter, so the
   joins that one read meets are found as a whole, its web, before any
   changes. *)

type switch = Follow_paths | Read_after_joins

module Var_map = Number_work.Var_map
module Var_set = Liveness.Var_set

(* A place of the object that a variable names: a leaf of a ref, or the flat ref
   at a field of what a constructor built. *)
type part = Ref_leaf of int | Flat of { constructor : Core_ir.constructor; field : int }

type place = { object_ : Core_name.var; part : part }

(* What the block [at] takes already as a parameter for [taken_for]. *)
type taken = { at : int; taken_for : place; value : Core_ir.operand }

type cx = {
  names : Core_name.supply;
  written : Written_places.functions;
  blocks : Ssa_ir.block array;
  predecessors : int list array;
  idom : int array;
  built : Core_ir.constructor Var_map.t;  (* of the objects made here *)
  pinned : Var_set.t;  (* what an exit passes, which keeps its name *)
  mutable renamed : Core_ir.operand Var_map.t;
  mutable taken : taken list;
}

let rec resolve cx (operand : Core_ir.operand) =
  match operand with
  | Var var -> (
      match Var_map.find_opt var cx.renamed with
      | Some value -> resolve cx value
      | None -> operand)
  | Constant _ -> operand

(* Places *)

let same_place a b =
  Core_name.same_var a.object_ b.object_
  &&
  match (a.part, b.part) with
  | Ref_leaf a, Ref_leaf b -> a = b
  | Flat a, Flat b -> a.field = b.field && a.constructor.index = b.constructor.index
  | Ref_leaf _, Flat _ | Flat _, Ref_leaf _ -> false

(* The places that [instruction] shows, each with what it holds after it.  A
   constant object has none, as nothing writes it. *)
let shown (instruction : Ssa_ir.instruction) : (place * Core_ir.operand) list =
  let ref_leaf (ref : Core_ir.operand) leaf value =
    match ref with
    | Var object_ -> [ ({ object_; part = Ref_leaf leaf }, value) ]
    | Constant _ -> []
  in
  let made part values =
    List.concat_map
      (fun object_ -> List.mapi (fun number value -> ({ object_; part = part number }, value)) values)
      instruction.defined
  in
  let results = List.map (fun var -> Core_ir.Var var) instruction.defined in
  match instruction.operation with
  | Read_flat { subject; constructor; field } ->
      List.map
        (fun result -> ({ object_ = subject; part = Flat { constructor; field } }, result))
        results
  | Write_flat { subject; constructor; field; value } ->
      [ ({ object_ = subject; part = Flat { constructor; field } }, value) ]
  | Compute (Read_ref { ref; leaf }) -> List.concat_map (ref_leaf ref leaf) results
  | Compute (Write_ref { ref; leaf; value }) -> ref_leaf ref leaf value
  | Compute (New_ref { contents; placement = _ }) -> made (fun leaf -> Ref_leaf leaf) contents
  | Compute (Construct { constructor; payload; placement = _ }) ->
      made (fun field -> Flat { constructor; field }) payload
  | Load_field _ | Enter_region _ | Leave_region _
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
      | Fn _ | Call_value _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _
      | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ) ->
      []

let defines (instruction : Ssa_ir.instruction) operand =
  List.exists (fun var -> Core_tree.same_operand (Var var) operand) instruction.defined

(* The place that [instruction] only reads. *)
let read_by instruction =
  match shown instruction with
  | [ (place, value) ] when defines instruction value -> Some place
  | [] | _ :: _ -> None

let read_of { object_; part } : Ssa_ir.operation =
  match part with
  | Ref_leaf leaf -> Compute (Read_ref { ref = Var object_; leaf })
  | Flat { constructor; field } -> Read_flat { subject = object_; constructor; field }

let leaves_a_region (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Leave_region _ -> true
  | Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ -> false

type said = Holds of Core_ir.operand | Ends | Passes

(* What [instruction] says of [place]: what it holds after it, that it may hold
   something else or be no place before it, or nothing. *)
let says cx place instruction =
  let instruction = Ssa_operands.instruction (resolve cx) instruction in
  let may_write () =
    let places = Written_places.of_operation cx.written instruction.operation in
    match place.part with
    | Ref_leaf leaf ->
        Written_places.holds cx.written places (Read_ref { ref = Var place.object_; leaf })
    | Flat { constructor; field } ->
        Written_places.holds_flat cx.written places place.object_ constructor field
  in
  match List.find_opt (fun (held, _) -> same_place held place) (shown instruction) with
  | Some (_, value) -> Holds (resolve cx value)
  | None ->
      if leaves_a_region instruction || defines instruction (Var place.object_) || may_write () then Ends
      else Passes

(* Webs *)

type held =
  | Known of Core_ir.operand
  | At_join of join  (** what the join takes for it *)
  | Not_held

and join = {
  label : int;
  place : place;  (* as the join's block names it *)
  mutable incoming : edge list;
}

and edge = {
  from : int;
  place_there : place;  (* as the block it leaves names it *)
  held : held;
}

(* A read that meets more joins than this stays: finding a web takes a walk of
   the blocks between its joins, for each read. *)
let most_joins = 64

(* [place] of the block [label] as [from], which goes there, names it: none
   where it passes another kind of value, or a case passes the object. *)
let named_by cx ~from label place =
  let is_object (parameter, _) = Core_name.same_var parameter place.object_ in
  let { Ssa_ir.parameters; _ } = cx.blocks.(label) in
  if not (List.exists (Core_name.same_var place.object_) parameters) then Some place
  else
    match cx.blocks.(from).terminator with
    | Jump { arguments; target = _ } -> (
        match resolve cx (snd (List.find is_object (List.combine parameters arguments))) with
        | Var object_ -> Some { place with object_ }
        | Constant _ -> None)
    | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        None

let jumps (block : Ssa_ir.block) =
  match block.terminator with
  | Jump _ -> true
  | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      false

(* What [place] holds after [above], instructions of [label] with the last
   first, and at the end and the entry of a block.  [web] gains the joins
   met; one met again, on a path round a loop, is the same join. *)
let rec after cx web label place = function
  | [] -> at_entry cx web label place
  | instruction :: above -> (
      match says cx place instruction with
      | Holds value -> Known value
      | Ends -> Not_held
      | Passes -> after cx web label place above)

and at_end cx web ~into label place =
  match named_by cx ~from:label into place with
  | None -> { from = label; place_there = place; held = Not_held }
  | Some place ->
      let held = after cx web label place (List.rev cx.blocks.(label).instructions) in
      { from = label; place_there = place; held }

and at_entry cx web label place =
  let taken =
    List.find_opt (fun { at; taken_for; _ } -> at = label && same_place taken_for place) cx.taken
  in
  let met = List.find_opt (fun join -> join.label = label && same_place join.place place) !web in
  match (taken, met, cx.predecessors.(label)) with
  | Some { value; _ }, _, _ -> Known value
  | None, Some join, _ -> At_join join
  | None, None, [] -> Not_held
  | None, None, [ from ] -> (at_end cx web ~into:label from place).held
  | None, None, from ->
      if List.for_all (fun from -> jumps cx.blocks.(from)) from && List.length !web < most_joins
      then begin
        let join = { label; place; incoming = [] } in
        web := join :: !web;
        join.incoming <- List.map (fun from -> at_end cx web ~into:label from place) from;
        At_join join
      end
      else Not_held

(* The joins of [web] that some path brings the value to; no other holds it. *)
let brought web =
  let rec grow found =
    let brings edge =
      match edge.held with
      | Known _ -> true
      | At_join join -> List.memq join found
      | Not_held -> false
    in
    let more =
      List.filter (fun join -> (not (List.memq join found)) && List.exists brings join.incoming) web
    in
    if more = [] then found else grow (more @ found)
  in
  let found = grow [] in
  List.iter
    (fun join ->
      let edge edge =
        match edge.held with
        | At_join other when not (List.memq other found) -> { edge with held = Not_held }
        | At_join _ | Known _ | Not_held -> edge
      in
      join.incoming <- List.map edge join.incoming)
    found;
  found

(* The joins that [root] takes its value from, itself among them. *)
let reached root =
  let rec visit seen join =
    if List.memq join seen then seen
    else
      List.fold_left
        (fun seen edge ->
          match edge.held with
          | At_join join -> visit seen join
          | Known _ | Not_held -> seen)
        (join :: seen) join.incoming
  in
  visit [] root

(* The one value that every path into [joins] brings, which each path to them
   then has made. *)
let one_value joins =
  let brought =
    List.concat_map (fun join -> List.map (fun edge -> edge.held) join.incoming) joins
  in
  let other_than value = function
    | Known other -> not (Core_tree.same_operand value other)
    | Not_held -> true
    | At_join _ -> false
  in
  List.find_map
    (function
      | Known value when not (List.exists (other_than value) brought) -> Some value
      | Known _ | At_join _ | Not_held -> None)
    brought

(* Loads on the way into a loop *)

let rec dominates cx above block =
  above = block || (block <> 0 && dominates cx above cx.idom.(block))

(* Whether the end of [label] knows that the place's constructor built its
   object, which a load of a flat ref rests on. *)
let can_load cx label { object_ = subject; part } =
  match part with
  | Ref_leaf _ -> true
  | Flat { constructor; field = _ } ->
      let is_it (other : Core_ir.constructor) = other.index = constructor.index in
      let case_into target (block : Ssa_ir.block) =
        match block.terminator with
        | Switch { subject = Var tested; cases; default = _ } ->
            Core_name.same_var tested subject
            && List.exists
                 (fun (case : Ssa_ir.case) ->
                   match case with
                   | Constructor_case case -> case.target = target && is_it case.constructor
                   | Value_case _ -> false)
                 cases
        | Switch { subject = Constant _; _ }
        | Compare_branch _ | Jump _ | Exit _ | Return _ | Tail_call _
        | Tail_call_with_environment _ | Tail_call_value _ | Fault _ ->
            false
      in
      let rec tested label =
        label <> 0
        && ((match cx.predecessors.(label) with
            | [ from ] -> case_into label cx.blocks.(from)
            | [] | _ :: _ :: _ -> false)
           || tested cx.idom.(label))
      in
      Option.fold (Var_map.find_opt subject cx.built) ~none:false ~some:is_it || tested label

let compared (operation : Infix.operation) left right =
  match (Number_work.constant left, Number_work.constant right) with
  | Some left, Some right -> (
      let order = Exact.compare left right in
      match operation with
      | Ordering Less_than -> Some (order < 0)
      | Ordering Less_or_equal -> Some (order <= 0)
      | Ordering Greater_than -> Some (order > 0)
      | Ordering Greater_or_equal -> Some (order >= 0)
      | Equality Equal_to -> Some (order = 0)
      | Equality Not_equal_to -> Some (order <> 0)
      | Arithmetic _ -> None)
  | (Some _ | None), _ -> None

(* The most blocks that a first round is followed over, which bounds the walk:
   the tests that a loop starts with are few. *)
let most_blocks = 8

(* Whether the round that starts with the jump of [from] into the loop at
   [join] comes to the read [read], of the join's own place, with that place
   unchanged: the tests on the way are settled by the constants that the jump
   passes. *)
let first_round_reads cx join ~from (read : Ssa_ir.instruction) =
  let value known operand =
    match resolve cx operand with
    | Var var as operand -> Option.value (Var_map.find_opt var known) ~default:operand
    | Constant _ as operand -> operand
  in
  let rec enter steps known label arguments =
    let known =
      List.fold_left2
        (fun known parameter argument -> Var_map.add parameter argument known)
        known cx.blocks.(label).parameters arguments
    in
    run steps known label cx.blocks.(label).instructions
  and run steps known label = function
    | instruction :: _ when instruction == read ->
        Option.fold
          (read_by (Ssa_operands.instruction (resolve cx) read))
          ~none:false ~some:(same_place join.place)
    | instruction :: rest -> (
        match says cx join.place instruction with
        | Holds _ | Ends -> false
        | Passes -> run steps (settled known instruction) label rest)
    | [] ->
        (* In a block that another path enters, the place may have another name. *)
        let next target arguments =
          steps > 0
          && List.compare_length_with cx.predecessors.(target) 1 = 0
          && enter (steps - 1) known target arguments
        in
        (match cx.blocks.(label).terminator with
        | Jump { target; arguments } -> next target (List.map (value known) arguments)
        | Switch { subject; cases; default } -> (
            match value known subject with
            | Constant ((Integer _ | Bool _ | Char _) as constant) ->
                Option.fold
                  (Switch_folding.scalar_target constant cases default)
                  ~none:false
                  ~some:(fun target -> next target [])
            | Constant (Float _ | Constructed _ | Object _) | Var _ -> false)
        | Compare_branch _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _
        | Tail_call_value _ | Fault _ ->
            false)
  and settled known instruction =
    match Number_work.work instruction with
    | Comparison { result; operation; left; right; at = _ } ->
        Option.fold
          (compared operation (value known left) (value known right))
          ~none:known
          ~some:(fun holds -> Var_map.add result (Core_ir.Constant (Bool holds)) known)
    | Calculation _ | Conversion _ | Bits _ | Field_check _ | Other -> known
  in
  match cx.blocks.(from).terminator with
  | Jump { target; arguments } ->
      enter most_blocks Var_map.empty target (List.map (resolve cx) arguments)
  | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      false

(* Whether each path into [join] brings the value, or enters a loop there that
   loads it in its first round anyway. *)
let fits cx read join =
  List.for_all
    (fun edge ->
      match edge.held with
      | Known _ | At_join _ -> true
      | Not_held ->
          List.exists (dominates cx join.label) cx.predecessors.(join.label)
          && (not (dominates cx join.label edge.from))
          && can_load cx edge.from edge.place_there
          && first_round_reads cx join ~from:edge.from read)
    join.incoming

(* Rewriting *)

(* A new name for what [var] stands for. *)
let named_afresh cx var =
  let made =
    Core_name.var cx.names (Core_name.var_name var) (Core_name.var_type var)
      (Core_name.var_span var)
  in
  Written_places.like cx.written ~model:var made;
  made

(* Each of [joins] takes the value, first of its parameters: slot assignment
   gives the first the slot that it asks for, and most paths bring this value
   in one. *)
let take_values cx (read : Ssa_ir.instruction) result joins =
  let parameters = List.map (fun join -> (join, named_afresh cx result)) joins in
  let parameter join = List.assq join parameters in
  let pass edge =
    let block = cx.blocks.(edge.from) in
    let instructions, value =
      match edge.held with
      | Known value -> (block.instructions, value)
      | At_join join -> (block.instructions, Core_ir.Var (parameter join))
      | Not_held ->
          let loaded = named_afresh cx result in
          let load =
            { read with defined = [ loaded ]; operation = read_of edge.place_there }
          in
          (block.instructions @ [ load ], Var loaded)
    in
    match block.terminator with
    | Jump { target; arguments } ->
        cx.blocks.(edge.from) <-
          { block with
            instructions;
            terminator = Jump { target; arguments = value :: arguments } }
    | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
    | Tail_call_value _ | Fault _ ->
        Internal_error.unlocated "a join takes a value from a block that does not jump to it"
  in
  List.iter
    (fun (join, parameter) ->
      List.iter pass join.incoming;
      let block = cx.blocks.(join.label) in
      cx.blocks.(join.label) <- { block with parameters = parameter :: block.parameters };
      cx.taken <-
        { at = join.label; taken_for = join.place; value = Var parameter } :: cx.taken)
    parameters;
  parameter

(* What the read [read] of [place] in block [label] gives, [above] it the
   instructions before it, the last first; none where it stays. *)
let value_of cx label place read result above =
  let web = ref [] in
  match after cx web label place above with
  | Not_held -> None
  | Known value -> Some value
  | At_join root ->
      if not (List.memq root (brought !web)) then None
      else
        let joins = reached root in
        (match one_value joins with
        | Some value when Core_tree.same_operand value (Var result) -> None
        | Some value -> Some value
        | None ->
            if List.for_all (fits cx read) joins then
              Some (Core_ir.Var (take_values cx read result joins root))
            else None)

(* Whether [value] is a constant where code that never runs may name [result] as
   an object with fields. *)
let never_an_object (value : Core_ir.operand) result =
  match (value, Core_name.var_type result) with
  | Constant _, Datatype _ -> true
  | ( Constant _,
      ( Integer _ | Float _ | Bool | Char | Ref _ | Array _ | Vector _ | Owner | Writer
      | Function _ ) )
  | Var _, _ ->
      false

(* The reads of block [label] that something before gives, left out. *)
let visit cx label =
  let stays above (instruction : Ssa_ir.instruction) =
    match
      (read_by (Ssa_operands.instruction (resolve cx) instruction), instruction.defined)
    with
    | Some place, [ result ] when not (Var_set.mem result cx.pinned) -> (
        match value_of cx label place instruction result above with
        | None -> true
        | Some value when never_an_object value result -> true
        | Some value ->
            cx.renamed <- Var_map.add result value cx.renamed;
            let block = cx.blocks.(label) in
            cx.blocks.(label) <-
              { block with
                instructions = List.filter (fun other -> other != instruction) block.instructions };
            false)
    | (Some _ | None), _ -> true
  in
  ignore
    (List.fold_left
       (fun above instruction ->
         if stays above instruction then instruction :: above else above)
       [] cx.blocks.(label).instructions)

let built (blocks : Ssa_ir.block array) =
  Array.fold_left
    (fun built (block : Ssa_ir.block) ->
      List.fold_left
        (fun built instruction ->
          List.fold_left
            (fun built ({ object_; part }, _) ->
              match part with
              | Flat { constructor; field = _ } when defines instruction (Var object_) ->
                  Var_map.add object_ constructor built
              | Flat _ | Ref_leaf _ -> built)
            built (shown instruction))
        built block.instructions)
    Var_map.empty blocks

let func names written (func : Ssa_ir.func) =
  let given = Array.of_list func.blocks in
  let _, predecessors = Edge_blocks.edges given in
  let given =
    if predecessors.(0) = [] then given else Loop_entry.behind_an_entry names given
  in
  let blocks = Edge_blocks.with_edge_blocks given in
  let successors, predecessors = Edge_blocks.edges blocks in
  let { Dominators.order; idom } = Dominators.of_successors successors in
  let cx =
    {
      names;
      written;
      blocks;
      predecessors;
      idom;
      built = built blocks;
      pinned = Liveness.passed_by_exits blocks;
      renamed = Var_map.empty;
      taken = [];
    }
  in
  List.iter (visit cx) order;
  if Var_map.is_empty cx.renamed then func
  else
    let renamed (block : Ssa_ir.block) =
      { block with
        instructions = List.map (Ssa_operands.instruction (resolve cx)) block.instructions;
        terminator = Ssa_operands.terminator (resolve cx) block.terminator }
    in
    Switch_folding.tidied
      { func with
        blocks = Edge_blocks.without_empty_edges (Array.length given) (Array.map renamed cx.blocks)
      }

let program switch objects names checked =
  match switch with
  | Read_after_joins -> Ok checked
  | Follow_paths ->
      let program = Ssa_check.program checked in
      let written = Written_places.of_program objects program in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func names written) program.functions }
