(* Instruction: an instruction of the bring-up slice in its one normal form,
   and its encoding as code units.

   The normal form is an opcode, operands A and B and the values of the
   trailing units, with 0 in every field the opcode does not use.  Each
   field's role is the opcode's row in spec/isa (Isa.operand_info): a slot
   operand, an immediate (B's number) or unused.  The trailing kind's count
   of units (Isa.trailing_info) sets the instruction's length; a field's
   two units are a shape ID, in [imm], then a word index, in [index].  The
   word is (op << 8) | (A << 4) | B and the WIDE prefix is the unit FF AB,
   but no position, width or byte is written here: each comes from the
   generated tables of spec/isa (Isa.word_field_info, Isa.wide_prefix,
   Isa.code_unit_bytes).  A prefix holds the high part of each operand in
   the same field that holds the low part in the word, so an operand of a
   w-bit field ranges over 2w bits: 16a + A for the 4-bit fields.

   One encoding.  [encode] writes a prefix exactly when an operand is above
   what its field holds, so it never writes a prefix whose nibbles are both
   zero.  [decode] checks the rules of the first pass that the units alone
   decide, in rank order: undefined_opcode, truncated_instruction,
   redundant_prefix, unused_field_nonzero.  So decode (encode t) is t, and
   every run of units that decodes is the encoding of what it decodes to.
   The other rules belong to admission: slot_out_of_frame,
   function_id_out_of_range, shape_not_accepted, field_outside_shape,
   test_only_in_app and the second pass need a frame, the function table,
   the shape table, a role or the whole function, and
   immediate_out_of_range refuses an instruction that has an encoding, so
   a test can write SHR r0,40 to be refused.

   Entry points: [make], [encode], [decode].  Callers: Asm, Dis. *)

type t = { opcode : Isa.opcode; a : int; b : int; imm : int; index : int }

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
  | Index_slot
  | Operation
  | Width
  | Displacement

type range = { low : int; high : int }

type decoded = { instruction : t; length : int }

exception Refused of Isa.reason

let unit_bits = 8 * Isa.code_unit_bytes

let shift field = (Isa.word_field_info field).shift

let width field = (Isa.word_field_info field).width

(* The largest value a field holds. *)
let field_max field = (1 lsl width field) - 1

let field_of unit field = (unit lsr shift field) land field_max field

let pack ~op ~a ~b =
  (op lsl shift Op)
  lor (a lsl shift A)
  lor (b lsl shift B)

(* The slots an operand of a role spans: the longer of those it reads and
   those it writes. *)
let span role =
  let { Isa_types.reads; writes; _ } = Isa.operand_info role in
  max reads writes

let is_immediate role = (Isa.operand_info role).immediate

(* A counted operand names the B slots from A that a return or a tail call
   moves; it names none when B is 0. *)
let is_counted role = (Isa.operand_info role).counted

(* A field whose role reads, writes, counts and carries nothing must be
   zero. *)
let unused role = span role = 0 && not (is_immediate role) && not (is_counted role)

(* The units after the word: the kind's count, never an operand's. *)
let trailing_count (trailing : Isa.trailing) =
  (Isa.trailing_info trailing).unit

let trailing_operand (trailing : Isa.trailing) =
  match trailing with
  | Trailing_none -> []
  | Trailing_k -> [ Constant ]
  | Trailing_s -> [ Delta ]
  | Trailing_fn -> [ Function ]
  | Trailing_shape -> [ Shape ]
  | Trailing_descriptor -> [ Descriptor ]
  | Trailing_field -> [ Shape; Word_index ]
  | Trailing_indexed -> [ Shape; Index_slot ]
  | Trailing_operation -> [ Need; Operation ]
  | Trailing_window -> [ Width; Displacement ]

(* The VM places an immediate in B only; spec/isa states no row with one
   in A, and one would be refused here rather than encoded wrongly. *)
let operands opcode =
  let info = Isa.opcode_info opcode in
  if is_immediate info.a then
    invalid_arg "Instruction.operands: spec/isa gives A an immediate";
  let slot role operand =
    if span role > 0 || is_counted role then [ operand ] else []
  in
  slot info.a Slot_a
  @ (if is_immediate info.b then [ Immediate ] else slot info.b Slot_b)
  @ trailing_operand info.trailing

(* A slot operand: its low part in the word's field, its high part in the
   prefix's. *)
let slot_range field = { low = 0; high = (1 lsl (2 * width field)) - 1 }

let range = function
  | Slot_a -> slot_range A
  | Slot_b | Immediate -> slot_range B
  | Constant | Function | Shape | Descriptor | Need | Word_index | Index_slot | Operation ->
    { low = 0; high = (1 lsl unit_bits) - 1 }
  | Delta ->
    let half = 1 lsl (unit_bits - 1) in
    { low = -half; high = half - 1 }
  | Width -> { low = 1; high = Isa.window_bits_max }
  | Displacement -> { low = 0; high = Isa.window_displacement_max }

let within operand value =
  let { low; high } = range operand in
  low <= value && value <= high

let with_operand t (operand, value) =
  match operand with
  | Slot_a -> { t with a = value }
  | Slot_b | Immediate -> { t with b = value }
  | Constant | Delta | Function | Shape | Descriptor | Need | Width -> { t with imm = value }
  | Word_index | Index_slot | Operation | Displacement -> { t with index = value }

(* Each operand's value is asked once, so the value checked is the value
   kept. *)
let make opcode value =
  let given = List.map (fun o -> (o, value o)) (operands opcode) in
  let out_of_range (operand, v) = not (within operand v) in
  match List.find_opt out_of_range given with
  | Some (operand, _) -> Error operand
  | None ->
    let unused = { opcode; a = 0; b = 0; imm = 0; index = 0 } in
    let t = List.fold_left with_operand unused given in
    (* A counted A names no slot when its count is 0, so it is 0 then. *)
    if is_counted (Isa.opcode_info opcode).a && t.b = 0 && t.a <> 0 then
      Error Slot_a
    else Ok t

let needs_prefix t =
  t.a > field_max A || t.b > field_max B

(* A window load's unit: its width less one and its displacement, each in
   its window field. *)
let window_shift field = (Isa.window_field_info field).shift

let window_unit ~width ~displacement =
  ((width - 1) lsl window_shift Isa_types.Width)
  lor (displacement lsl window_shift Isa_types.Displacement)

let window_of_unit unit =
  let get field =
    let { Isa_types.shift; width; _ } : Isa_types.window_field_info =
      Isa.window_field_info field
    in
    (unit lsr shift) land ((1 lsl width) - 1)
  in
  (get Isa_types.Width + 1, get Isa_types.Displacement)

let trailing_units t =
  match (Isa.opcode_info t.opcode).trailing with
  | Trailing_none -> []
  | Trailing_k | Trailing_fn | Trailing_shape | Trailing_descriptor -> [ t.imm ]
  | Trailing_s -> [ t.imm land ((1 lsl unit_bits) - 1) ]
  | Trailing_field | Trailing_indexed | Trailing_operation -> [ t.imm; t.index ]
  | Trailing_window -> [ window_unit ~width:t.imm ~displacement:t.index ]

let encode t =
  let low field value = value land field_max field in
  let high field value = value lsr width field in
  let word =
    pack
      ~op:(Isa.opcode_info t.opcode).number
      ~a:(low A t.a)
      ~b:(low B t.b)
  in
  let prefix =
    if needs_prefix t then
      [ pack
          ~op:Isa.wide_prefix
          ~a:(high A t.a)
          ~b:(high B t.b) ]
    else []
  in
  prefix @ [ word ] @ trailing_units t

(* The two's complement reading of a unit. *)
let signed unit =
  if unit < 1 lsl (unit_bits - 1) then unit else unit - (1 lsl unit_bits)

(* The values of the trailing units from [at]: [imm] and [index]. *)
let read_trailing units (trailing : Isa.trailing) ~at =
  let get offset = Code_units.get units (at + offset) in
  match trailing with
  | Trailing_none -> (0, 0)
  | Trailing_k | Trailing_fn | Trailing_shape | Trailing_descriptor -> (get 0, 0)
  | Trailing_s -> (signed (get 0), 0)
  | Trailing_field | Trailing_indexed | Trailing_operation -> (get 0, get 1)
  | Trailing_window -> window_of_unit (get 0)

let opcode_of_word word =
  match Isa.opcode_of_number (field_of word Op) with
  | None -> raise (Refused Undefined_opcode)
  | Some opcode -> opcode

(* A prefix whose nibbles are both zero: the word alone encodes the same
   instruction. *)
let redundant prefix =
  field_of prefix A = 0 && field_of prefix B = 0

(* An operand: its prefix nibble above its field in the word. *)
let operand_of ~prefix ~word field =
  (field_of prefix field lsl width field) + field_of word field

(* The instruction at pc, with its prefix when the unit there is one.  The
   checks run in the rank order of the rules. *)
let decode_at units ~pc =
  let count = Code_units.count units in
  let first = Code_units.get units pc in
  let prefixed = field_of first Op = Isa.wide_prefix in
  let at = if prefixed then pc + 1 else pc in
  if at >= count then raise (Refused Truncated_instruction);
  let word = Code_units.get units at in
  let opcode = opcode_of_word word in
  let info = Isa.opcode_info opcode in
  let length = 1 + trailing_count info.trailing + (at - pc) in
  if pc + length > count then raise (Refused Truncated_instruction);
  (* Without a prefix, the high parts of the operands are 0. *)
  let prefix = if prefixed then first else 0 in
  if prefixed && redundant first then raise (Refused Redundant_prefix);
  let a = operand_of ~prefix ~word A in
  let b = operand_of ~prefix ~word B in
  let names_no_slot role v =
    (unused role || (is_counted role && b = 0)) && v <> 0
  in
  if names_no_slot info.a a || names_no_slot info.b b then
    raise (Refused Unused_field_nonzero);
  let imm, index = read_trailing units info.trailing ~at:(at + 1) in
  { instruction = { opcode; a; b; imm; index }; length }

let decode units ~pc =
  match decode_at units ~pc with
  | exception Refused reason -> Error reason
  | decoded -> Ok decoded
