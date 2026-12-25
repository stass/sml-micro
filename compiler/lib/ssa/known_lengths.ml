(* Known_lengths: lengths that no pass over a loop reads again (see the
   interface).

   Per function, two walks.  The first moves each read a loop makes on every
   pass out to the block the loop is entered from, and on through the loops
   around it.  The second goes down the dominator tree and leaves out each
   read of a length the program has, renamed as it goes.  Entry point:
   program. *)

type switch = Reuse_lengths | Read_each_time

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Liveness.Var_set

(* What an instruction says of a length: it reads that of [indexed], or it
   makes [array] of [count] elements, or [vector] of the array [of_array];
   and to a build, which admits no other instruction while it is open. *)
type says =
  | Reads of { indexed : Core_ir.operand; length : Core_name.var }
  | Counts of { array : Core_name.var; count : Core_ir.operand }
  | Freezes of { vector : Core_name.var; of_array : Core_ir.operand }
  | Opens_build
  | Closes_build
  | Nothing

let says ({ operation; defined; place = _ } : Ssa_ir.instruction) =
  match operation with
  | Compute computation -> (
      match (computation, defined) with
      | Length indexed, [ length ] -> Reads { indexed; length }
      | New_array { length; placement = _; initial = _ }, [ array ] ->
          Counts { array; count = length }
      | New_zeroed_array { length; placement = _; element = _ }, [ array ] ->
          Counts { array; count = length }
      | Freeze of_array, [ vector ] -> Freezes { vector; of_array }
      | Build_step (Reserve _), _ -> Opens_build
      | Build_step (Seal _), _ -> Closes_build
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
          | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
          | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _
          | Build_step (Copy _ | Put _)
          | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ),
          _ ) ->
          Nothing)
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> Nothing

(* Moving *)

(* Whether a build stays open from one of [blocks] to the next. *)
let builds_across (blocks : Ssa_ir.block array) =
  let after opened instruction =
    match says instruction with
    | Opens_build -> true
    | Closes_build -> false
    | Reads _ | Counts _ | Freezes _ | Nothing -> opened
  in
  Array.exists
    (fun (block : Ssa_ir.block) -> List.fold_left after false block.instructions)
    blocks

(* The block each variable of [blocks] is defined in; what a closure captured
   is defined in none, and seen in all. *)
let homes (blocks : Ssa_ir.block array) =
  let homes = ref Var_map.empty in
  let home label var = homes := Var_map.add var label !homes in
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      List.iter (home label) block.parameters;
      List.iter
        (fun (instruction : Ssa_ir.instruction) -> List.iter (home label) instruction.defined)
        block.instructions)
    blocks;
  !homes

(* [blocks] with each length that a loop reads on every pass read before it.
   The array is a value from outside the loop, so what is defined outside it
   and seen at its header is seen at the end of the header's immediate
   dominator. *)
let moved_out ~comes_back (blocks : Ssa_ir.block array) =
  let calls_back (loop : Loops.loop) =
    List.exists
      (fun label -> loop.holds.(label) && List.exists comes_back blocks.(label).Ssa_ir.instructions)
      (List.init (Array.length blocks) Fun.id)
  in
  let loops =
    List.filter
      (fun (loop : Loops.loop) -> loop.header <> 0 && not (calls_back loop))
      (Loops.of_blocks blocks)
  in
  let homes = homes blocks in
  let { Dominators.idom; _ } =
    Dominators.of_successors
      (Array.map (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator) blocks)
  in
  let defined_in (loop : Loops.loop) var =
    match Var_map.find_opt var homes with Some home -> loop.holds.(home) | None -> false
  in
  (* Out of each loop that reads it on every pass, the inner ones first. *)
  let rec out indexed label =
    let leaves (loop : Loops.loop) =
      loop.each_pass.(label)
      && not (defined_in loop indexed)
    in
    match List.find_opt leaves loops with
    | Some loop -> out indexed idom.(loop.header)
    | None -> label
  in
  let moved = Array.make (Array.length blocks) [] in
  let kept =
    Array.mapi
      (fun label (block : Ssa_ir.block) ->
        let stays instruction =
          match says instruction with
          | Reads { indexed = Var indexed; length = _ } ->
              let target = out indexed label in
              if target <> label then moved.(target) <- instruction :: moved.(target);
              target = label
          | Reads { indexed = Constant _; length = _ }
          | Counts _ | Freezes _ | Opens_build | Closes_build | Nothing ->
              true
        in
        { block with instructions = List.filter stays block.instructions })
      blocks
  in
  Array.mapi
    (fun label (block : Ssa_ir.block) ->
      { block with instructions = block.instructions @ List.rev moved.(label) })
    kept

