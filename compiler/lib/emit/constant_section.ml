(* Constant_section: offsets first, from each object's payload size, which
   a vector's count and element description fix and a constructor's or a
   closure's shape states; then the bytes, where a constant that
   references another object needs that object's offset. *)

(* How an object's payload is laid out: a vector's elements by its
   element description, after the count word where it has one, a
   constructor's payload words in order, or none for a closure that
   captures nothing, or a byte string's count of bytes and then its
   bytes. *)
type payload =
  | Vector_payload of { element : Layout.element; count_word : bool }
  | Constructor_payload
  | No_payload
  | Byte_payload

type placed = {
  constant : Core_ir.constant_object;
  shape : int;
  payload : payload;
  payload_words : int;
  offset : int;
}

type t = placed array

type refusal = Too_large of { span : Span.t; bytes : int }

let describe refusal =
  match refusal with
  | Too_large { span; bytes } ->
      Printf.sprintf
        "%s: the value of this top-level binding takes %d bytes of constants, \
         more than an image holds or one object's header states"
        (Span.describe span) bytes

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

(* The shape of a constructor's object, and its payload words, which the
   shape's bitmap states. *)
let constructor_shape shapes (constant : Core_ir.constant_object)
    (constructor : Core_ir.constructor) =
  let shape =
    Layout.shape_id shapes
      (Constructor (constructor.datatype, constructor.index))
  in
  match (Layout.shape_of_id shapes shape).description with
  | Bitmap words -> (shape, List.length words)
  | Element _ | Named_array _ ->
      Internal_error.at constant.span "a constructor shape with no bitmap"

(* An object's shape, the layout of its payload and its payload words. *)
let place_object shapes (constant : Core_ir.constant_object) =
  match constant.contents with
  | Elements elements ->
      let shape, element = vector_shape shapes constant in
      let count_word = Layout.count_word element in
      ( shape,
        Vector_payload { element; count_word },
        (if count_word then 1 else 0)
        + data_words element (List.length elements) )
  | Construction { constructor; payload = _ } ->
      let shape, payload_words =
        constructor_shape shapes constant constructor
      in
      (shape, Constructor_payload, payload_words)
  | Singleton constructor ->
      let shape, payload_words =
        constructor_shape shapes constant constructor
      in
      if payload_words <> 0 then
        Internal_error.at constant.span
          "an image singleton whose shape gives its payload words";
      (shape, No_payload, 0)
  | Closure code -> (
      let shape = Layout.shape_id shapes (Closure code) in
      match (Layout.shape_of_id shapes shape).description with
      | Bitmap [] -> (shape, No_payload, 0)
      | Bitmap (_ :: _) | Element _ | Named_array _ ->
          Internal_error.at constant.span
            "a constant closure whose shape states captures")
  | Byte_string bytes ->
      ( (Image.builtin_shape_info Byte_string).id,
        Byte_payload,
        1 + data_words (Packed One_byte) (String.length bytes) )

let place shapes objects =
  let rec go offset placed = function
    | [] -> Ok (Array.of_list (List.rev placed))
    | (constant : Core_ir.constant_object) :: rest ->
        let shape, payload, payload_words = place_object shapes constant in
        let bytes = (Image.object_header_words + payload_words) * word_bytes in
        let next = offset + bytes in
        if payload_words > Image.element_payload_words
           || next > Image.max_constant_bytes
        then Error (Too_large { span = constant.span; bytes = next })
        else
          go next
            ({ constant; shape; payload; payload_words; offset } :: placed)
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
      Internal_error.unlocated
        "a reference to a constant object the program lacks"

let construction t id =
  match t.(id).constant.contents with
  | Construction { constructor; payload } -> (constructor, payload)
  | Singleton constructor -> (constructor, [])
  | Elements _ | Closure _ | Byte_string _ ->
      Internal_error.unlocated
        "a constructor read from a constant vector, closure or byte string"
  | exception Invalid_argument _ ->
      Internal_error.unlocated
        "a reference to a constant object the program lacks"

let same_constructor (a : Core_ir.constructor) (b : Core_ir.constructor) =
  Core_type.same_datatype a.datatype b.datatype && a.index = b.index

let singleton t constructor =
  let holds { constant; _ } =
    match constant.contents with
    | Singleton held -> same_constructor held constructor
    | Elements _ | Construction _ | Closure _ | Byte_string _ -> false
  in
  match Array.find_opt holds t with
  | Some placed -> placed.offset
  | None -> Internal_error.unlocated "an image singleton that the image lacks"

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

(* A vector's payload: the count word where it has one, then the
   elements. *)
let write_elements buffer ~words (constant : Core_ir.constant_object) elements
    (element : Layout.element) count_word =
  let count = List.length elements in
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
        elements;
      Buffer.add_bytes buffer data
  | Run run ->
      List.iter
        (fun leaves ->
          let element_words = List.concat_map words leaves in
          if List.compare_lengths element_words run <> 0 then
            Internal_error.at constant.span "a constant element of other words than its type";
          List.iter (put_word buffer) element_words)
        elements

let write_object buffer ~words placed =
  let { constant; shape; payload; payload_words; offset = _ } = placed in
  put_word buffer
    (payload_words lor (shape lsl Image.object_header_shape_shift));
  match (payload, constant.contents) with
  | Vector_payload { element; count_word }, Elements elements ->
      write_elements buffer ~words constant elements element count_word
  | Constructor_payload, Construction { constructor = _; payload } ->
      let written = List.concat_map words payload in
      if List.length written <> payload_words then
        Internal_error.at constant.span
          "a constructor's payload of other words than its shape";
      List.iter (put_word buffer) written
  | No_payload, (Singleton _ | Closure _) -> ()
  | Byte_payload, Byte_string bytes ->
      (* the padding after the last byte zero, as in every constant *)
      put_word buffer (String.length bytes);
      let data = Bytes.make ((payload_words - 1) * word_bytes) '\000' in
      Bytes.blit_string bytes 0 data 0 (String.length bytes);
      Buffer.add_bytes buffer data
  | (Vector_payload _ | Constructor_payload | No_payload | Byte_payload),
    (Elements _ | Construction _ | Singleton _ | Closure _ | Byte_string _) ->
      Internal_error.at constant.span "an object placed as other than it holds"

let bytes t ~words =
  let buffer = Buffer.create 64 in
  Array.iter (write_object buffer ~words) t;
  Buffer.contents buffer
