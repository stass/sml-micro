(* Instruction: an instruction and its encoding as bytes.

   An instruction is its opcode and the value of each operand its opcode
   names.  Its bytes are the opcode's number, one byte for each operand
   field, A and B, to which the opcode's row gives a role, then the bytes of
   the row's trailing kind: a trailing unit, least significant byte first,
   and for some kinds one byte more, or two.  [layout] gives each operand its place
   among them, and [encode] and [decode] both read it, so they cannot
   disagree.  No number of a place is written here: the byte of a field, the
   bytes of a trailing kind and of its unit, the fields of a window and the
   length of an instruction come from the generated tables of spec/isa.

   One encoding.  The opcode gives the length and the place of every
   operand, and an operand has one spelling as bits, so decode (encode t) is
   t, and every run of bytes that decodes is the encoding of what it decodes
   to.  [decode] checks the rules of the first pass that the bytes alone
   decide, in rank order: undefined_opcode, truncated_instruction,
   unused_field_nonzero.  The other rules belong to admission: they need a
   frame, the function table, the shape table, a role or the whole function,
   and immediate_out_of_range refuses an instruction that has an encoding,
   so a test can write SHR r0,40 to be refused.

   Entry points: [make], [encode], [decode].  Callers: Asm, Dis, Emit. *)

type operand =
  | Slot_a
  | Slot_b
  | Immediate
  | Constant
  | Delta
  | Function
  | Shape
  | Descriptor
  | Need
  | Word_index
  | Addend
  | Index_slot
  | Operation
  | Width
  | Displacement

type t = { opcode : Isa.opcode; values : int list }

type range = { low : int; high : int }

(* The bits that hold an operand: [width] bits, from bit [shift] of the
   number that the [bytes] bytes at byte [at] of the instruction hold, least
   significant byte first. *)
type place = { at : int; bytes : int; shift : int; width : int }

let byte at = { at; bytes = 1; shift = 0; width = 8 }

let trailing_unit at =
  { at; bytes = Isa.trailing_unit_bytes; shift = 0; width = 8 * Isa.trailing_unit_bytes }

let window at field =
  let { Isa_types.shift; width; _ } : Isa_types.window_field_info =
    Isa.window_field_info field
  in
  { (trailing_unit at) with shift; width }

(* A counted operand names the B slots from A that a return or a tail call
   moves; it names none when B is 0. *)
let is_counted role = (Isa.operand_info role).counted

(* The operand in an operand field whose role is [role]: an immediate, the
   slot the field names, or none, and then the field has no byte. *)
let field_operand role field slot =
  let { Isa_types.reads; writes; immediate; counted; _ } = Isa.operand_info role in
  let place = byte (Isa.operand_field_info field).at in
  if immediate then [ (Immediate, place) ]
  else if reads > 0 || writes > 0 || counted then [ (slot, place) ]
  else []

(* The operands of a trailing kind whose bytes start at [at]. *)
let trailing_operands (trailing : Isa.trailing) ~at =
  let unit = trailing_unit at in
  let byte_after = byte (at + unit.bytes) in
  match trailing with
  | Trailing_none -> []
  | Trailing_k -> [ (Constant, unit) ]
  | Trailing_s -> [ (Delta, unit) ]
  | Trailing_fn -> [ (Function, unit) ]
  | Trailing_shape -> [ (Shape, unit) ]
  | Trailing_descriptor -> [ (Descriptor, unit) ]
  | Trailing_field -> [ (Shape, unit); (Word_index, byte_after) ]
  | Trailing_field_addend ->
    [ (Shape, unit); (Word_index, byte_after); (Addend, byte (at + unit.bytes + 1)) ]
  | Trailing_indexed -> [ (Shape, unit); (Index_slot, byte_after) ]
  | Trailing_indexed_addend ->
    [ (Shape, unit); (Index_slot, byte_after); (Addend, byte (at + unit.bytes + 1)) ]
  | Trailing_byte_at -> [ (Index_slot, byte at); (Addend, byte (at + 1)) ]
  | Trailing_operation -> [ (Need, unit); (Operation, byte_after) ]
  | Trailing_window ->
    [ (Width, window at Isa_types.Width);
      (Displacement, window at Isa_types.Displacement) ]

(* Each operand of [opcode] and its place, in the order of the bytes.  A
   row has at most one immediate, so no operand occurs twice. *)
