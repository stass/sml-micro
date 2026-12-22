type owner = Bytes of string | Text of Source_text.t

type t = { owner : owner; at : int; length : int }

let owner_size = function
  | Bytes bytes -> String.length bytes
  | Text text -> Source_text.length text

let owner_byte owner index =
  match owner with
  | Bytes bytes -> Char.code bytes.[index]
  | Text text -> Source_text.byte text index

let owner_bytes owner =
  match owner with
  | Bytes bytes -> bytes
  | Text _ -> String.init (owner_size owner) (fun index -> Char.chr (owner_byte owner index))

let same_owner a b =
  match (a, b) with
  | Bytes a, Bytes b -> a == b
  | Text a, Text b -> Source_text.compare a b = 0
  | Bytes _, Text _ | Text _, Bytes _ -> false

(* The size and the first bytes, so the work does not grow with the owner. *)
let hash_owner owner =
  let size = owner_size owner in
  let start = String.init (min 32 size) (fun index -> Char.chr (owner_byte owner index)) in
  Hashtbl.hash (size, start)

let inside ~limit ~at ~length = at >= 0 && length >= 0 && length <= limit - at

let of_owner owner = { owner; at = 0; length = 8 * owner_size owner }

let of_bytes bytes = of_owner (Bytes bytes)
let of_text text = of_owner (Text text)

let view bytes ~at ~length =
  if inside ~limit:(8 * String.length bytes) ~at ~length then
    { owner = Bytes bytes; at; length }
  else invalid_arg "Bit_string.view: outside the owner"

let length value = value.length
let owner value = value.owner
let at value = value.at

let bit value position =
  if position < 0 || position >= value.length then
    invalid_arg "Bit_string.bit: outside the value"
  else
    let p = value.at + position in
    (owner_byte value.owner (p / 8) lsr (7 - (p mod 8))) land 1

let sub value ~at ~length =
  if inside ~limit:value.length ~at ~length then
    { value with at = value.at + at; length }
  else invalid_arg "Bit_string.sub: outside the value"

let unsigned value ~at ~count =
  let rec from i acc =
    if i = count then acc
    else
      from (i + 1)
        (Exact.add
           (Exact.shift_left acc 1)
           (Exact.of_int (bit value (at + i))))
  in
  from 0 Exact.zero

let to_text value =
  match value.owner with
  | Text text when value.length = 8 * Source_text.length text -> Some text
  | Bytes _ | Text _ ->
      if value.length mod 8 <> 0 then None
      else
        Source_text.of_utf_8
          (String.init (value.length / 8) (fun index ->
               match Exact.to_small_int (unsigned value ~at:(8 * index) ~count:8) with
               | Some byte -> Char.chr byte
               | None -> Internal_error.unlocated "eight bits past an int"))
