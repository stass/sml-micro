(* Code_units: a code section as bytes, read and written one code unit at a
   time.

   A unit is Isa.code_unit_bytes bytes, least significant byte first: the
   image format stores every multibyte integer little-endian.  [of_bytes]
   is the one constructor of [t], so a [t] always holds whole units and no
   more of them than Image.max_code_units, and [get] needs no check beyond
   its index.

   Callers: Instruction (decode), Dis (reads a code section), Asm (writes
   one). *)

type t = { bytes : string; count : int }

let max_bytes = Image.max_code_units * Isa.code_unit_bytes

let of_bytes bytes =
  let byte_count = String.length bytes in
  let count = byte_count / Isa.code_unit_bytes in
  let whole = byte_count mod Isa.code_unit_bytes = 0 in
  if whole && count <= Image.max_code_units then Some { bytes; count }
  else None

let to_string units = units.bytes
let count units = units.count

let get units pc =
  let first = pc * Isa.code_unit_bytes in
  let value = ref 0 in
  for i = Isa.code_unit_bytes - 1 downto 0 do
    value := (!value lsl 8) lor Char.code units.bytes.[first + i]
  done;
  !value

let add buffer unit =
  for i = 0 to Isa.code_unit_bytes - 1 do
    Buffer.add_char buffer (Char.chr ((unit lsr (8 * i)) land 0xFF))
  done
