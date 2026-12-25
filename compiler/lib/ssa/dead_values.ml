(* Dead_values: what gives only values that nothing reads, left out (see the
   interface). *)

module Var_set = Liveness.Var_set
module Label_set = Set.Make (Int)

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

let built_in_heap (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ -> None
  | Compute computation -> (
      match (computation, instruction.defined) with
      | Construct { constructor; payload; placement = Heap }, [ made ] ->
          Some (made, constructor, payload)
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | New_ref _ | Read_ref _
          | Construct { placement = Heap | In _; _ } | Write_ref _ | New_array _
          | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
          | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ),
          _ ) ->
          None)

let read_of_ref (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Read_flat { subject; constructor = _; field = _ } ->
      Option.map (fun value -> (value, Core_ir.Var subject)) (List.nth_opt instruction.defined 0)
  | Load_field _ | Write_flat _ | Enter_region _ | Leave_region _ -> None
  | Compute computation -> (
      match (computation, instruction.defined) with
      | Read_ref { ref; leaf = _ }, [ value ] -> Some (value, ref)
      | ( ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Fn _ | Call_value _ | Construct _ | New_ref _ | Read_ref _
          | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
          | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _
          | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ),
          _ ) ->
          None)

(* The value that [instruction] gives, and what it is made of, where giving it
   is all that the instruction does: a read of a ref, or an object built in the
   heap.  One built in a region takes some of the region's memory, which a
   program can see run out. *)
let only_gives instruction =
  match read_of_ref instruction with
  | Some (value, ref) -> Some (value, [ ref ])
  | None ->
      Option.map (fun (made, _, payload) -> (made, payload)) (built_in_heap instruction)

(* The values something reads.  A jump's argument is read only where the
   parameter it is passed to is, or is given, and what a value is read from or
   built of only where that value is, so the set grows to its least fixed
   point, and a parameter a loop only passes back to itself is not in it.  It
   counts a read in code that a known case never lets run, which liveness does
   not: the value must be defined there too. *)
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
let left_out (blocks : Ssa_ir.block array) =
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
