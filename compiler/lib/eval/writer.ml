type t = { capacity : int; written : Buffer.t }

type refusal = Too_large | Full

let make ~capacity =
  if capacity < 0 then invalid_arg "Writer.make: a negative capacity";
  { capacity; written = Buffer.create capacity }

let room { capacity; written } ~bytes =
  if bytes > capacity then Error Too_large
  else if bytes > capacity - Buffer.length written then Error Full
  else Ok ()

let append writer value =
  let bytes = Bit_string.bytes value in
  match room writer ~bytes:(String.length bytes) with
  | Ok () -> Buffer.add_string writer.written bytes
  | Error (Too_large | Full) -> invalid_arg "Writer.append: a value without room"

let contents { written; capacity = _ } = Buffer.contents written
