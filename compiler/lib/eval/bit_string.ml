type t = { owner : string; at : int; length : int }

let inside ~limit ~at ~length = at >= 0 && length >= 0 && length <= limit - at

let view owner ~at ~length =
  if inside ~limit:(8 * String.length owner) ~at ~length then
    { owner; at; length }
  else invalid_arg "Bit_string.view: outside the owner"

let of_bytes owner = view owner ~at:0 ~length:(8 * String.length owner)

let length value = value.length
let owner value = value.owner
let at value = value.at

let bit value position =
  if position < 0 || position >= value.length then
    invalid_arg "Bit_string.bit: outside the value"
  else
    let p = value.at + position in
    (Char.code value.owner.[p / 8] lsr (7 - (p mod 8))) land 1

let sub value ~at ~length =
  if inside ~limit:value.length ~at ~length then
    { value with at = value.at + at; length }
  else invalid_arg "Bit_string.sub: outside the value"
