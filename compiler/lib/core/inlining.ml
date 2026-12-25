(* Inlining: the graph of the functions an entry reaches, its components
   callee first (Components), and one walk over them.  At each function
   the walk gives the sites of callees already chosen their copies, then
   judges the function itself as a callee.  The functions as they stand,
   and the parents that make groups, are the walk's state.  Then the heads:
   functions split at their last match, and a copy of what is left at each
   call. *)

module Func_order = struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end

module Func_map = Map.Make (Func_order)
module Func_set = Set.Make (Func_order)

type figures = { small : int; spread : int; loops : int; heads : int }

let chosen_figures = { small = 8; spread = 288; loops = 128; heads = 128 }

type switch = Keep_calls | Copy_calls of figures

type callee = {
  name : Core_name.func;
  size : int option;
  sites : int;
  copied : bool;
}

type report = { callees : callee list; copies : int; in_guards : int }

let stop what = Internal_error.unlocated ("Inlining: " ^ what)

let find functions name =
  match Func_map.find_opt name functions with
  | Some func -> func
  | None -> stop "a function the program does not declare"

let by_name functions =
  List.fold_left
    (fun map (func : Core_ir.func) -> Func_map.add func.name func map)
    Func_map.empty functions

(* The functions a program names *)

(* The numbers of the constant objects [constant] names. *)
let rec objects_in (constant : Core_ir.constant) =
  match constant with
  | Integer _ | Float _ | Bool _ | Char _ -> []
  | Constructed { constructor = _; payload } -> List.concat_map objects_in payload
  | Object { object_id; object_type = _ } -> [ object_id ]

let objects_inside (o : Core_ir.constant_object) =
  match o.contents with
  | Elements elements -> List.concat_map (List.concat_map objects_in) elements
  | Construction { constructor = _; payload } -> List.concat_map objects_in payload
  | Closure _ | Singleton _ | Byte_string _ -> []

let closure_code (o : Core_ir.constant_object) =
  match o.contents with
  | Closure code -> Some code
  | Elements _ | Construction _ | Singleton _ | Byte_string _ -> None

(* The function [computation] calls or builds a closure of, blocks left
   out. *)
let named_by (computation : Core_ir.computation) =
  match computation with
  | Call { callee; region = _; arguments = _; contract = _ }
  | Call_with_environment { callee; region = _; environment = _; arguments = _ } ->
      [ callee ]
  | Fn { code; placement = _; captures = _ } -> [ code ]
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call_value _ | Scoped_call _ | Construct _
  | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _
  | Read_element _ | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
  | Decide _ | Region_block _ ->
      []

(* The functions [func] names itself: in a call, in a [fn], or as the known
   code of a capture. *)
let names_in (func : Core_ir.func) =
  List.concat_map
    (fun (binding : Core_ir.binding) -> named_by binding.computation)
    (Core_tree.bindings func.body)
  @ List.filter_map (fun (capture : Core_ir.capture) -> capture.known) func.captured

(* The constant objects the operands of [func] name, whose closures it
   names through them. *)
let objects_named (func : Core_ir.func) =
  List.concat_map
    (fun ((operand : Core_ir.operand), _) ->
      match operand with Var _ -> [] | Constant constant -> objects_in constant)
    (Core_tree.uses func.body)

(* [p] with the functions alone that an entry reaches, or a closure among
   its constant objects, every one of which stays. *)
let live_only (p : Core_ir.program) =
  let functions = by_name p.functions in
  let rec from seen = function
    | [] -> seen
    | name :: rest when Func_set.mem name seen -> from seen rest
    | name :: rest -> from (Func_set.add name seen) (names_in (find functions name) @ rest)
  in
  let live = from Func_set.empty (p.entries @ List.filter_map closure_code p.objects) in
  let is_live (func : Core_ir.func) = Func_set.mem func.name live in
  { p with functions = List.filter is_live p.functions }

(* Sites *)

(* The callees of the plain calls of [block] that pass no region, one for
   each call; those in the guards of its matches only where [in_guards]. *)
