(* Constant_section: offsets first, from each object's payload size, which
   its count and its element description fix; then the bytes, where an
   element that references another object needs that object's offset. *)

type placed = {
  constant : Core_ir.constant_object;
  shape : int;
  element : Layout.element;
  count_word : bool;
  payload_words : int;
  offset : int;
}

type t = placed array

type refusal =
  | Too_large of { span : Span.t; bytes : int }
  | Not_compiled of { span : Span.t; what : Select.not_compiled }

let describe refusal =
  match refusal with
  | Too_large { span; bytes } ->
      Printf.sprintf
        "%s: the value of this top-level binding takes %d bytes of constants, \
         more than an image holds or one object's header states"
        (Span.describe span) bytes
  | Not_compiled { span; what } ->
      Printf.sprintf "%s: %s is not compiled yet" (Span.describe span)
        (Select.describe_not_compiled what)

let empty = [||]

let word_bytes = Image.word_bytes

(* The element description of a vector's type: the one of the array its
   shape names. *)
let vector_shape shapes (constant : Core_ir.constant_object) =
  let shape = Layout.shape_id shapes (Object constant.object_type) in
  match (Layout.shape_of_id shapes shape).description with
  | Named_array { array } -> (
      match (Layout.shape_of_id shapes array).description with
      | Element element -> (shape, element)
      | Bitmap _ | Named_array _ ->
          Internal_error.at constant.span "a vector of an array with no element")
  | Bitmap _ | Element _ ->
      Internal_error.at constant.span "a constant object that is no vector"

let data_words element count =
  match element with
  | Layout.Packed width ->
      ((count * Layout.packed_bytes width) + word_bytes - 1) / word_bytes
  | Run words -> count * List.length words

let place layout shapes objects =
  let rec go offset placed = function
    | [] -> Ok (Array.of_list (List.rev placed))
    | (constant : Core_ir.constant_object) :: rest -> (
        match
          List.find_map (List.find_map (Select.constant_not_compiled layout)) constant.elements
        with
        | Some what -> Error (Not_compiled { span = constant.span; what })
        | None -> fits offset placed constant rest)
  and fits offset placed (constant : Core_ir.constant_object) rest =
        let shape, element = vector_shape shapes constant in
        let count_word = Layout.count_word element in
        let payload_words =
          (if count_word then 1 else 0)
          + data_words element (List.length constant.elements)
        in
        let bytes = (Image.object_header_words + payload_words) * word_bytes in
        let next = offset + bytes in
        if payload_words > Image.element_payload_words
           || next > Image.max_constant_bytes
        then Error (Too_large { span = constant.span; bytes = next })
        else
          go next
            ({ constant; shape; element; count_word; payload_words; offset }
            :: placed)
            rest
  in
  let numbered =
    List.for_all2
      (fun (constant : Core_ir.constant_object) id -> constant.object_id = id)
      objects
      (List.init (List.length objects) Fun.id)
  in
  if not numbered then
    Internal_error.unlocated "constant objects out of the order of their numbers"
  else go 0 [] objects

let reference t id =
  match t.(id) with
  | placed -> (1 lsl Image.image_reference_bit) lor placed.offset
  | exception Invalid_argument _ ->
      Internal_error.unlocated "a reference to a constant object the program lacks"

(* Little-endian, as every word of the image. *)
let put_word buffer word =
  for i = 0 to word_bytes - 1 do
    Buffer.add_char buffer (Char.chr ((word lsr (8 * i)) land 0xFF))
  done

let element_value span (constant : Core_ir.constant) =
  match constant with
  | Integer { value; _ } -> (
      match Exact.to_small_int value with
      | Some value -> value
      | None -> Internal_error.at span "a packed element of no small integer")
  | Char character -> Source_text.ordinal character
  | Float _ | Bool _ | Constructed _ | Object _ ->
      Internal_error.at span "a packed element of no integer"

let write_object buffer ~words placed =
  let { constant; shape; element; count_word; payload_words; offset = _ } =
    placed
  in
  let count = List.length constant.elements in
  put_word buffer
    (payload_words lor (shape lsl Image.object_header_shape_shift));
  if count_word then put_word buffer count;
  match element with
  | Packed width ->
      let width = Layout.packed_bytes width in
      let data = Bytes.make (data_words element count * word_bytes) '\000' in
      List.iteri
        (fun index leaves ->
          match leaves with
          | [ leaf ] ->
              let value = element_value constant.span leaf in
              for i = 0 to width - 1 do
                Bytes.set data
                  ((index * width) + i)
                  (Char.chr ((value asr (8 * i)) land 0xFF))
              done
          | _ -> Internal_error.at constant.span "a packed element of several leaves")
        constant.elements;
      Buffer.add_bytes buffer data
  | Run run ->
      List.iter
        (fun leaves ->
          let element_words = List.concat_map words leaves in
          if List.compare_lengths element_words run <> 0 then
            Internal_error.at constant.span "a constant element of other words than its type";
          List.iter (put_word buffer) element_words)
        constant.elements

let bytes t ~words =
  let buffer = Buffer.create 64 in
  Array.iter (write_object buffer ~words) t;
  Buffer.contents buffer
