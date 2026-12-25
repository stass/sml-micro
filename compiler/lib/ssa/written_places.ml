(* Written_places: the places of refs and arrays code may write (see the
   interface).

   Each function's own writes are found once and passed on to its callers, and
   on from each whose set grows: the sets only grow, within the leaves of the
   program's ref and array types, so this ends. *)

(* A leaf of the refs of a class, by its number, or the elements of the arrays of
   one, as leaf 0; or a flat ref, at a field of a constructor's objects.  The type
   tells apart what a program's classes do not, where they are not asked. *)
type place = { holder : Core_type.leaf; objects : int; constructor : int option; number : int }

module Place_set = Set.Make (struct
  type t = place

  let compare a b =
    match Core_type.compare a.holder b.holder with
    | 0 ->
        compare (a.objects, a.constructor, a.number) (b.objects, b.constructor, b.number)
    | order -> order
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
let place objects ?constructor (reference : Core_ir.operand) number =
  let holder =
    match reference with
    | Var var -> Core_name.var_type var
    | Constant (Object { object_type; object_id = _ }) -> object_type
    | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
        Internal_error.unlocated "a scalar is read from or written to"
  in
  { holder; objects = Separate_objects.class_of objects reference; constructor; number }

let flat_place objects (subject : Core_name.var) (constructor : Core_ir.constructor) field =
  place objects ~constructor:constructor.index (Var subject) field

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

type functions = { by_func : t Func_map.t; objects : Separate_objects.t }

let holds_place places place =
  match places with Everything -> true | Places places -> Place_set.mem (Lazy.force place) places

let holds_flat { objects; by_func = _ } places subject constructor field =
  holds_place places (lazy (flat_place objects subject constructor field))

let holds { objects; by_func = _ } places (read : Core_ir.computation) =
  let reads reference leaf = holds_place places (lazy (place objects reference leaf)) in
  match read with
  | Read_ref { ref; leaf } -> reads ref leaf
  | Read_element { indexed; index = _; addend = _ } -> reads indexed 0
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Call_with_environment _
  | Fn _ | Call_value _ | Construct _ | New_ref _ | Write_ref _ | New_array _
  | New_zeroed_array _ | Freeze _ | Write_element _ | Length _ | Load_window _
  | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _
  | Decide _ | Region_block _ | Scoped_call _ ->
      false

let of_func functions callee =
  match Func_map.find_opt callee functions with
  | Some places -> places
  | None -> Internal_error.unlocated "a call names a function the program does not have"

(* What [operation] writes, where [called] is what a function called by name
   does. *)
let written objects called (operation : Ssa_ir.operation) =
  match operation with
  | Load_field _ | Read_flat _ | Enter_region _ | Leave_region _ -> none
  | Write_flat { subject; constructor; field; value = _ } ->
      Places (Place_set.singleton (flat_place objects subject constructor field))
  | Compute computation -> (
      match computation with
      | Write_ref { ref; leaf; value = _ } -> Places (Place_set.singleton (place objects ref leaf))
      | Write_element { array; index = _; addend = _; value = _ } ->
          Places (Place_set.singleton (place objects array 0))
      | Call { callee; _ } | Call_with_environment { callee; _ } -> called callee
      | Call_value _ | Match _ | Decide _ | Region_block _ | Scoped_call _ -> Everything
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Fn _ | Construct _ | New_ref _
      | Read_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
      | Message_step _ ->
          none)

let of_operation { by_func; objects } = written objects (of_func by_func)

let written_at_end called (terminator : Ssa_ir.terminator) =
  match terminator with
  | Tail_call { callee; arguments = _ }
  | Tail_call_with_environment { callee; environment = _; arguments = _ } ->
      called callee
  | Tail_call_value _ -> Everything
  | Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Fault _ -> none

(* What [func] writes itself, and the functions it calls by name. *)
let own_writes objects (func : Ssa_ir.func) =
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
            union places (written objects called instruction.operation))
          (union places (written_at_end called block.terminator))
          block.instructions)
      none func.blocks
  in
  (places, !callees)

let of_program switch (program : Ssa_ir.program) =
  let objects = Separate_objects.of_program switch program in
  let own =
    List.map (fun (func : Ssa_ir.func) -> (func.name, own_writes objects func)) program.functions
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
  let nothing =
    List.fold_left (fun functions (name, _) -> Func_map.add name none functions) Func_map.empty own
  in
  let by_func = add nothing (List.map (fun (name, (places, _)) -> (name, places)) own) in
  { objects; by_func }

let like { objects; by_func = _ } = Separate_objects.like objects
