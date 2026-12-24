(* Field additions: the load of a field, the addition of a constant to it and
   the store of the sum to that field, side by side, as one step.

   The load must leave its reference as it was, or the store writes to another
   object.  The value and the sum have one slot, which holds the sum after the
   step as it does after the three; they part where the value is read again,
   and then the three stay.

   Entry point: [together].  Caller: Emit. *)

let is (opcode : Isa.opcode) (instruction : Instruction.t) = instruction.opcode = opcode

(* The constant of an addition, which its unit holds in two's complement. *)
let addend_of addition =
  let bits = 8 * Isa.trailing_unit_bytes in
  let unit = Instruction.value addition Constant in
  if unit < 1 lsl (bits - 1) then unit else unit - (1 lsl bits)

(* The step of a load, an addition and a store, or none where they are not of
   one field and one slot or the constant is too wide for it. *)
let sum_of load addition store =
  let of_load = Instruction.value load in
  let slot = of_load Slot_a and base = of_load Slot_b in
  let { Instruction.low; high } = Instruction.range Addend in
  let one_field =
    List.for_all
      (fun operand -> Instruction.value store operand = of_load operand)
      [ Instruction.Slot_a; Slot_b; Shape; Word_index ]
  in
  if
    slot <> base && one_field
    && Instruction.value addition Slot_a = slot
    && Instruction.value addition Slot_b = slot
    && low <= addend_of addition && addend_of addition <= high
  then
    match
      Instruction.make Opcode_addof (function
        | Addend -> addend_of addition
        | (Slot_a | Slot_b | Shape | Word_index) as operand -> of_load operand
        | Immediate | Constant | Delta | Function | Descriptor | Need | Index_slot
        | Operation | Width | Displacement ->
            Internal_error.unlocated "a field addition was asked for an operand it does not have")
    with
    | Ok instruction -> Some instruction
    | Error _ -> Internal_error.unlocated "a field addition does not encode"
  else None

let added load addition store =
  if is Opcode_ldf load && is Opcode_addoi addition && is Opcode_stf store then
    sum_of load addition store
  else None

let rec together = function
  | ((_, load) as item) :: ((given, addition) :: (_, store) :: rest as others) -> (
      match added load addition store with
      | Some instruction -> (given, instruction) :: together rest
      | None -> item :: together others)
  | ([] | [ _ ] | [ _; _ ]) as few -> few