let rec called ~in_guards (block : Core_ir.block) =
  List.concat_map
    (fun (binding : Core_ir.binding) ->
      match binding.computation with
      | Call { callee; region = None; arguments = _; contract = _ } -> [ callee ]
      | Call { region = Some _; callee = _; arguments = _; contract = _ }
      | Call_with_environment _ | Fn _ | Operation _ | Integer_operation _ | Convert _ | Fault _
      | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
          List.concat_map
            (fun ((role : Core_tree.role), nested) ->
              match role with
              | Guard when not in_guards -> []
              | Guard | Tree_block | Body | Region_body -> called ~in_guards nested)
            (Core_tree.sub_blocks binding.computation))
    block.bindings

(* The callees of the sites in [func]. *)
let sites_in (func : Core_ir.func) = called ~in_guards:false func.body

(* Size *)

let rec pattern_nodes (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_wildcard | Pat_constant _ | Pat_length _ -> 1
  | Pat_constructor { constructor = _; payload } ->
      List.fold_left (fun nodes pattern -> nodes + pattern_nodes pattern) 1 payload
  | Pat_bind { var = _; pattern } -> 1 + pattern_nodes pattern
  | Pat_bits bits -> 1 + List.length bits.fields

(* The nodes of a tree: one for each place in it, for each case of a switch
   and for each field a case binds, which are the pattern nodes it was made
   of.  The blocks it holds are counted by themselves. *)
let rec tree_nodes (tree : Core_ir.tree) =
  match tree with
  | Jump _ -> 1
  | Switch { subject = _; cases; default } ->
      let case_nodes nodes (case : Core_ir.case) =
        match case with
        | Value_case { value = _; tree } -> nodes + 1 + tree_nodes tree
        | Constructor_case { constructor = _; fields; tree } ->
            nodes + 1 + List.length fields + tree_nodes tree
      in
      List.fold_left case_nodes (1 + Option.fold ~none:0 ~some:tree_nodes default) cases
  | Guard { guard = _; pass; fail } | Test { test = _; pass; fail } ->
      1 + tree_nodes pass + tree_nodes fail
  | Step { step = _; gives = _; next } -> 1 + tree_nodes next

(* The nodes of the patterns [computation] matches by, or of the tree they
   became. *)
let matching_nodes (computation : Core_ir.computation) =
  match computation with
  | Match { subjects = _; rules } ->
      List.fold_left
        (fun nodes ({ patterns; guard = _; body = _ } : Core_ir.rule) ->
          List.fold_left (fun nodes pattern -> nodes + pattern_nodes pattern) nodes patterns)
        0 rules
  | Decide { joins; tree } -> List.length joins + tree_nodes tree
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
  | Fn _ | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _ | Load_window _
  | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Region_block _ ->
      0

(* The nodes of [func] alone, without its group. *)
let own_nodes (func : Core_ir.func) =
  List.fold_left
    (fun nodes (binding : Core_ir.binding) ->
      nodes + 1 + matching_nodes binding.computation)
    (1 + List.length (Core_tree.uses func.body))
    (Core_tree.bindings func.body)

(* The walk *)

(* A function as it stands: its nodes, and [inside], the functions whose
   parent it is. *)
type finished = { func : Core_ir.func; nodes : int; inside : Core_name.func list }

(* [finished] is every function the walk has finished, copies included;
   [chosen] the callees whose sites get copies; [made] the copies, and
   [judged] the callees with sites, both the last first. *)
type state = {
  names : Core_name.supply;
  figures : figures;
  mutable finished : finished Func_map.t;
  mutable chosen : Func_set.t;
  mutable made : Core_name.func list;
  mutable judged : callee list;
}

(* The group of [name], itself first. *)
let rec group state name =
  let { func; nodes; inside } = find state.finished name in
  (func, nodes, inside) :: List.concat_map (group state) inside

(* [size state ~spread name]: the nodes of the group of [name], or [None]
   past the largest size the rule chooses at [spread], where the count
   stops. *)
let size state ~spread name =
  let most = state.figures.small + spread in
  let rec counted total = function
    | [] -> Some total
    | name :: rest ->
        let { func = _; nodes; inside } = find state.finished name in
        if total + nodes > most then None else counted (total + nodes) (inside @ rest)
  in
  counted 0 [ name ]

(* [bindings] with each plain call that passes no region, of a callee
   [other_callee] gives another function for, naming that function.
   [in_blocks] says which nested blocks are rewritten too:
   Core_ir.map_sub_blocks every one, Core_ir.map_bodies those outside the
   guards of matches. *)
let rec with_callees ~in_blocks other_callee bindings =
  List.map
    (fun (binding : Core_ir.binding) ->
      let computation =
        match binding.computation with
        | Call { callee; region = None; arguments; contract = _ } -> (
            match other_callee callee with
            | Some callee -> Core_ir.call_passing_none ~callee ~arguments ~contract:None
            | None -> binding.computation)
        | Call { region = Some _; callee = _; arguments = _; contract = _ }
        | Call_with_environment _ | Fn _ | Operation _ | Integer_operation _ | Convert _ | Fault _
        | Call_value _ | Scoped_call _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
        | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ ->
            in_blocks (with_callees ~in_blocks other_callee) binding.computation
      in
      { binding with computation })
    bindings

(* No function that takes a region is copied, so a refusal of the core IR's
   copy is a defect of the compiler. *)
let clone names func ~name =
  try Core_ir.clone names func ~name with Invalid_argument what -> stop what

(* A copy of the group of [callee]: the copy of [callee]. *)
let copy state callee =
  let members = group state callee in
  let copies =
    List.fold_left
      (fun copies ((member : Core_ir.func), _, _) ->
        let copy =
          Core_name.func_copy state.names member.name
            ~given:(Core_name.same_func member.name callee)
        in
        state.made <- copy :: state.made;
        Func_map.add member.name copy copies)
      Func_map.empty members
  in
  let renamed =
    with_callees ~in_blocks:Core_ir.map_sub_blocks (fun callee -> Func_map.find_opt callee copies)
  in
  List.iter
    (fun ((member : Core_ir.func), nodes, inside) ->
      let name = Func_map.find member.name copies in
      let func = clone state.names member ~name in
      let func = Core_ir.updated func ~bindings:(renamed func.body.bindings) in
      let inside = List.map (fun name -> Func_map.find name copies) inside in
      state.finished <- Func_map.add name { func; nodes; inside } state.finished)
    members;
  Func_map.find callee copies

(* [bindings] with each site of a chosen callee calling a new copy, and
   the copies, in the order made. *)
let given_copies state bindings =
  let given = ref [] in
  let own_copy callee =
    if Func_set.mem callee state.chosen then begin
      let copy = copy state callee in
      given := copy :: !given;
      Some copy
    end
    else None
  in
  let bindings = with_callees ~in_blocks:Core_ir.map_bodies own_copy bindings in
  (bindings, List.rev !given)

let within_rule figures ~spread ~sites size = sites * max (size - figures.small) 0 <= spread

let takes_region state name =
  List.exists (fun ((func : Core_ir.func), _, _) -> Option.is_some func.region) (group state name)

(* Judges [name], which reaches itself in no way but as a loop does, as the
   callee of [sites] calls from elsewhere, whose copies may add [spread]
   nodes. *)
let judge state name ~spread ~sites =
  if not (takes_region state name) then begin
    let size = size state ~spread name in
    let copied =
      match size with
      | Some size -> within_rule state.figures ~spread ~sites size
      | None -> false
    in
    if copied then state.chosen <- Func_set.add name state.chosen;
    state.judged <- { name; size; sites; copied } :: state.judged
  end

(* The calls [program] reads *)

let counted_by_callee callees =
  List.fold_left
    (fun counts callee ->
      Func_map.update callee (fun n -> Some (1 + Option.value n ~default:0)) counts)
    Func_map.empty callees

(* The functions built in place in each function, by the verdicts of
   [continuations]. *)
let built_inside continuations functions =
  List.fold_right
    (fun (func : Core_ir.func) inside ->
      match One_continuation.parent continuations func.name with
      | Some parent ->
          Func_map.update parent
            (fun others -> Some (func.name :: Option.value others ~default:[]))
            inside
      | None -> inside)
    functions Func_map.empty

let validated program =
  match Core_check.check program with
  | Ok checked -> checked
  | Error failure ->
      stop (Core_check.invariant_name failure.invariant ^ ": " ^ failure.what)

(* [checked], no function of which passes the limits of a call: none did in
   the input, and each function over them built in place there is built in
   place in the output, with each copy of it. *)
let within_limits layout checked =
  match Call_limits.over_limits layout checked with
  | [] -> checked
  | func :: _ -> stop (Core_name.func_name func ^ " became a call over the limits")

(* The graph callees are ordered by and recursion is read from: node [i]
   is [functions.(i)], and the constant object numbered [n] is node [n] past
   the functions, so that a table of functions is one node with an edge to
   each, however many functions name the table. *)
let graph functions (objects : Core_ir.constant_object list) =
  let count = Array.length functions in
  let index, _ =
    Array.fold_left
      (fun (index, next) (func : Core_ir.func) -> (Func_map.add func.name next index, next + 1))
      (Func_map.empty, 0) functions
  in
  let edges ~names ~objects =
    List.map (find index) names @ List.map (fun number -> count + number) objects
  in
  Array.append
    (Array.map (fun f -> edges ~names:(names_in f) ~objects:(objects_named f)) functions)
    (Array.of_list
       (List.map
          (fun o ->
            edges ~names:(Option.to_list (closure_code o)) ~objects:(objects_inside o))
          objects))

(* The calls [func] makes of itself, where it is a loop and names itself in
   no other way: in a guard, or as the code of a closure. *)
let loop_calls continuations (func : Core_ir.func) =
  let itself = List.filter (Core_name.same_func func.name) in
  let calls = itself (sites_in func) in
  if
    One_continuation.is_loop continuations func.name
    && List.compare_lengths calls (itself (names_in func)) = 0
  then Some (List.length calls)
  else None

let with_copies figures names layout checked =
  let p = Core_check.program checked in
  let functions = p.functions in
  let sites = List.concat_map sites_in functions in
  let calls =
    List.concat_map (fun (func : Core_ir.func) -> called ~in_guards:true func.body) functions
  in
  let in_guards = List.length calls - List.length sites in
  let continuations = One_continuation.derive checked in
  let inside = built_inside continuations functions in
  let sites = counted_by_callee sites in
  let nodes = Array.of_list functions in
  let successors = graph nodes p.objects in
  let state =
    {
      names;
      figures;
      finished = Func_map.empty;
      chosen = Func_set.empty;
      made = [];
      judged = [];
    }
  in
  let finish node =
    let func = nodes.(node) in
    let bindings, given = given_copies state func.body.bindings in
    let func = Core_ir.updated func ~bindings in
    let inside = Option.value (Func_map.find_opt func.name inside) ~default:[] @ given in
    state.finished <-
      Func_map.add func.name { func; nodes = own_nodes func; inside } state.finished
  in
  let is_function node = node < Array.length nodes in
  let judge_node node =
    let func = nodes.(node) in
    match
      (One_continuation.verdict continuations func.name, Func_map.find_opt func.name sites)
    with
    | Own, Some sites ->
        if not (List.mem node successors.(node)) then
          judge state func.name ~spread:figures.spread ~sites
        else
          Option.iter
            (fun calls ->
              if sites > calls then
                judge state func.name ~spread:figures.loops ~sites:(sites - calls))
            (loop_calls continuations func)
    | Own, None | (In_place | Unreached), _ -> ()
  in
  List.iter
    (fun component ->
      List.iter finish (List.filter is_function component);
      match component with
      | [ node ] when is_function node -> judge_node node
      | _ -> ())
    (Components.of_successors successors);
  let report = { callees = List.rev state.judged; copies = List.length state.made; in_guards } in
  if state.made = [] then (checked, report)
  else
    let as_finished name = (find state.finished name).func in
    let functions =
      List.map (fun (func : Core_ir.func) -> as_finished func.name) functions
      @ List.rev_map as_finished state.made
    in
    (within_limits layout (validated (live_only { p with functions })), report)

let reached checked =
  let p = Core_check.program checked in
  let cut = live_only p in
  if List.compare_lengths cut.functions p.functions = 0 then checked else validated cut

let program switch names layout checked =
  let checked = reached checked in
  match switch with
  | Keep_calls -> (checked, { callees = []; copies = 0; in_guards = 0 })
  | Copy_calls figures -> with_copies figures names layout checked

(* Heads *)

type first_tests = Test_in_callee | Test_at_call of figures

(* What a computation is to the caller of the function it is in: one that
   enters code, or may keep a frame for longer than itself; a match; a
   fault; or one that only computes. *)
type part =
  | Enters
  | Matches of Core_ir.operand list * Core_ir.rule list
  | Faults
  | Computes

let part (binding : Core_ir.binding) =
  match binding.computation with
  | Call _ | Call_with_environment _ | Call_value _ | Scoped_call _ | Fn _ | Region_block _ -> Enters
  | Match { subjects; rules } -> Matches (subjects, rules)
  | Fault _ -> Faults
  | Operation _ | Integer_operation _ | Convert _ | Construct _ | New_ref _ | Read_ref _
  | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
  | Message_step _ | Decide _ ->
      Computes

let enters binding =
  match part binding with Enters -> true | Matches _ | Faults | Computes -> false

let faults binding =
  match part binding with Faults -> true | Enters | Matches _ | Computes -> false

(* Whether [block] enters nothing, the blocks it holds included. *)
let only_computes block =
  List.for_all (fun binding -> not (enters binding)) (Core_tree.bindings block)

(* Whether [rule] runs a block that only computes and then returns: one that
   faults saves its caller nothing. *)
let ends_at_once (rule : Core_ir.rule) =
  only_computes rule.body
  && List.for_all (fun binding -> not (faults binding)) rule.body.bindings

(* The bindings of [body] before its last, and the last with its match,
   where it is one whose result [body] returns. *)
let last_match (body : Core_ir.block) =
  match List.rev body.bindings with
  | last :: before when One_continuation.passes_position ~rest:[] last ~result:body.result -> (
      match part last with
      | Matches (subjects, rules) -> Some (List.rev before, last, subjects, rules)
      | Enters | Faults | Computes -> None)
  | _ :: _ | [] -> None

(* [split names layout func]: the head of [func], and the functions made of
   the arms that do more than compute, where [func] has the form for it. *)
let split names layout (func : Core_ir.func) =
  let arm_of_its_own span arms (rule : Core_ir.rule) =
    if only_computes rule.body then (arms, rule)
    else
      let name = Core_name.func_copy names func.name ~given:false in
      let arm, body = Core_ir.arm_as_function names func rule.body ~name ~span in
      (arm :: arms, { rule with body })
  in
  let fits (arm : Core_ir.func) =
    Layout.count layout (List.map Core_name.var_type arm.parameters)
    <= Call_limits.max_argument_words
  in
  match last_match func.body with
  | Some (before, last, subjects, rules)
    when only_computes { bindings = before; result = [] }
         && List.for_all
              (fun (rule : Core_ir.rule) ->
                Option.fold rule.guard ~none:true ~some:(fun (guard : Core_ir.guard) ->
                    only_computes guard.test))
              rules
         && List.exists ends_at_once rules ->
      let arms, rules = List.fold_left_map (arm_of_its_own last.span) [] rules in
      let last = { last with computation = Core_ir.Match { subjects; rules } } in
      if arms <> [] && List.for_all fits arms then
        Some (Core_ir.updated func ~bindings:(before @ [ last ]), List.rev arms)
      else None
  | Some _ | None -> None

(* The functions of [p] a run of which can be a tree of calls: each stands
   with others in a component of the graph of calls, or calls itself at two
   places or more. *)
let tree_recursive (p : Core_ir.program) =
  let nodes = Array.of_list p.functions in
  let branching component =
    match List.filter (fun node -> node < Array.length nodes) component with
    | [ node ] ->
        let func = nodes.(node) in
        let itself = List.filter (Core_name.same_func func.name) (sites_in func) in
        if List.compare_length_with itself 2 >= 0 then [ func.name ] else []
    | members -> List.map (fun node -> nodes.(node).name) members
  in
  Func_set.of_list
    (List.concat_map branching (Components.of_successors (graph nodes p.objects)))

(* The functions of [p] whose calls may each get a head, split. *)
let heads_within figures names layout continuations (p : Core_ir.program) =
  let counted names_in = counted_by_callee (List.concat_map names_in p.functions) in
  let named = counted names_in in
  let sites = counted sites_in in
  let tree_recursive = tree_recursive p in
  let entered_elsewhere =
    Func_set.of_list (p.entries @ List.filter_map closure_code p.objects)
  in
  let head_of (func : Core_ir.func) =
    match (Func_map.find_opt func.name sites, One_continuation.verdict continuations func.name) with
    | Some sites, Own
      when Func_map.find func.name named = sites
           && Option.is_none func.region
           && Func_set.mem func.name tree_recursive
           && not (One_continuation.is_loop continuations func.name)
           && not (Func_set.mem func.name entered_elsewhere) -> (
        match split names layout func with
        | Some (head, arms) when within_rule figures ~spread:figures.heads ~sites (own_nodes head) ->
            Some (func.name, (head, arms))
        | Some _ | None -> None)
    | Some _, (Own | In_place | Unreached) | None, _ -> None
  in
  Func_map.of_seq (List.to_seq (List.filter_map head_of p.functions))

(* [p] with the functions of [heads] split and a copy of its head at each
   call of one. *)
let with_heads names (p : Core_ir.program) heads =
  let copies = ref [] in
  let head_for_call callee =
    Option.map
      (fun ((head : Core_ir.func), _) ->
        let name = Core_name.func_copy names head.name ~given:true in
        copies := clone names head ~name :: !copies;
        name)
      (Func_map.find_opt callee heads)
  in
  let given_heads (func : Core_ir.func) =
    Core_ir.updated func
      ~bindings:(with_callees ~in_blocks:Core_ir.map_bodies head_for_call func.body.bindings)
  in
  let whole (func : Core_ir.func) =
    match Func_map.find_opt func.name heads with Some (_, arms) -> arms | None -> [ func ]
  in
  let functions = List.map given_heads (List.concat_map whole p.functions) in
  validated { p with functions = functions @ List.rev !copies }

(* The functions of [heads] whose split makes a function a call that was
   built in place in them, as one that two of their arms end in. *)
let that_make_calls continuations (p : Core_ir.program) heads output =
  let after = One_continuation.derive output in
  List.filter_map
    (fun (func : Core_ir.func) ->
      if Func_map.mem func.name heads then None
      else
        match
          (One_continuation.verdict continuations func.name, One_continuation.verdict after func.name)
        with
        | In_place, Own -> One_continuation.parent continuations func.name
        | (Own | In_place | Unreached), _ -> None)
    p.functions

let with_first_tests switch names layout checked =
  let p = Core_check.program checked in
  let continuations = One_continuation.derive checked in
  let rec given heads =
    if Func_map.is_empty heads then None
    else
      let output = with_heads names p heads in
      match that_make_calls continuations p heads output with
      | [] -> Some (within_limits layout output)
      | hosts -> given (List.fold_left (fun heads host -> Func_map.remove host heads) heads hosts)
  in
  match switch with
  | Test_in_callee -> None
  | Test_at_call figures -> given (heads_within figures names layout continuations p)
