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

(* The number of bytes of [value], which must be whole ones. *)
let byte_count value =
  if value.length mod 8 = 0 then value.length / 8
  else invalid_arg "Bit_string: a value that is not whole bytes"

(* The byte at [index], inside the value, wherever it starts in its owner. *)
let byte value index =
  let first = (value.at / 8) + index and shift = value.at mod 8 in
  if shift = 0 then owner_byte value.owner first
  else
    ((owner_byte value.owner first lsl shift)
    lor (owner_byte value.owner (first + 1) lsr (8 - shift)))
    land 0xFF

let bytes value = String.init (byte_count value) (fun index -> Char.chr (byte value index))

let compare_bytes a b =
  let a_count = byte_count a and b_count = byte_count b in
  let shorter = min a_count b_count in
  let rec from index =
    if index = shorter then Int.compare a_count b_count
    else
      match Int.compare (byte a index) (byte b index) with
      | 0 -> from (index + 1)
      | order -> order
  in
  from 0

let to_text value =
  match value.owner with
  | Text text when value.length = 8 * Source_text.length text -> Some text
  | Bytes _ | Text _ ->
      if value.length mod 8 <> 0 then None else Source_text.of_utf_8 (bytes value)
