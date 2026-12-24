(* Constant_objects: the objects that a function builds of constants alone,
   built by the compiler (see the interface).

   Each function's blocks are visited in reverse postorder, so what a payload
   leaf stands for is known before the construction that reads it.  What
   nothing reads is left out first, so the image holds no object for it. *)

type switch = Hold_in_image | Build_each

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Liveness.Var_set

(* By a constructor and the constants it is applied to. *)
module Construction_map = Map.Make (struct
  type t = Core_ir.constructor * Core_ir.constant list

  let compare (a, payload) (b, other) =
    match Core_tree.compare_constructor a b with
    | 0 -> List.compare Core_tree.compare_constant payload other
    | order -> order
end)

(* The program's objects, the last first, how many they are, and the numbers
   of the constructions among them. *)
type image = {
  mutable objects : Core_ir.constant_object list;
  mutable count : int;
  mutable built : int Construction_map.t;
}

let hold image (object_ : Core_ir.constant_object) =
  image.objects <- object_ :: image.objects;
  image.count <- image.count + 1;
  match object_.contents with
  | Construction { constructor; payload } ->
      image.built <-
        Construction_map.add (constructor, payload) object_.object_id image.built
  | Elements _ | Singleton _ | Closure _ | Byte_string _ -> ()

(* The object of [constructor] applied to [payload], first built at [span]. *)
let object_of image span (constructor : Core_ir.constructor) payload : Core_ir.constant =
  let object_type : Core_type.leaf = Datatype constructor.datatype in
  match Construction_map.find_opt (constructor, payload) image.built with
  | Some object_id -> Object { object_id; object_type }
  | None ->
      let object_id = image.count in
      let contents = Core_ir.Construction { constructor; payload } in
      hold image { object_id; object_type; contents; span };
      Object { object_id; object_type }

let constants operands =
  let constant (operand : Core_ir.operand) =
    match operand with Constant constant -> Some constant | Var _ -> None
  in
  let found = List.filter_map constant operands in
  if List.compare_lengths found operands = 0 then Some found else None

(* [objects] are the constants that stand for a value everywhere, [in_slots]
   those that do in a payload alone. *)
type known = {
  mutable objects : Core_ir.operand Var_map.t;
  mutable in_slots : Core_ir.operand Var_map.t;
}

let read values (operand : Core_ir.operand) =
  match operand with
  | Var var -> Option.value (Var_map.find_opt var values) ~default:operand
  | Constant _ -> operand

(* Whether [instruction], whose operands are resolved, stays: whether it is no
   construction that the image holds.  What it makes is noted in [known] where
   it is a constant. *)
let stays image layout ~named known (instruction : Ssa_ir.instruction) =
  match Dead_values.built_in_heap instruction with
  | None -> true
  | Some (made, constructor, payload) -> (
      match constants (List.map (read known.in_slots) payload) with
      | None -> true
      | Some payload -> (
          match Layout.placement layout constructor.datatype constructor.index with
          | Object_built when not (Var_set.mem made named) ->
              let object_ = object_of image (Place.span instruction.place) constructor payload in
              known.objects <- Var_map.add made (Core_ir.Constant object_) known.objects;
              false
          | In_slots ->
              let words = Core_ir.Constructed { constructor; payload } in
              known.in_slots <- Var_map.add made (Core_ir.Constant words) known.in_slots;
              true
          | Object_built | Image_singleton -> true))

let func image layout (func : Ssa_ir.func) =
  let blocks = Dead_values.left_out (Array.of_list func.blocks) in
  let named = Liveness.passed_by_exits blocks in
  let successors (block : Ssa_ir.block) = Switch_folding.successors block.terminator in
  let { Dominators.order; idom = _ } =
    Dominators.of_successors (Array.map successors blocks)
  in
  let known = { objects = Var_map.empty; in_slots = Var_map.empty } in
  let resolved instruction = Ssa_operands.instruction (read known.objects) instruction in
  List.iter
    (fun label ->
      let block = blocks.(label) in
      let instructions =
        List.filter_map
          (fun instruction ->
            let instruction = resolved instruction in
            if stays image layout ~named known instruction then Some instruction else None)
          block.instructions
      in
      blocks.(label) <- { block with instructions })
    order;
  let block (block : Ssa_ir.block) =
    { block with terminator = Ssa_operands.terminator (read known.objects) block.terminator }
  in
  Switch_folding.tidied { func with blocks = List.map block (Array.to_list blocks) }

let program switch layout checked =
  match switch with
  | Build_each -> Ok checked
  | Hold_in_image ->
      let program = Ssa_check.program checked in
      let image = { objects = []; count = 0; built = Construction_map.empty } in
      List.iter (hold image) program.objects;
      let functions = List.map (func image layout) program.functions in
      Ssa_check.check (Ssa_check.captures_held checked)
        { program with functions; objects = List.rev image.objects }
