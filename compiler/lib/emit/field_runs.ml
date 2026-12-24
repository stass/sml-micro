(* Field runs: the field loads, or stores, of one object that stand side by
   side, as steps of up to three words.

   A run ends at any other instruction and at the load that overwrites the
   reference.  Its words are read or written once each, so they are put in
   the order of the payload and cut into stretches of neighboring words in
   neighboring slots.

   Entry point: [together].  Caller: Emit. *)

type direction = Loads | Stores

(* A field step of one word: the ref's slot, the shape and the payload word,
   and the value's slot. *)
type step = { direction : direction; base : int; shape : int; index : int; slot : int }

let step_of (instruction : Instruction.t) =
  let step direction =
    let value = Instruction.value instruction in
    Some
      { direction;
        base = value Slot_b;
        shape = value Shape;
        index = value Word_index;
        slot = value Slot_a }
  in
  if instruction.opcode = Isa_types.Opcode_ldf then step Loads
  else if instruction.opcode = Isa_types.Opcode_stf then step Stores
  else None

(* Whether [step] can stand in a run after [last]: it takes its object from
   the same slot, with the same shape and in the same direction, and [last]
   has not written that slot. *)
let follows last step =
  step.direction = last.direction && step.base = last.base && step.shape = last.shape
  && not (last.direction = Loads && last.slot = last.base)

(* [run] by payload word; a run that names a word or a slot twice keeps its
   order. *)
let by_index run =
  let distinct pick =
    List.length (List.sort_uniq Int.compare (List.map pick run)) = List.length run
  in
  if distinct (fun step -> step.index) && distinct (fun step -> step.slot) then
    List.sort (fun a b -> Int.compare a.index b.index) run
  else run

(* [run] cut into stretches of neighboring words in neighboring slots, of three
   words at most, each its first step and its count.  A stretch that writes the
   base goes last, where no other reads the base after it. *)
let stretches run =
  let next last step = step.index = last.index + 1 && step.slot = last.slot + 1 in
  let rec cut = function
    | a :: b :: c :: rest when next a b && next b c -> (a, 3) :: cut rest
    | a :: b :: rest when next a b -> (a, 2) :: cut rest
    | a :: rest -> (a, 1) :: cut rest
    | [] -> []
  in
  let writes_base (first, words) =
    first.direction = Loads && first.slot <= first.base && first.base < first.slot + words
  in
  let last, others = List.partition writes_base (cut (by_index run)) in
  others @ last

let instruction_of (first, words) =
  let opcode : Isa.opcode =
    match (first.direction, words) with
    | Loads, 3 -> Opcode_ldf3
    | Loads, 2 -> Opcode_ldf2
    | Loads, _ -> Opcode_ldf
    | Stores, 3 -> Opcode_stf3
    | Stores, 2 -> Opcode_stf2
    | Stores, _ -> Opcode_stf
  in
  match
    Instruction.make opcode (function
      | Slot_a -> first.slot
      | Slot_b -> first.base
      | Shape -> first.shape
      | Word_index -> first.index
      | Immediate | Constant | Addend | Delta | Function | Descriptor | Need | Index_slot
      | Operation | Width | Displacement ->
          Internal_error.unlocated "a field step was asked for an operand it does not have")
  with
  | Ok instruction -> instruction
  | Error _ -> Internal_error.unlocated "a field run does not encode"

let rec together = function
  | [] -> []
  | ((given, instruction) as item) :: rest -> (
      match step_of instruction with
      | None -> item :: together rest
      | Some first ->
          let rec take last run items =
            match items with
            | [] -> (List.rev run, [])
            | (_, instruction) :: rest -> (
                match step_of instruction with
                | Some step when follows last step -> take step (step :: run) rest
                | Some _ | None -> (List.rev run, items))
          in
          let run, rest = take first [ first ] rest in
          List.map (fun stretch -> (given, instruction_of stretch)) (stretches run)
          @ together rest)
