(* Written_places: the places of refs and arrays code may write (see the
   interface).

   Each function's own writes are found once and passed on to its callers, and
   on from each whose set grows: the sets only grow, within the leaves of the
   program's ref and array types, so this ends. *)

(* A leaf of the refs of a type, by its number, or the elements of the
   arrays of a type, as leaf 0. *)
module Place_set = Set.Make (struct
  type t = Core_type.leaf * int

  let compare (a, leaf) (b, other) =
    match Core_type.compare a b with 0 -> Int.compare leaf other | order -> order
end)

type t = Everything | Places of Place_set.t

let none = Places Place_set.empty

let union a b =
  match (a, b) with
  | Everything, _ | _, Everything -> Everything
  | Places a, Places b -> Places (Place_set.union a b)

let equal a b =
  match (a, b) with
  | Everything, Everything -> true
  | Places a, Places b -> Place_set.equal a b
  | Everything, Places _ | Places _, Everything -> false

(* The places of [places] that are not in [known]. *)
let without known places =
  match (known, places) with
  | Everything, _ -> none
  | Places _, Everything -> Everything
  | Places known, Places places -> Places (Place_set.diff places known)

(* The place [leaf] of [reference].  A constant that something is read from is
   an object of the image. *)
let place (reference : Core_ir.operand) leaf =
  match reference with
  | Var var -> (Core_name.var_type var, leaf)
  | Constant (Object { object_type; object_id = _ }) -> (object_type, leaf)
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
      Internal_error.unlocated "a scalar is read from or written to"

let holds places (read : Core_ir.computation) =
  let reads reference leaf =
    match places with
    | Everything -> true
    | Places places -> Place_set.mem (place reference leaf) places
  in
  match read with
  | Read_ref { ref; leaf } -> reads ref leaf
  | Read_element { indexed; index = _ } -> reads indexed 0
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
  | Fn _ | Call_value _ | Construct _ | New_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Write_element _ | Length _ | Load_window _
  | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
  | Decide _ | Region_block _ ->
      false

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

type functions = t Func_map.t

let of_func functions callee =
  match Func_map.find_opt callee functions with
  | Some places -> places
  | None -> Internal_error.unlocated "a call names a function the program does not have"

(* What [operation] writes, where [called] is what a function called by name
   does. *)
let written called (operation : Ssa_ir.operation) =
  match operation with
  | Load_field _ | Enter_region _ | Leave_region _ -> none
  | Read_flat _ | Write_flat _ -> Everything
  | Compute computation -> (
      match computation with
      | Write_ref { ref; leaf; value = _ } -> Places (Place_set.singleton (place ref leaf))
      | Write_element { array; index = _; value = _ } ->
          Places (Place_set.singleton (place array 0))
      | Call { callee; _ } | Call_with_environment { callee; _ } -> called callee
      | Call_value _ | Match _ | Decide _ | Region_block _ -> Everything
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Construct _ | New_ref _
      | Read_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
      | Message_step _ ->
          none)

let of_operation functions = written (of_func functions)

let written_at_end called (terminator : Ssa_ir.terminator) =
  match terminator with
  | Tail_call { callee; arguments = _ }
  | Tail_call_with_environment { callee; environment = _; arguments = _ } ->
      called callee
  | Tail_call_value _ -> Everything
  | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Fault _ -> none

(* What [func] writes itself, and the functions it calls by name. *)
let own_writes (func : Ssa_ir.func) =
  let callees = ref [] in
  let called callee =
    callees := callee :: !callees;
    none
  in
  let places =
    List.fold_left
      (fun places (block : Ssa_ir.block) ->
        List.fold_left
          (fun places (instruction : Ssa_ir.instruction) ->
            union places (written called instruction.operation))
          (union places (written_at_end called block.terminator))
          block.instructions)
      none func.blocks
  in
  (places, !callees)

let of_program (program : Ssa_ir.program) =
  let own =
    List.map (fun (func : Ssa_ir.func) -> (func.name, own_writes func)) program.functions
  in
  let callers =
    List.fold_left
      (fun callers (name, (_, callees)) ->
        List.fold_left
          (fun callers callee ->
            Func_map.update callee
              (fun others -> Some (name :: Option.value others ~default:[]))
              callers)
          callers callees)
      Func_map.empty own
  in
  (* [places] added to what [name] may write, and what of them is new to its
     callers' in turn, so each place passes each call once. *)
  let rec add functions = function
    | [] -> functions
    | (name, places) :: rest ->
        let before = of_func functions name in
        let added = without before places in
        if equal added none then add functions rest
        else
          let callers = Option.value (Func_map.find_opt name callers) ~default:[] in
          add
            (Func_map.add name (union before added) functions)
            (List.rev_append (List.map (fun caller -> (caller, added)) callers) rest)
  in
  add
    (List.fold_left (fun functions (name, _) -> Func_map.add name none functions) Func_map.empty own)
    (List.map (fun (name, (places, _)) -> (name, places)) own)
