(* Shape_entries: each of Layout's shapes as an entry of the shape
   section, one for one and in the same order, so the entry at index x is
   the shape of ID x plus the built-in shapes, as Layout numbers it. *)

let payload words : Shape_section.payload =
  { slots = List.length words; bitmap = Layout.bitmap words }

(* Step 7: a boxed constructor's number is stored in its shape. *)
let tag (subject : Layout.subject) =
  match subject with
  | Constructor (_, number) -> number
  | Object _ | Closure _ -> Internal_error.unlocated "a constructor shape of no constructor"

(* A closure shape names the function its closures' calls enter. *)
let code (subject : Layout.subject) =
  match subject with
  | Closure code -> code
  | Constructor _ | Object _ -> Internal_error.unlocated "a closure shape of no closure code"

let entry ~function_id (shape : Layout.shape) : Shape_section.entry =
  match (shape.kind, shape.description) with
  | Shape_kind_constructor, Bitmap words ->
      Constructor { tag = tag shape.subject; payload = payload words }
  | Shape_kind_cell, Bitmap words -> Cell (payload words)
  | Shape_kind_closure, Bitmap words ->
      Closure { function_id = function_id (code shape.subject); payload = payload words }
  | Shape_kind_array, Element (Packed One_byte) -> Packed_array One_byte
  | Shape_kind_array, Element (Packed Two_bytes) -> Packed_array Two_bytes
  | Shape_kind_array, Element (Run words) -> Run_array (payload words)
  | Shape_kind_vector, Named_array { array } -> Vector { array }
  | ( ( Shape_kind_constructor | Shape_kind_cell | Shape_kind_closure
      | Shape_kind_array | Shape_kind_vector ),
      (Bitmap _ | Element (Packed (One_byte | Two_bytes) | Run _) | Named_array _) ) ->
      Internal_error.unlocated
        "a shape whose description its kind does not read"

let entries ~function_id shapes = List.map (entry ~function_id) (Layout.shape_list shapes)