(* Reading once *)

let constant_length (objects : Core_ir.constant_object list) (operand : Core_ir.operand) =
  match operand with
  | Constant (Object { object_id; object_type = _ }) ->
      Option.map
        (fun count -> Number_work.integer_constant I32 (Exact.of_int count))
        (match (List.nth objects object_id).contents with
        | Elements elements -> Some (List.length elements)
        | Byte_string bytes -> Some (String.length bytes)
        | Construction _ | Closure _ | Singleton _ -> None)
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) | Var _ -> None

let read_once objects (blocks : Ssa_ir.block array) =
  let passed = Liveness.passed_by_exits blocks in
  let renamed = ref Var_map.empty in
  let resolve (operand : Core_ir.operand) =
    match operand with
    | Var var -> Option.value (Var_map.find_opt var !renamed) ~default:operand
    | Constant _ -> operand
  in
  let { Dominators.order; idom } =
    Dominators.of_successors
      (Array.map (fun (block : Ssa_ir.block) -> Liveness.successors block.terminator) blocks)
  in
  let length_of lengths (indexed : Core_ir.operand) =
    match indexed with
    | Var var -> Var_map.find_opt var lengths
    | Constant _ -> constant_length objects indexed
  in
  let step (lengths, kept) instruction =
    let instruction = Ssa_operands.instruction resolve instruction in
    let stays lengths = (lengths, instruction :: kept) in
    match says instruction with
    | Counts { array; count = Constant _ as count } -> stays (Var_map.add array count lengths)
    | Counts { array = _; count = Var _ } | Opens_build | Closes_build | Nothing -> stays lengths
    | Freezes { vector; of_array } ->
        stays
          (Option.fold (length_of lengths of_array) ~none:lengths ~some:(fun length ->
               Var_map.add vector length lengths))
    | Reads { indexed; length } -> (
        match (length_of lengths indexed, indexed) with
        | Some known, (Var _ | Constant _) when not (Var_set.mem length passed) ->
            renamed := Var_map.add length known !renamed;
            (lengths, kept)
        | None, Var array -> stays (Var_map.add array (Core_ir.Var length) lengths)
        | Some _, (Var _ | Constant _) | None, Constant _ -> stays lengths)
  in
  let at_end = Array.make (Array.length blocks) Var_map.empty in
  let blocks = Array.copy blocks in
  List.iter
    (fun label ->
      let block = blocks.(label) in
      let above = if label = 0 then Var_map.empty else at_end.(idom.(label)) in
      let lengths, instructions = List.fold_left step (above, []) block.instructions in
      at_end.(label) <- lengths;
      blocks.(label) <- { block with instructions = List.rev instructions })
    order;
  Array.map
    (fun (block : Ssa_ir.block) ->
      { block with
        instructions = List.map (Ssa_operands.instruction resolve) block.instructions;
        terminator = Ssa_operands.terminator resolve block.terminator })
    blocks

let func objects ~comes_back (func : Ssa_ir.func) =
  let blocks = Array.of_list func.blocks in
  let blocks =
    if builds_across blocks then blocks
    else moved_out ~comes_back:(comes_back func.name) blocks
  in
  { func with blocks = Array.to_list (read_once objects blocks) }

let program switch checked =
  match switch with
  | Read_each_time -> Ok checked
  | Reuse_lengths ->
      let program = Ssa_check.program checked in
      let comes_back = Recursion.comes_back (Recursion.of_functions program.functions) in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions = List.map (func program.objects ~comes_back) program.functions }