let layout opcode =
  let info = Isa.opcode_info opcode in
  let trailing_bytes = (Isa.trailing_info info.trailing).bytes in
  field_operand info.a A Slot_a
  @ field_operand info.b B Slot_b
  @ trailing_operands info.trailing ~at:(info.length - trailing_bytes)

let operands opcode = List.map fst (layout opcode)

let length t = (Isa.opcode_info t.opcode).length

let value t operand =
  let rec find operands values =
    match (operands, values) with
    | named :: _, value :: _ when named = operand -> value
    | _ :: operands, _ :: values -> find operands values
    | [], _ | _, [] -> invalid_arg "Instruction.value: the opcode has no such operand"
  in
  find (operands t.opcode) t.values

let range operand =
  let of_bits width = { low = 0; high = (1 lsl width) - 1 } in
  let signed width =
    let half = 1 lsl (width - 1) in
    { low = -half; high = half - 1 }
  in
  match operand with
  | Slot_a | Slot_b | Immediate | Word_index | Index_slot | Operation -> of_bits 8
  | Constant | Function | Shape | Descriptor | Need -> of_bits (8 * Isa.trailing_unit_bytes)
  | Delta -> signed (8 * Isa.trailing_unit_bytes)
  | Addend -> signed 8
  | Width -> { low = 1; high = Isa.window_bits_max }
  | Displacement -> { low = 0; high = Isa.window_displacement_max }

let within operand value =
  let { low; high } = range operand in
  low <= value && value <= high

(* A counted A names no slot when its count is 0, so it is 0 then. *)
let names_uncounted_slot t =
  is_counted (Isa.opcode_info t.opcode).a
  && value t Immediate = 0
  && value t Slot_a <> 0

(* Each operand's value is asked once, so the value checked is the value
   kept. *)
let make opcode value_of =
  let given = List.map (fun operand -> (operand, value_of operand)) (operands opcode) in
  match List.find_opt (fun (operand, value) -> not (within operand value)) given with
  | Some (operand, _) -> Error operand
  | None ->
    let t = { opcode; values = List.map snd given } in
    if names_uncounted_slot t then Error Slot_a else Ok t

(* A value as the bits its place holds, and back: a delta and an addend are in two's
   complement, a window's width is stored less one, and every other value is
   itself. *)
let bits_of_value operand { width; _ } value =
  match operand with
  | Width -> value - 1
  | Delta | Addend -> value land ((1 lsl width) - 1)
  | Slot_a | Slot_b | Immediate | Constant | Function | Shape | Descriptor
  | Need | Word_index | Index_slot | Operation | Displacement ->
    value

let value_of_bits operand { width; _ } bits =
  match operand with
  | Width -> bits + 1
  | Delta | Addend -> if bits < 1 lsl (width - 1) then bits else bits - (1 lsl width)
  | Slot_a | Slot_b | Immediate | Constant | Function | Shape | Descriptor
  | Need | Word_index | Index_slot | Operation | Displacement ->
    bits

let encode t =
  let code = Bytes.make (length t) '\000' in
  Bytes.set_uint8 code 0 (Isa.opcode_info t.opcode).number;
  let put (operand, place) value =
    let number = bits_of_value operand place value lsl place.shift in
    for i = 0 to place.bytes - 1 do
      let at = place.at + i in
      let byte = (number lsr (8 * i)) land 0xFF in
      Bytes.set_uint8 code at (Bytes.get_uint8 code at lor byte)
    done
  in
  List.iter2 put (layout t.opcode) t.values;
  Bytes.to_string code

(* The value of an operand of the instruction at [pc], whose bytes are all
   there. *)
let read code ~pc (operand, place) =
  let number = ref 0 in
  for i = place.bytes - 1 downto 0 do
    number := (!number lsl 8) lor Char.code code.[pc + place.at + i]
  done;
  let bits = (!number lsr place.shift) land ((1 lsl place.width) - 1) in
  value_of_bits operand place bits

let decode code ~pc : (t, Isa.reason) result =
  match Isa.opcode_of_number (Char.code code.[pc]) with
  | None -> Error Undefined_opcode
  | Some opcode ->
    if (Isa.opcode_info opcode).length > String.length code - pc then
      Error Truncated_instruction
    else
      let t = { opcode; values = List.map (read code ~pc) (layout opcode) } in
      if names_uncounted_slot t then Error Unused_field_nonzero else Ok t
