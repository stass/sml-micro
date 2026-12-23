(* The packing of values into the words and layouts of an image. *)

let placed ~writer (field : Image.word_field) value =
  let info = Image.word_field_info field in
  if value < 0 || value >= 1 lsl info.width then
    invalid_arg
      (Printf.sprintf "%s: %s %d does not fit its field" writer info.name value);
  value lsl info.shift

let byte value i = (value lsr (8 * i)) land 0xFF

let add buffer ~bytes value =
  for i = 0 to bytes - 1 do
    Buffer.add_uint8 buffer (byte value i)
  done

let put bytes ~writer ~base (field : Image.field) value =
  if value < 0 || value >= 1 lsl (8 * field.size) then
    invalid_arg
      (Printf.sprintf "%s: %d does not fit a %d-byte field" writer value field.size);
  for i = 0 to field.size - 1 do
    Bytes.set_uint8 bytes (base + field.offset + i) (byte value i)
  done
