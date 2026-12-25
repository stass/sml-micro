(* Recursion: the calls that may come back to their caller (see the
   interface).  A call comes back where what it calls can call the caller:
   where both are in one strongly connected component of the program's calls,
   in which one node more stands for a function value, which is any
   function. *)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

type callee = Named of Core_name.func | Value of Core_ir.operand

(* The component of each function's node and of the one of all values. *)
type t = { nodes : int Func_map.t; components : int array }

(* A function that is not in the program is as unknown as a value is. *)
let node nodes = function
  | Value _ -> 0
  | Named name -> Option.value (Func_map.find_opt name nodes) ~default:0

let called (instruction : Ssa_ir.instruction) =
  match instruction.operation with
  | Compute (Call { callee; _ } | Call_with_environment { callee; _ }) -> Some (Named callee)
  | Compute (Call_value { callee; _ }) -> Some (Value callee)
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Construct _ | New_ref _
      | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _
      | Write_element _ | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _
      | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      None

let tail_called (terminator : Ssa_ir.terminator) =
  match terminator with
  | Tail_call { callee; _ } | Tail_call_with_environment { callee; _ } -> Some (Named callee)
  | Tail_call_value { callee; _ } -> Some (Value callee)
  | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Fault _ -> None

let callees (func : Ssa_ir.func) =
  List.concat_map
    (fun (block : Ssa_ir.block) ->
      Option.to_list (tail_called block.terminator)
      @ List.filter_map called block.instructions)
    func.blocks

let called_values func =
  List.filter_map (function Named _ -> None | Value value -> Some value) (callees func)

let of_functions (functions : Ssa_ir.func list) =
  let nodes =
    List.fold_left
      (fun (nodes, next) (func : Ssa_ir.func) -> (Func_map.add func.name next nodes, next + 1))
      (Func_map.empty, 1) functions
    |> fst
  in
  let any = List.mapi (fun at _ -> at + 1) functions in
  let successors =
    Array.of_list (any :: List.map (fun func -> List.map (node nodes) (callees func)) functions)
  in
  let components = Array.make (Array.length successors) 0 in
  List.iteri
    (fun number held -> List.iter (fun node -> components.(node) <- number) held)
    (Components.of_successors successors);
  { nodes; components }

let comes_back { nodes; components } caller instruction =
  match called instruction with
  | None -> false
  | Some callee -> components.(node nodes callee) = components.(node nodes (Named caller))
