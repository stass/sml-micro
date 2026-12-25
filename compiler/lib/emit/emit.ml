(* Emission: the code of each function of a checked slot assignment.

   [program] walks each function of the SSA program beside its slots,
   which Slots_check accepted, so the n-th block and instruction of one
   describe the n-th of the other.  It writes the blocks, in the order
   [block_order] gives (each followed where it can be by the block its
   code goes on to), as a list of items: instructions, branches to labels,
   and the labels.  A label is a block, an edge stub or the upper half of a switch's search: a switch
   edge that moves payload words into its target's parameters is
   written after the function's blocks, as its moves and a jump to the
   target, and the switch branches to it; a switch that compares splits
   a long run of its sorted keys by one test that branches to the run's
   upper half, written after its lower half.  A jump, or the last edge
   of a switch, to the block written next is no instruction.

   [code] then lays the items out.  An instruction's length depends only
   on its opcode, never on a branch's delta, so one pass places every
   label and a second encodes each branch with its delta, which
   Instruction.make refuses out of reach.

   Read next: Select (the steps of a computation and how a switch
   compares), Slots_ir (the moves and scratch words), Instruction (the
   encoder), Code_sections (what takes the result). *)

type reason =
  | Branch_out_of_reach
  | Too_many_functions
type refusal = { func : Core_name.func; span : Span.t; reason : reason }
type closure_site = Closure_built of { captures : int } | Closure_call | Wrapper_bounce

type allocation_site = {
  destination : Core_ir.array_placement;
  bytes : int option;
}

type func = {
  name : Core_name.func;
  code : Code_sections.func;
  origins : (int * Place.t) list;
  closure_sites : (int * closure_site) list;
  allocation_sites : (int * allocation_site) list;
  service_sites : (int * int) list;
}

exception Refused of { span : Span.t; reason : reason }

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

type switch_search = Search_tree | Compare_chain
type block_order = Tests_last | Chained | Ssa_order
type jumps = Jump_past_jumps | Jump_as_written

(* A place in a function's code: the start of a block, of the stub of a
   switch edge, of the upper half of a run of a switch's search, or past the
   steps of a computation that may be refused, the last three numbered in the
   order they are made. *)
type label = Block of int | Stub of int | Upper of int | Past of int

let compare_label a b =
  let rank = function Block _ -> 0 | Stub _ -> 1 | Upper _ -> 2 | Past _ -> 3 in
  match (a, b) with
  | Block a, Block b | Stub a, Stub b | Upper a, Upper b | Past a, Past b -> Int.compare a b
  | (Block _ | Stub _ | Upper _ | Past _), _ -> Int.compare (rank a) (rank b)

module Label_map = Map.Make (struct
  type t = label

  let compare = compare_label
end)

(* What an instruction is a site of: a closure site, or the allocation
   site of an allocating instruction.  A closure's creation is both, two
   sites on its one allocation. *)
type site = Closure of closure_site | Allocation of allocation_site | Service of int

type item =
  | Instruction of Instruction.t
  | Jump of label
  | Branch of { opcode : Isa.opcode; a : int; b : int; target : label }
      (** a conditional branch: [JNZ] on slot [a], whose [b] is 0, or a
          compare-and-branch instruction of slot [a] with [b], a slot or
          the number it holds; or [BUILDW] of the count in slot [a] and the
          writer in slot [b], which goes to [target] where it is refused *)
  | Place of label
  | Root_map of { slots : int list; record : int option }
      (** the reference slots live on entry to the instruction that
          follows, which is a collection point ([record] [None]) or the
          continuation of a call whose frame record is in slot [record];
          like a label it takes no byte of code, and it becomes the map at
          that instruction's PC *)
  | Call_named of { opcode : Isa_types.opcode; slot : int; words : int; callee : Core_name.func }
      (** a [CALL] ([slot] its record) or a [TAILCALL] ([slot] and
          [words] its argument span) of [callee], which takes its function
          ID only when the code is encoded, once merging has numbered the
          functions kept *)
  | Site of site
      (** the instruction that follows is a site of this kind; like a
          label it takes no byte of code *)

(* An edge out of a block: the moves that place what it passes, or the
   field loads that read a boxed case's payload from its subject's object
   (LDF instructions), then [target].  Both write only the target's
   parameters, which take no word of what they read, so they run in any
   order. *)
type edge = { target : int; moves : Slots_ir.move list; loads : Instruction.t list }

(* What the walk of one function knows and has written: [items] and
   [stubs] in reverse, the stubs' edges with their labels and the span of
   the switch that made them.  Every item is written with [~at], the span
   of the SSA instruction or block whose code it is: [put] is the only
   writer of [items] and takes it, so no item can be written without a
   source location.  The writers below the instruction and the terminator
   take [~at] from their caller; those two, and each switch, take it from
   what they write.  [uppers] counts the [Upper] labels made and [pasts] the [Past] ones.  [wraps]
   is the function this one wraps, for a value wrapper
   (Core_name.wrapped), whose direct tail call to it, where one survives,
   is a wrapper's bounce.  [constructor_of] gives a constant object's
   constructor from the program's objects, as slot assignment's liveness
   reads it (Select.object_constructor). *)
type cx = {
  switch_search : switch_search;
  layout : Layout.t;
  shapes : Layout.shapes;
  constants : Constant_section.t;
  constructor_of : int -> Core_ir.constructor;
  firsts : int Var_map.t;
  mutable items : (Place.t * item) list;
  mutable stubs : (int * Place.t * edge) list;
  mutable uppers : int;
  mutable pasts : int;
  wraps : Core_name.func option;
}

let put cx ~at item = cx.items <- (at, item) :: cx.items

(* Instructions *)

let add cx ~at instruction = put cx ~at (Instruction instruction)

let operand_not_given operand =
  Internal_error.unlocated
    (Printf.sprintf "emission asked for an operand %s it does not give"
       (match (operand : Instruction.operand) with
       | Slot_a -> "A"
       | Slot_b -> "B"
       | Immediate -> "immediate"
       | Constant -> "constant"
       | Delta -> "delta"
       | Function -> "function"
       | Shape -> "shape ID"
       | Descriptor -> "descriptor number"
       | Need -> "need number"
       | Operation -> "operation number"
       | Word_index -> "word index"
       | Addend -> "constant added to a field"
       | Index_slot -> "index slot"
       | Width -> "window width"
       | Displacement -> "displacement"))

(* The operands of a function's own instructions lie in its checked
   frame, so only a branch's delta can be out of range (see [code]). *)
let made opcode value =
  match Instruction.make opcode value with
  | Ok instruction -> instruction
  | Error _ ->
      Internal_error.unlocated
        ("emission gave "
        ^ (Isa.opcode_info opcode).mnemonic
        ^ " an operand out of its range")

let slot_and_constant opcode slot k =
  made opcode (function
    | Slot_a -> slot
    | Constant -> k
    | (Slot_b | Immediate | Delta | Function | Shape | Descriptor | Need
    | Word_index | Index_slot | Operation | Addend | Width | Displacement) as operand ->
        operand_not_given operand)

(* A 32-bit word into [slot]: LI below 2^16, else LI of its low half and
   the load of its high half. *)
let load_word cx ~at slot word =
  let half = 1 lsl 16 in
  add cx ~at (slot_and_constant Opcode_li slot (word land (half - 1)));
  if word >= half then
    add cx ~at (slot_and_constant Opcode_lih slot (word lsr 16))

let slot_pair opcode a b =
  made opcode (function
    | Slot_a -> a
    | Slot_b | Immediate -> b
    | (Constant | Delta | Function | Shape | Descriptor | Need
    | Word_index | Index_slot | Operation | Addend | Width | Displacement) as operand ->
        operand_not_given operand)

(* Constants *)

(* The words of a constant as its value occupies them in slots, an
   object's its image reference. *)
let words_of_constant layout constants constant =
  List.map
    (fun (word : Select.constant_word) ->
      match word with
      | Number word -> word
      | Object_reference object_id -> Constant_section.reference constants object_id)
    (Select.constant_words layout constant)

let constant_words cx = words_of_constant cx.layout cx.constants

let constant_word cx constant word =
  match List.nth_opt (constant_words cx constant) word with
  | Some value -> value
  | None -> Internal_error.unlocated "emission read a word past its constant"

(* Moves *)

let first cx var =
  match Var_map.find_opt var cx.firsts with
  | Some slot -> slot
  | None ->
      Internal_error.at (Core_name.var_span var)
        "emission met a value that has no slot"

let write_move cx ~at (given : Slots_ir.move) =
  match given.source with
  | Slot source -> add cx ~at (slot_pair Opcode_mov given.destination source)
  | Constant_word { constant; word } ->
      load_word cx ~at given.destination (constant_word cx constant word)

let moves cx ~at = List.iter (write_move cx ~at)

(* Instructions of the SSA program *)

let shape_id cx subject = Layout.shape_id cx.shapes subject

(* The slot (or, for [Immediate], the number) a step's B or a field
   store's word reads.  [result ()] gives the result's first slot; it is
   a function because a ref's write has no result, and only a
   [Result_word] asks for it. *)
let rec second_slot cx ~result ~(scratch : Slots_ir.scratch option) (second : Select.second) =
  match (second, scratch) with
  | Value { var; word }, _ -> first cx var + word
  | (Scratch offset | Bit_window { base = offset; _ }), Some scratch ->
      scratch.first + offset
  | Element_at { indexed; index = _; addend = _ }, _ -> second_slot cx ~result ~scratch indexed
  | (Scratch _ | Bit_window _), None ->
      Internal_error.unlocated "emission met a step reading scratch words it has none of"
  | Result_word word, _ -> result () + word
  | Immediate number, _ -> number
  | Value_and_constant { var; constant = _ }, _ -> first cx var

(* One field instruction of a selection (Select.field): LDF into the
   result's place, or STF from the word its access names, B the ref's
   slot, under the cell's shape at the payload word [index]. *)
let write_field cx ~at ~result ~scratch (field : Select.field) =
  let opcode, a =
    match field.access with
    | Load { word } -> (Isa_types.Opcode_ldf, result () + word)
    | Store { from } -> (Isa_types.Opcode_stf, second_slot cx ~result ~scratch from)
  in
  let id = shape_id cx field.cell in
  add cx ~at
    (made opcode (function
      | Slot_a -> a
      | Slot_b -> first cx field.ref
      | Shape -> id
      | Word_index -> field.index
      | (Immediate | Constant | Delta | Function | Descriptor | Need
      | Index_slot | Operation | Addend | Width | Displacement) as operand -> operand_not_given operand))

(* One step of a selection (Select.step), A where its [a] points; an
   [LI] step's number is its trailing constant, and a step that names a
   shape names its selection's [shape]. *)
let write_step cx ~at ~result ~(scratch : Slots_ir.scratch option) ~shape
    ~(message : Select.message option)
    ~(operation : Select.operation option)
    (step : Select.step) =
  let shape () =
    match (shape : Select.shape option) with
    | Some (Allocated subject | Named subject) -> shape_id cx subject
    | None -> Internal_error.at (Place.span at) "emission met a step naming the shape of no object"
  in
  let a = second_slot cx ~result ~scratch step.a in
  let b = second_slot cx ~result ~scratch step.second in
  let window =
    match step.second with
    | Bit_window { width; displacement; base = _ } -> Some (width, displacement)
    | Value _ | Scratch _ | Result_word _ | Immediate _ | Value_and_constant _ | Element_at _ -> None
  in
  (* The constant of the trailing unit: a signed number as the unsigned one of the same bits. *)
  let constant =
    match step.second with
    | Value_and_constant { constant; var = _ } -> constant land 0xFFFF
    | Value _ | Scratch _ | Result_word _ | Immediate _ | Bit_window _ | Element_at _ -> b
  in
  (match step.second with
  | Element_at { addend; indexed = _; index = _ }
    when addend <> 0 && not (List.mem Instruction.Addend (Instruction.operands step.opcode)) ->
      Internal_error.unlocated "a constant in an index that the instruction does not add"
  | Element_at _ | Value _ | Scratch _ | Result_word _ | Immediate _ | Value_and_constant _
  | Bit_window _ ->
      ());
  add cx ~at
    (made step.opcode (function
      | Slot_a -> a
      | Slot_b | Immediate -> b
      | Constant -> constant
      | Shape -> shape ()
      | Index_slot as operand -> (
          match step.second with
          | Element_at { index; indexed = _; addend = _ } -> second_slot cx ~result ~scratch index
          | Value _ | Scratch _ | Result_word _ | Immediate _ | Value_and_constant _ | Bit_window _ ->
              operand_not_given operand)
      | Addend as operand -> (
          match step.second with
          | Element_at { addend; indexed = _; index = _ } -> addend
          | Value _ | Scratch _ | Result_word _ | Immediate _ | Value_and_constant _ | Bit_window _ ->
              operand_not_given operand)
      | Width as operand -> (
          match window with
          | Some (width, _) -> width
          | None -> operand_not_given operand)
      | Displacement as operand -> (
          match window with
          | Some (_, displacement) -> displacement
          | None -> operand_not_given operand)
      | Descriptor as operand -> (
          match message with
          | Some { descriptor; taken = _ } -> descriptor
          | None -> operand_not_given operand)
      | (Need | Operation) as operand -> (
          match operation with
          | Some { need; number } -> if operand = Need then need else number
          | None -> operand_not_given operand)
      | (Delta | Function | Word_index) as operand -> operand_not_given operand))

(* The first slot of the result's place: of the one result, or of the
   run the results of an element read take, found from its first result
   with a slot less the words of those before it. *)
let result_slot cx (instruction : Ssa_ir.instruction) =
  let rec from before = function
    | [] -> Internal_error.at (Place.span instruction.place) "emission met steps writing no result"
    | var :: rest -> (
        match Var_map.find_opt var cx.firsts with
        | Some slot -> slot - before
        | None -> from (before + Layout.count cx.layout [ Core_name.var_type var ]) rest)
  in
  from 0 instruction.defined

(* What says how many bytes an allocated object takes: the shape its step
   names, or the build that makes it, where that fixes them. *)
type object_bytes = Of_shape | Of_build of int option

(* Where [operation] places the object it allocates, if it allocates
   one, and that object's bytes where the operation alone fixes them, as a
   build of a constant length does and the reserve of a concatenation does
   not: [None] for an operation that allocates nothing. *)
let destination (operation : Ssa_ir.operation) :
    (Core_ir.array_placement * object_bytes) option =
  match operation with
  | Compute
      ( Fn { placement; _ }
      | Construct { placement; _ }
      | New_ref { placement; _ }
      | New_zeroed_array { placement; _ } ) ->
      Some (Core_ir.placed placement, Of_shape)
  | Compute (New_array { placement; _ }) -> Some (placement, Of_shape)
  | Compute (Build ({ place = Made { placement; string = _ }; _ } as build)) ->
      Some (Core_ir.placed placement, Of_build (Core_ir.build_object_bytes build))
  | Compute (Build_step (Reserve { placement; length = _ })) ->
      Some (Core_ir.placed placement, Of_build None)
  | Compute
      ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Call_value _ | Read_ref _ | Write_ref _
      | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _
      | Build { place = Appended_to _; _ }
      | Build_step (Copy _ | Put _ | Seal _)
      | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      None

(* The opcodes that allocate in [destination]. *)
let destination_opcodes : Core_ir.array_placement -> Isa.opcode list = function
  | Placed Heap -> [ Opcode_alloc; Opcode_allocn; Opcode_build ]
  | Placed (In _) -> [ Opcode_allocr; Opcode_allocrn; Opcode_buildr ]
  | Checked _ -> [ Opcode_tryallocrn ]

(* Whether [opcode] allocates an object: the instruction table prices
   exactly the allocations of one instruction by the object they create,
   and a build's reserve takes its object's room. *)
let allocates (opcode : Isa.opcode) =
  match (Isa.opcode_info opcode).pricing with
  | Pricing_creation -> true
  | Pricing_element | Pricing_table | Pricing_table_plus_count | Pricing_message | Pricing_record
  | Pricing_operation -> opcode = Opcode_build || opcode = Opcode_buildr

(* The allocation site of [operation]'s step [opcode], an allocating one:
   its destination, which [opcode] must allocate in, and the bytes of the
   object, header included, where the operation or the shape it names
   fixes them. *)
let allocation_site cx ~at (operation : Ssa_ir.operation)
    ~(shape : Select.shape option) opcode =
  let destination, built =
    match destination operation with
    | Some destination -> destination
    | None -> Internal_error.at (Place.span at) "emission met an allocation by an operation that allocates nothing"
  in
  if not (List.mem opcode (destination_opcodes destination)) then
    Internal_error.at (Place.span at)
      "emission met an allocation whose opcode disagrees with its placement";
  let bytes =
    match (built, shape) with
    | Of_build bytes, _ -> bytes
    | Of_shape, Some (Allocated subject | Named subject) -> (
        match (Layout.shape_of_id cx.shapes (shape_id cx subject)).description with
        | Bitmap words -> Some (Layout.object_bytes words)
        | Element _ | Named_array _ -> None)
    | Of_shape, None -> Internal_error.at (Place.span at) "emission met an allocation naming no shape"
  in
  { destination; bytes }

(* The label past the steps of one computation. *)
let new_past cx =
  let label = Past cx.pasts in
  cx.pasts <- cx.pasts + 1;
  label

(* A computation: the reservation placed before it, if any (that of the
   group of allocations it opens; see [grouped]), its moves, then its
   steps, one that is refused going on past them all.  A reservation is a
   collection point, and so is a step whose opcode the instruction table marks
   as one; each gets its
   root map right before it, so the map lands at its PC.  A closure's
   creation also puts its site marker before its steps, which lands on
   its allocation, and each allocating step gets its allocation site
   marker right before it. *)
let compute cx (instruction : Ssa_ir.instruction) selection
    (reservation : Slots_ir.reservation option) placements scratch step_roots =
  let at = instruction.place in
  Option.iter
    (fun ({ words; roots } : Slots_ir.reservation) ->
      put cx ~at (Root_map { slots = roots; record = None });
      add cx ~at
        (made Opcode_reserve (function
          | Constant -> words
          | (Slot_a | Slot_b | Immediate | Delta | Function | Shape | Descriptor | Need
          | Word_index | Index_slot | Operation | Addend | Width | Displacement) as operand ->
              operand_not_given operand)))
    reservation;
  moves cx ~at placements;
  match (selection : Select.selection) with
  | Selected { steps; shape; fields; message; operation; _ } ->
      (* A write defines no leaf, and reads no result's place. *)
      let result () = result_slot cx instruction in
      let step_map (step : Select.step) =
        if (Isa.opcode_info step.opcode).collection_point then
          match step_roots with
          | Some roots -> put cx ~at (Root_map { slots = roots; record = None })
          | None -> Internal_error.at (Place.span at) "emission met a step that collects with no root map"
      in
      (match instruction.operation with
      | Compute (Fn { captures; _ }) ->
          put cx ~at
            (Site (Closure (Closure_built { captures = List.length captures })))
      | Compute
          (Message_step
            (Send { destination = To_service service; _ } | Service_address service)) ->
          Option.iter
            (fun number -> put cx ~at (Site (Service number)))
            (Core_ir.constant_integer service)
      | Compute
          ( Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
          | Call_with_environment _ | Call_value _ | Construct _ | New_ref _
          | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
          | Freeze _ | Read_element _ | Write_element _ | Length _
          | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
          | Message_step
              ( Send { destination = To_process _; _ } | Receive _ | Receive_by _ | Instant_after _
              | Sleep _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect | Reply _ | Own_address )
          | Match _
          | Decide _ | Region_block _ | Scoped_call _ )
      | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
          ());
      let past = lazy (new_past cx) in
      List.iter
        (fun (step : Select.step) ->
          step_map step;
          if allocates step.opcode then
            put cx ~at
              (Site
                 (Allocation
                    (allocation_site cx ~at instruction.operation ~shape
                       step.opcode)));
          match (Isa.opcode_info step.opcode).flow with
          | Flow_refusal ->
              put cx ~at
                (Branch
                   { opcode = step.opcode;
                     a = second_slot cx ~result ~scratch step.a;
                     b = second_slot cx ~result ~scratch step.second;
                     target = Lazy.force past })
          | Flow_seq | Flow_cond | Flow_jump | Flow_end | Flow_pause | Flow_return | Flow_call
          | Flow_tail | Flow_opening ->
              write_step cx ~at ~result ~scratch ~shape ~message ~operation step)
        steps;
      if Lazy.is_val past then put cx ~at (Place (Lazy.force past));
      List.iter (write_field cx ~at ~result ~scratch) fields
  | By_convention ->
      Internal_error.at (Place.span instruction.place)
        "emission met a computation slot assignment places no steps for"

(* A call: its argument moves, the [CALL] of a callee it names (with its
   closure first where it passes an environment) or the [CALLC] of a
   function value (the closure in the record's next slot), then its root
   map, which lands at the continuation, the PC the frame is suspended
   at. *)
let call cx (instruction : Ssa_ir.instruction) ~record placements roots =
  let at = instruction.place in
  let direct callee = Call_named { opcode = Opcode_call; slot = record; words = 0; callee } in
  let through_value =
    Instruction
      (made Opcode_callc (function
        | Slot_a -> record
        | (Slot_b | Immediate | Constant | Delta | Function | Shape | Descriptor | Need
        | Word_index | Index_slot | Operation | Addend | Width | Displacement) as operand ->
            operand_not_given operand))
  in
  let written ?site item =
    moves cx ~at placements;
    Option.iter (fun site -> put cx ~at (Site (Closure site))) site;
    put cx ~at item;
    put cx ~at (Root_map { slots = roots; record = Some record })
  in
  match instruction.operation with
  | Compute (Call { callee; _ } | Call_with_environment { callee; _ }) ->
      written (direct callee)
  | Compute (Call_value _) -> written ~site:Closure_call through_value
  | Compute
      ( Fn _ | Operation _ | Integer_operation _ | Convert _ | Fault _
      | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
      | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
      | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
      Internal_error.at (Place.span instruction.place) "emission met a call slot of no call"

let write_instruction cx (instruction : Ssa_ir.instruction)
    (slots : Slots_ir.instruction) =
  match slots with
  | Compute { form = _; reservation; moves; scratch; step_roots } ->
      compute cx instruction
        (Select.assigned cx.layout instruction.operation slots)
        reservation moves scratch step_roots
  | Call { record; moves; roots } -> call cx instruction ~record moves roots

(* Edges *)

let jump cx ~at target = put cx ~at (Jump target)

let jump_unless_zero cx ~at slot target =
  put cx ~at (Branch { opcode = Opcode_jnz; a = slot; b = 0; target })

(* Where a branch along [edge] lands: its target's block when it moves
   nothing, else a stub of its own, whose code has the origin [at] of the
   switch that branches to it. *)
let branch_label cx ~at edge =
  match (edge.moves, edge.loads) with
  | [], [] -> Block edge.target
  | _ :: _, _ | _, _ :: _ ->
      let stub = List.length cx.stubs in
      cx.stubs <- (stub, at, edge) :: cx.stubs;
      Stub stub

let transfer cx ~at edge =
  moves cx ~at edge.moves;
  List.iter (add cx ~at) edge.loads

(* [edge] written where the code goes on: its moves, then a jump unless
   its target is [next], the block written next ([None] after the last). *)
let continue_along cx ~at ~next edge =
  transfer cx ~at edge;
  if next <> Some edge.target then jump cx ~at (Block edge.target)

(* A constructor case's edge: each word of each payload leaf its target
   reads, into the target's parameters: a move from the subject's words,
   a move of a constant object's payload constant, or a field load (LDF)
   from the subject's object under the constructor's shape.  A
   constructor case's parameter either lies in the very words its leaf
   does, and then takes no move, or takes no word of the subject, so the
   words can be written in any order. *)
let case_edge_of cx ~(subject : Core_ir.operand)
    (constructor : Core_ir.constructor) fields parameters target =
  let payload_word = Select.payload_words_before cx.layout constructor in
  let leaf_words field parameter =
    match Layout.count cx.layout [ Core_name.var_type parameter ] with
    | 0 -> []
    | width ->
        let destination = first cx parameter in
        List.init width (fun word -> (destination + word, payload_word field + word))
  in
  if List.compare_lengths fields parameters <> 0 then
    Internal_error.unlocated
      "emission met a case passing other than its target's parameters";
  let words = List.concat (List.map2 leaf_words fields parameters) in
  match (Select.payload_source cx.layout constructor, subject) with
  | Subject_words, _ ->
      let tag = Select.tag_words cx.layout constructor in
      let source word : Slots_ir.source =
        match subject with
        | Var var -> Slot (first cx var + tag + word)
        | Constant constant -> Constant_word { constant; word = tag + word }
      in
      {
        target;
        moves =
          List.filter_map
            (fun (destination, word) ->
              let source = source word in
              match source with
              | Slot slot when slot = destination -> None
              | Slot _ | Constant_word _ -> Some { Slots_ir.destination; source })
            words;
        loads = [];
      }
  | Fields _, Constant (Object { object_id; _ }) ->
      (* A constant object's payload is constants: its case moves them. *)
      let payload =
        snd (Constant_section.construction cx.constants object_id)
      in
      let move field parameter =
        match Layout.count cx.layout [ Core_name.var_type parameter ] with
        | 0 -> []
        | words -> (
            match List.nth_opt payload field with
            | Some constant ->
                List.init words (fun word ->
                    { Slots_ir.destination = first cx parameter + word;
                      source = Constant_word { constant; word } })
            | None ->
                (* An image singleton has no payload constants: its
                   payload has no word for a field to read. *)
                Internal_error.unlocated
                  "emission met a field with words read past a payload or \
                   from an image singleton")
      in
      { target;
        moves = List.concat (List.map2 move fields parameters);
        loads = [] }
  | Fields shape, Var var ->
      let id = shape_id cx shape in
      let load (destination, word) =
        made Opcode_ldf (function
          | Slot_a -> destination
          | Slot_b -> first cx var
          | Shape -> id
          | Word_index -> word
          | (Immediate | Constant | Delta | Function | Descriptor | Need
          | Index_slot | Operation | Addend | Width | Displacement) as operand -> operand_not_given operand)
      in
      { target; moves = []; loads = List.map load words }
  | ( Fields _,
      Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ) ->
      Internal_error.unlocated
        "emission met an object's case on a constant that is no object"

let case_edge cx ~parameters ~subject (case : Ssa_ir.case) =
  match case with
  | Value_case { target; _ } -> { target; moves = []; loads = [] }
  | Constructor_case { constructor; fields; target } ->
      case_edge_of cx ~subject constructor fields (parameters target) target

let default_edge target = { target; moves = []; loads = [] }

(* Switches *)

type switch = {
  subject : Core_ir.operand;
  cases : Ssa_ir.case list;
  default : int option;
  place : Place.t;
}

let way_edge cx ~parameters (switch : switch) (way : Select.way option) =
  match way with
  | Some (Case case) -> case_edge cx ~parameters ~subject:switch.subject case
  | Some (Default target) -> default_edge target
  | None ->
      Internal_error.at (Place.span switch.place)
        "emission met a switch with no edge for a value"

let edge_or_default cx ~parameters (switch : switch) case =
  way_edge cx ~parameters switch (Select.case_or_default case switch.default)

(* The way a switch whose case is known (Select.Static) goes on: the one
   Select.known_way names, the only one liveness follows. *)
let known_way cx (switch : switch) =
  Select.known_way ~constructor_of:cx.constructor_of switch.subject switch.cases
    switch.default

(* Whether a case of a branch is taken when its subject's word is not
   zero: [true] of a bool, or any constructor but the null one, which
   layout names (a payload with leaves and no word is nullary, so its
   leaves do not tell). *)
let nonzero cx (case : Ssa_ir.case) =
  match case with
  | Value_case { value = Bool value; _ } -> value
  | Value_case { value = Integer _ | Float _ | Char _ | Constructed _ | Object _; _ } ->
      Internal_error.unlocated "emission met a branch on no bool or reference"
  | Constructor_case { constructor; _ } ->
      not (Select.is_null cx.layout constructor)

(* The case of a branch taken when its subject's word is zero, which its
   code falls into. *)
let zero_case cx (switch : switch) =
  List.find_opt (fun case -> not (nonzero cx case)) switch.cases

let branch_switch cx ~next ~parameters (switch : switch) =
  let subject =
    match switch.subject with
    | Var var -> first cx var
    | Constant _ ->
        Internal_error.at (Place.span switch.place) "emission met a branch on a constant"
  in
  let taken = List.find_opt (nonzero cx) switch.cases in
  let taken = edge_or_default cx ~parameters switch taken in
  let fallen = edge_or_default cx ~parameters switch (zero_case cx switch) in
  let at = switch.place in
  jump_unless_zero cx ~at subject (branch_label cx ~at taken);
  continue_along cx ~at ~next fallen

(* The value a case's key stands for, in the order its subject's type
   compares: an integer's value, a character's ordinal, a constructor's
   number.  A signed integer's below test (LT, LT64) and an unsigned
   one's (LTU, LTU64) both order the type's values as their values do,
   so the keys sort the same for either. *)
let case_value (case : Ssa_ir.case) =
  match case with
  | Value_case { value = Integer { value; _ }; _ } -> value
  | Value_case { value = Char character; _ } ->
      Exact.of_int (Source_text.ordinal character)
  | Constructor_case { constructor; _ } -> Exact.of_int constructor.index
  | Value_case { value = Float _ | Bool _ | Constructed _ | Object _; _ } ->
      Internal_error.unlocated
        "emission met a comparison of an unordered case"

(* What every test of one switch shares: where its subject and scratch
   words are, the comparisons its subject's type takes, and whether a test
   and its branch are one instruction. *)
type tests = {
  subject_slot : int;
  scratch : Slots_ir.scratch option;
  comparison : Select.comparison;
  branches : Slots_ir.branches;
}

(* [key] loaded into the scratch words; the first of them. *)
let load_key cx ~at tests key =
  match tests.scratch with
  | Some scratch when List.length key = scratch.words ->
      List.iteri (fun word number -> load_word cx ~at (scratch.first + word) number) key;
      scratch.first
  | Some _ | None ->
      Internal_error.at (Place.span at) "emission met a case key of other words than its scratch"

(* One test of [key], which branches to [target] as Select.key_test says. *)
let write_test cx ~at tests key (test : Select.key_test) target =
  match test with
  | Apart opcode ->
      let loaded = load_key cx ~at tests key in
      add cx ~at (slot_pair opcode loaded tests.subject_slot);
      jump_unless_zero cx ~at loaded target
  | Fused opcode ->
      let loaded = load_key cx ~at tests key in
      put cx ~at (Branch { opcode; a = loaded; b = tests.subject_slot; target })
  | Held { opcode; number } ->
      put cx ~at (Branch { opcode; a = tests.subject_slot; b = number; target })

(* A run of cases tested one by one for equality, each branching to its
   case.  The default, or with none the run's last case, which then needs
   no test, is where the code goes on: with [last], the switch's code ends
   here and goes on as any block's does; otherwise the next run follows,
   so it moves and jumps. *)
let run cx ~next ~parameters (switch : switch) tests cases ~last =
  let at = switch.place in
  let compared, fallen =
    match (switch.default, List.rev cases) with
    | Some target, _ -> (cases, default_edge target)
    | None, final :: earlier ->
        ( List.rev earlier,
          case_edge cx ~parameters ~subject:switch.subject final )
    | None, [] ->
        Internal_error.at (Place.span switch.place)
          "emission met a run with no case and no default"
  in
  List.iter
    (fun case ->
      let edge = case_edge cx ~parameters ~subject:switch.subject case in
      let key = Select.case_key cx.layout case in
      write_test cx ~at tests key
        (Select.key_test tests.branches tests.comparison Equal key)
        (branch_label cx ~at edge))
    compared;
  if last then continue_along cx ~at ~next fallen
  else begin
    transfer cx ~at fallen;
    jump cx ~at (Block fallen.target)
  end

(* The search over [cases], sorted by value, whose split tests
   Select.switch_words counts on to be of a key below another: a run longer than
   [Select.longest_run] tests whether the subject is above its lower half's
   last key, branching to its upper half, written after the lower half; or,
   where the key is held in the test, whether it is not above it, the
   halves the other way about. *)
let rec search cx ~next ~parameters (switch : switch) tests cases ~last =
  let count = List.length cases in
  if count <= Select.longest_run then
    run cx ~next ~parameters switch tests cases ~last
  else begin
    let at = switch.place in
    let half = (count + 1) / 2 in
    let lower = List.filteri (fun index _ -> index < half) cases in
    let upper = List.filteri (fun index _ -> index >= half) cases in
    let away_label = Upper cx.uppers in
    cx.uppers <- cx.uppers + 1;
    let key =
      match List.rev lower with
      | highest :: _ -> Select.case_key cx.layout highest
      | [] -> Internal_error.at (Place.span at) "emission split a run with no lower half"
    in
    let test = Select.key_test tests.branches tests.comparison Above key in
    let near, away =
      match test with
      | Apart _ | Fused _ -> (lower, upper)
      | Held _ -> (upper, lower)
    in
    write_test cx ~at tests key test away_label;
    search cx ~next ~parameters switch tests near ~last:false;
    put cx ~at (Place away_label);
    search cx ~next ~parameters switch tests away ~last
  end

let subject_slot cx (switch : switch) =
  match switch.subject with
  | Var var -> first cx var
  | Constant _ ->
      Internal_error.at (Place.span switch.place) "emission met a comparison of a constant"

(* The tests of a switch that compares: by the search over its keys, or
   with the search off by the chain of its cases in their order. *)
let compare_cases cx ~next ~parameters (switch : switch) tests =
  match cx.switch_search with
  | Compare_chain ->
      run cx ~next ~parameters switch tests switch.cases ~last:true
  | Search_tree ->
      let sorted =
        List.stable_sort
          (fun a b -> Exact.compare (case_value a) (case_value b))
          switch.cases
      in
      search cx ~next ~parameters switch tests sorted ~last:true

let compare_switch cx ~next ~parameters (switch : switch) branches comparison
    (scratch : Slots_ir.scratch option) =
  compare_cases cx ~next ~parameters switch
    { subject_slot = subject_slot cx switch; scratch; comparison; branches }

(* A switch that reads its subject's tag: with [null], a branch on the
   subject's slot first, null taking the null constructor's case (or the
   default) and any other reference going on to the tag; then TAG into
   the first scratch word, compared as an unsigned word with each other
   case's constructor number, loaded into the second where its test does not
   hold it.  The cases compared
   keep the switch's subject, from whose object their edges load. *)
let tag_switch cx ~next ~parameters (switch : switch) branches ~null
    (scratch : Slots_ir.scratch) =
  let at = switch.place in
  let subject = subject_slot cx switch in
  let is_null_case case = not (nonzero cx case) in
  if null then begin
    let null_edge =
      edge_or_default cx ~parameters switch (List.find_opt is_null_case switch.cases)
    in
    let tagged = Upper cx.uppers in
    cx.uppers <- cx.uppers + 1;
    jump_unless_zero cx ~at subject tagged;
    transfer cx ~at null_edge;
    jump cx ~at (Block null_edge.target);
    put cx ~at (Place tagged)
  end;
  let tag = scratch.first in
  add cx ~at (slot_pair Opcode_tag tag subject);
  compare_cases cx ~next ~parameters
    { switch with cases = List.filter (fun case -> not (is_null_case case)) switch.cases }
    {
      subject_slot = tag;
      scratch =
        (if scratch.words > 1 then Some { first = tag + 1; words = scratch.words - 1 } else None);
      comparison = Select.number_comparison;
      branches;
    }

let write_switch cx ~next ~parameters (switch : switch) branches
    (scratch : Slots_ir.scratch option) =
  match (Select.switch cx.layout switch.subject, scratch) with
  | Static, _ ->
      continue_along cx ~at:switch.place ~next
        (way_edge cx ~parameters switch (known_way cx switch))
  | Branch, _ -> branch_switch cx ~next ~parameters switch
  | Compare comparison, _ ->
      compare_switch cx ~next ~parameters switch branches comparison scratch
  | Tag { null }, Some scratch ->
      tag_switch cx ~next ~parameters switch branches ~null scratch
  | Tag _, None ->
      Internal_error.at (Place.span switch.place) "emission met a tag read into no scratch word"

(* A comparison and its branch in one instruction, with the load before it
   of each constant it does not hold.  The arm it is not taken to follows. *)
let compare_branch cx ~at ~next (comparison : Ssa_ir.comparison) ~holds ~fails
    (scratch : Slots_ir.scratch option) =
  let branch = Select.branch cx.layout comparison in
  let test_at = comparison.place in
  let loaded (operand : Core_ir.operand) =
    match operand with
    | Constant constant -> constant_words cx constant
    | Var _ -> Internal_error.at (Place.span test_at) "emission met a branch that loads a value"
  in
  (match (List.concat_map loaded branch.scratch, scratch) with
  | [], None -> ()
  | (_ :: _ as loads), Some { first; words } when List.length loads = words ->
      List.iteri (fun offset word -> load_word cx ~at:test_at (first + offset) word) loads
  | ([] | _ :: _), (Some _ | None) ->
      Internal_error.at (Place.span test_at) "emission met a branch whose scratch is not its constants' words");
  let result () = Internal_error.at (Place.span test_at) "emission met a branch that reads a result" in
  let operand = second_slot cx ~result ~scratch in
  let taken, fallen = if branch.taken_when_holds then (holds, fails) else (fails, holds) in
  put cx ~at:test_at
    (Branch
       {
         opcode = branch.opcode;
         a = operand branch.a;
         b = operand branch.second;
         target = Block taken;
       });
  continue_along cx ~at ~next (default_edge fallen)

(* Terminators *)

(* A return's or a tail call's span: no word names no slot, so A is 0. *)
let span_start ~first ~words = if words = 0 then 0 else first

let terminator cx ~next ~parameters (block : Ssa_ir.block)
    (slots : Slots_ir.terminator) =
  let at = block.place in
  match (block.terminator, slots) with
  | (Jump { target; _ } | Exit { target; _ }), Jump { moves } ->
      continue_along cx ~at ~next { target; moves; loads = [] }
  | Switch { subject; cases; default }, Switch { branches; scratch } ->
      write_switch cx ~next ~parameters
        { subject; cases; default; place = at }
        branches scratch
  | Compare_branch { comparison; holds; fails }, Compare_branch { scratch } ->
      compare_branch cx ~at ~next comparison ~holds ~fails scratch
  | Return _, Return { first; words; moves = placements } ->
      moves cx ~at placements;
      add cx ~at
        (made Opcode_ret (function
          | Slot_a -> span_start ~first ~words
          | Immediate -> words
          | (Slot_b | Constant | Delta | Function | Shape | Descriptor | Need
          | Word_index | Index_slot | Operation | Addend | Width | Displacement) as
            operand ->
              operand_not_given operand))
  | ( (Tail_call { callee; _ } | Tail_call_with_environment { callee; _ }),
      Tail_call { first; words; moves = placements } ) ->
      moves cx ~at placements;
      if Option.exists (Core_name.same_func callee) cx.wraps then
        put cx ~at (Site (Closure Wrapper_bounce));
      put cx ~at
        (Call_named
           { opcode = Opcode_tailcall; slot = span_start ~first ~words; words; callee })
  | Fault fault, Fault ->
      add cx ~at
        (made Opcode_fault (function
          | Immediate -> (Isa.fault_info fault).number
          | (Slot_a | Slot_b | Constant | Delta | Function | Shape | Descriptor | Need
          | Word_index | Index_slot | Operation | Addend | Width | Displacement)
            as operand ->
              operand_not_given operand))
  | Tail_call_value _, Tail_call { first; words; moves = placements } ->
      moves cx ~at placements;
      put cx ~at (Site (Closure Closure_call));
      add cx ~at
        (made Opcode_tailcallc (function
          | Slot_a -> first
          | Immediate -> words
          | (Slot_b | Constant | Delta | Function | Shape | Descriptor | Need
          | Word_index | Index_slot | Operation | Addend | Width | Displacement) as operand ->
              operand_not_given operand))
  | ( ( Jump _ | Exit _ | Switch _ | Compare_branch _ | Return _ | Tail_call _
  | Tail_call_with_environment _
      | Tail_call_value _ | Fault _ ),
      (Jump _ | Switch _ | Compare_branch _ | Return _ | Tail_call _ | Fault) ) ->
      Internal_error.at (Place.span block.place) "emission met slots of another terminator"

(* Block order *)

(* The block [block]'s code goes on to where no branch is taken: a jump's
   target, a known switch's case, the case a branch takes on zero, the arm
   a compare-and-branch instruction is not taken to, the
   default of a switch that compares (its last test's edge, whichever
   search).  [None] after a return, a tail call or a fault, and after a
   switch that compares with no default: its code falls into the last
   case it tests, which this does not follow, so that edge keeps its
   jump. *)
let goes_on_to cx (block : Ssa_ir.block) =
  match block.terminator with
  | Jump { target; _ } | Exit { target; _ } -> Some target
  | Switch { subject; cases; default } -> (
      let switch = { subject; cases; default; place = block.place } in
      match Select.switch cx.layout subject with
      | Static -> Option.map Select.way_target (known_way cx switch)
      | Branch ->
          Option.map Select.way_target
            (Select.case_or_default (zero_case cx switch) default)
      | Compare _ | Tag _ -> default)
  | Compare_branch { comparison; holds; fails } ->
      Some (if (Select.branch cx.layout comparison).taken_when_holds then fails else holds)
  | Return _ | Tail_call _ | Tail_call_with_environment _
  | Tail_call_value _ | Fault _ ->
      None

(* [successor], the block each of [blocks] goes on to, but [None] for one
   that enters a loop whose test is written last, so that only the loop's
   own blocks go on to that test.  Such a test is a header whose code
   leaves the loop where no branch is taken, so what stays in the loop is
   branched to, and which another block of the loop goes on to.  The
   function's entry is none, since every call would run the jump to it.

   The test then follows a block of the loop: from a block that goes on to
   it, the code goes on to the test and out of the loop, and nothing goes
   on into the loop but a jump back, so no cycle holds that block, and a
   chain that starts at a block no other goes on to reaches it. *)
let into_tests_last blocks successor =
  let another_goes_back { Loops.header; holds; each_pass = _ } =
    Seq.exists
      (fun (block, target) -> block <> header && holds.(block) && target = Some header)
      (Array.to_seqi successor)
  in
  let leaves { Loops.header; holds; each_pass = _ } =
    Option.fold ~none:false ~some:(fun target -> not holds.(target)) successor.(header)
  in
  let tested_last loop = loop.Loops.header <> 0 && leaves loop && another_goes_back loop in
  let loops = List.filter tested_last (Loops.of_blocks blocks) in
  let enters block target { Loops.header; holds; each_pass = _ } = target = header && not holds.(block) in
  Array.mapi
    (fun block ->
      Option.fold ~none:None ~some:(fun target ->
          if List.exists (enters block target) loops then None else Some target))
    successor

(* Whether [block]'s code ends in one branch and falls past it into [next], so
   that no label lies between the two. *)
let falls_past_branch cx (block : Ssa_ir.block) next =
  goes_on_to cx block = Some next
  &&
  match block.terminator with
  | Compare_branch _ -> true
  | Switch { subject; cases = _; default = _ } -> (
      match Select.switch cx.layout subject with
      | Branch -> true
      | Static | Compare _ | Tag _ -> false)
  | Jump _ | Exit _ | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _
  | Fault _ ->
      false

(* The edges that reach each block. *)
let edge_counts (blocks : Ssa_ir.block array) =
  let counts = Array.make (Array.length blocks) 0 in
  Array.iter
    (fun (block : Ssa_ir.block) ->
      List.iter
        (fun target -> counts.(target) <- counts.(target) + 1)
        (Liveness.successors block.terminator))
    blocks;
  counts

(* The order of a function's blocks in its code, the entry block first and
   each block written once.

   [Chained]: each block is followed by the block its code goes on to while
   that one is not yet placed, so the code falls into it with no jump, and
   a branch is one JNZ to its nonzero case, falling into its zero case,
   where SSA order often puts the nonzero case next and the branch is a JNZ
   over a JMP.  The entry block starts the first chain; each later chain
   starts at the next block in SSA order that no block goes on to, since a
   chain started at a block another goes on to would leave that one a jump
   back.  A chain reaches every block another goes on to with that one, so
   such a block is left unplaced only on a cycle of them, which the first
   of its blocks in SSA order starts last.

   [Tests_last], the compiler's choice: the same, but a loop's test follows
   one block of the loop (into_tests_last), and the loop is entered by a
   JMP to the test.  A pass that ends in that block ends in the branch that
   starts the next one; a pass that ends in another block of the loop still
   jumps to the test.

   [Ssa_order]: SSA order. *)
let block_order cx order (blocks : Ssa_ir.block array) =
  let count = Array.length blocks in
  let chained successor =
    let fallen_into = Array.make count false in
    Array.iter (Option.iter (fun target -> fallen_into.(target) <- true)) successor;
    let placed = Array.make count false in
    let rec chain written block =
      if placed.(block) then written
      else (
        placed.(block) <- true;
        let written = block :: written in
        match successor.(block) with
        | Some target -> chain written target
        | None -> written)
    in
    let every = List.init count Fun.id in
    let starts = (0 :: List.filter (fun block -> not fallen_into.(block)) every) @ every in
    if count = 0 then [] else List.rev (List.fold_left chain [] starts)
  in
  let successor = Array.map (goes_on_to cx) blocks in
  match order with
  | Ssa_order -> List.init count Fun.id
  | Chained -> chained successor
  | Tests_last -> chained (into_tests_last blocks successor)

(* Layout *)

(* A branch item's instruction with [delta]: [None] when the delta is out
   of reach; [Error] never names another operand, as its slot lies in the
   checked frame. *)
let branch_instruction ~delta opcode ~a ~b =
  let value (operand : Instruction.operand) =
    match operand with
    | Slot_a -> a
    | Slot_b | Immediate -> b
    | Delta -> delta
    | (Constant | Function | Shape | Descriptor | Need
    | Word_index | Index_slot | Operation | Addend | Width | Displacement) as
      operand ->
        operand_not_given operand
  in
  match Instruction.make opcode value with
  | Ok instruction -> Some instruction
  | Error Delta -> None
  | Error
      (Slot_a | Slot_b | Immediate | Constant | Function | Shape | Descriptor | Need
      | Word_index | Index_slot | Operation | Addend | Width | Displacement)
    ->
      Internal_error.unlocated "emission branched on a slot out of range"

(* A named call's instruction, its callee numbered by [function_id]. *)
let named_call ~function_id ~opcode ~slot ~words callee =
  made opcode (function
    | Slot_a -> slot
    | Immediate -> words
    | Function -> function_id callee
    | (Slot_b | Constant | Delta | Shape | Descriptor | Need
    | Word_index | Index_slot | Operation | Addend | Width | Displacement) as operand ->
        operand_not_given operand)

(* An item's length in bytes, which its opcode alone gives. *)
let length item =
  let of_opcode opcode = (Isa.opcode_info opcode).length in
  match item with
  | Place _ | Root_map _ | Site _ -> 0
  | Instruction instruction -> Instruction.length instruction
  | Call_named { opcode; _ } | Branch { opcode; _ } -> of_opcode opcode
  | Jump _ -> of_opcode Opcode_jmp

let label_pcs items =
  let add (labels, pc) (_, item) =
    match item with
    | Place label -> (Label_map.add label pc labels, pc)
    | Root_map _ | Site _ | Instruction _ | Call_named _ | Jump _ | Branch _ ->
        (labels, pc + length item)
  in
  fst (List.fold_left add (Label_map.empty, 0) items)

let branch_at span labels target =
  match Label_map.find_opt target labels with
  | Some at -> at
  | None ->
      Internal_error.at span "emission branched to a label it never placed"

(* Whether the step of [item] goes on to the one after it. *)
let goes_on = function
  | Instruction { opcode; _ } | Call_named { opcode; _ } -> (
      match (Isa.opcode_info opcode).flow with
      | Flow_return | Flow_end | Flow_tail | Flow_jump -> false
      | Flow_seq | Flow_cond | Flow_pause | Flow_call | Flow_refusal
      | Flow_opening -> true)
  | Jump _ -> false
  | Branch _ | Place _ | Root_map _ | Site _ -> true

(* The items written, [reversed], in order.  Under [Jump_past_jumps] each
   branch to a jump goes where that jump goes, and a jump that nothing comes
   to any more is left out. *)
let straightened jumps reversed =
  match jumps with
  | Jump_as_written -> List.rev reversed
  | Jump_past_jumps ->
      (* the target of the jump each label stands before *)
      let onward, _ =
        List.fold_left
          (fun (onward, ahead) (_, item) ->
            match (item, ahead) with
            | Place label, Some target -> (Label_map.add label target onward, ahead)
            | Place _, None -> (onward, None)
            | Jump target, (Some _ | None) -> (onward, Some target)
            | ( (Instruction _ | Branch _ | Root_map _ | Call_named _ | Site _),
                (Some _ | None) ) ->
                (onward, None))
          (Label_map.empty, None) reversed
      in
      (* a circle of jumps has no end, and any of its labels serves *)
      let rec last hops label =
        match Label_map.find_opt label onward with
        | Some target when hops > 0 -> last (hops - 1) target
        | Some _ | None -> label
      in
      let last = last (Label_map.cardinal onward) in
      let reached = Hashtbl.create 16 in
      let straight (at, item) =
        let to_last target =
          let target = last target in
          Hashtbl.replace reached target ();
          target
        in
        match item with
        | Jump target -> (at, Jump (to_last target))
        | Branch branch -> (at, Branch { branch with target = to_last branch.target })
        | Instruction _ | Place _ | Root_map _ | Call_named _ | Site _ -> (at, item)
      in
      let items = List.rev_map straight reversed in
      let comes_to = ref true in
      List.filter
        (fun (_, item) ->
          let before = !comes_to in
          comes_to :=
            (match item with
            | Place label -> before || Hashtbl.mem reached label
            | Jump _ | Instruction _ | Branch _ | Root_map _ | Call_named _ | Site _ -> goes_on item);
          match item with
          | Jump _ -> before
          | Place _ | Instruction _ | Branch _ | Root_map _ | Call_named _ | Site _ -> true)
        items

(* [item] at [pc] as the instruction it encodes, a branch with its delta
   from its own first byte to its label. *)
let resolved ~function_id span labels ~pc item =
  let branch opcode ~a ~b target =
    match branch_instruction ~delta:(branch_at span labels target - pc) opcode ~a ~b with
    | Some instruction -> Some instruction
    | None -> raise (Refused { span; reason = Branch_out_of_reach })
  in
  match item with
  | Place _ | Root_map _ | Site _ -> None
  | Instruction instruction -> Some instruction
  | Call_named { opcode; slot; words; callee } ->
      Some (named_call ~function_id ~opcode ~slot ~words callee)
  | Jump target -> branch Opcode_jmp ~a:0 ~b:0 target
  | Branch { opcode; a; b; target } -> branch opcode ~a ~b target

(* A map found at [pc]: a collection point's ([record] [None]) or a call
   continuation's, whose frame record is in slot [record]. *)
type found_map = { pc : int; slots : int list; record : int option }

(* [map] added to the maps found so far, newest first.  Two maps meet at
   one PC where a call's continuation is also a collection point, as a
   [CALL] followed by a [RESERVE], directly or across an elided jump to
   the next block.  The collection point's map then governs: it lists the
   references live on entry to the instruction there, which is what the
   collector reads of a frame that collects at that PC, with no bound.  A
   frame suspended at the call is read only below its record slot, with the
   same map: a reference the call keeps there and the map leaves out is one
   that nothing after the call reads, for the program can use it up without
   an instruction (a value built in place and dropped, a payload matched
   where it lies).  The other way about, a reference the map lists there
   must be one the call keeps, since no instruction could have put it there
   after the return; else the collector would follow a word that is none,
   and that is checked. *)
let add_map span map = function
  | last :: before when last.pc = map.pc -> (
      let joined ~point ~continuation ~record =
        let below = List.filter (fun slot -> slot < record) point.slots in
        if not (List.for_all (fun slot -> List.mem slot continuation.slots) below) then
          Internal_error.at span
            (Printf.sprintf
               "emission met a collection point at PC %d whose map below the record of the call \
                returning there is not within the continuation's"
               map.pc);
        point
      in
      match (last.record, map.record) with
      | Some record, None -> joined ~point:map ~continuation:last ~record :: before
      | None, Some record -> joined ~point:last ~continuation:map ~record :: before
      | None, None | Some _, Some _ ->
          Internal_error.at span
            (Printf.sprintf "emission met two collection points or two calls at PC %d" map.pc))
  | maps -> map :: maps

(* Whether [opcode] is the instruction a closure site of kind [site]
   names: a creation's allocation, a call through a function value, or a
   wrapper's direct tail call. *)
let site_opcode site (opcode : Isa.opcode) =
  let named : Isa.opcode list =
    match site with
    | Closure_built _ ->
        [ Opcode_alloc; Opcode_allocn; Opcode_allocrn; Opcode_allocr ]
    | Closure_call -> [ Opcode_callc; Opcode_tailcallc ]
    | Wrapper_bounce -> [ Opcode_tailcall ]
  in
  List.mem opcode named

(* The bytes of [items], the origin of each instruction, the root
   maps, the closure sites and the allocation sites by PC: the PC of each
   label, then each item encoded, its origin the place it was written with,
   each root map at the PC of the instruction that follows it, and each
   site at the PC of that instruction, which for a closure site must be
   the one its kind names (an allocation site's agreement with its opcode
   is checked where it is written, [allocation_site]).  An empty
   map is dropped once the maps at one PC are joined, since a PC with no
   map lists no slot. *)
let code ~function_id span items =
  let labels = label_pcs items in
  let buffer = Buffer.create 256 in
  let origins = ref [] in
  let maps = ref [] in
  let sites = ref [] in
  let allocations = ref [] in
  let pending = ref None in
  let pending_allocation = ref None in
  let services = ref [] in
  let encode (at, item) =
    let pc = Buffer.length buffer in
    match (item, resolved ~function_id span labels ~pc item) with
    | Site (Closure site), _ ->
        if Option.is_some !pending then
          Internal_error.at (Place.span at) "emission met two closure sites before one instruction";
        pending := Some site
    | Site (Allocation site), _ ->
        if Option.is_some !pending_allocation then
          Internal_error.at (Place.span at) "emission met two allocation sites before one instruction";
        pending_allocation := Some site
    | Site (Service number), _ -> services := (pc, number) :: !services
    | Root_map { slots; record }, _ ->
        maps := add_map span { pc; slots = List.sort_uniq Int.compare slots; record } !maps
    | (Place _ | Instruction _ | Call_named _ | Jump _ | Branch _), None -> ()
    | (Place _ | Instruction _ | Call_named _ | Jump _ | Branch _), Some instruction ->
        Option.iter
          (fun site ->
            if not (site_opcode site instruction.Instruction.opcode) then
              Internal_error.at (Place.span at)
                (Printf.sprintf "emission met a closure site at PC %d on an instruction of another kind" pc);
            sites := (pc, site) :: !sites;
            pending := None)
          !pending;
        (match !pending_allocation with
        | Some site when allocates instruction.Instruction.opcode ->
            allocations := (pc, site) :: !allocations;
            pending_allocation := None
        | None when not (allocates instruction.Instruction.opcode) -> ()
        | Some _ | None ->
            Internal_error.at (Place.span at)
              (Printf.sprintf
                 "emission met an allocation site and an allocating instruction apart at PC %d"
                 pc));
        Buffer.add_string buffer (Instruction.encode instruction);
        origins := (pc, at) :: !origins
  in
  List.iter encode items;
  if Option.is_some !pending || Option.is_some !pending_allocation then
    Internal_error.at span "emission met a site with no instruction";
  let root_maps =
    List.rev_map
      (fun ({ pc; slots; _ } : found_map) -> { Code_sections.pc; slots })
      (List.filter (fun (map : found_map) -> map.slots <> []) !maps)
  in
  ( Buffer.contents buffer, List.rev !origins, root_maps, List.rev !sites, List.rev !allocations,
    List.rev !services )

(* Functions *)

let rec zip what ~span visit xs ys =
  match (xs, ys) with
  | [], [] -> ()
  | x :: xs, y :: ys ->
      visit x y;
      zip what ~span visit xs ys
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span ("emission met slots of another count of " ^ what)

(* Reservations *)

(* The most words one RESERVE states: the range of its count, as the
   encoder takes it. *)
let reserve_limit = (Instruction.range Constant).high

(* What an instruction does to a reservation open before it, by the
   balance effect the instruction table gives each opcode it emits: a
   call's CALL or CALLC ends it; a computation ends it when one of its
   steps or field instructions does (a heap allocation of computed size,
   a step that does not fall through or one that may be refused), and takes from it when one
   takes, which is exactly when slot assignment gave it a reservation, of
   the words that step takes.  Its moves (MOV, LI, LIH) pass it on.  A
   computation whose effects and reservation disagree is an internal
   error, never a group that the verifier would refuse. *)
let role cx (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) :
    Reservations.role =
  match slots with
  | Call _ -> Ends
  | Compute { reservation; _ } -> (
      let selection = Select.assigned cx.layout instruction.operation slots in
      let takes_message =
        match selection with
        | Selected { message = Some { taken; descriptor = _ }; _ } -> taken > 0
        | Selected { message = None; _ } | By_convention -> false
      in
      let effects =
        match selection with
        | Selected { message = Some { taken = 0; descriptor = _ }; _ } ->
            (* A message that no heap takes: its step finds the reservation
               as it was. *)
            []
        | Selected { steps; fields; _ } ->
            List.map (fun (step : Select.step) -> step.opcode) steps
            @ List.map
                (fun (field : Select.field) ->
                  match field.access with
                  | Load _ -> Isa_types.Opcode_ldf
                  | Store _ -> Isa_types.Opcode_stf)
                fields
            |> List.map (fun opcode ->
                   let info = Isa.opcode_info opcode in
                   match info.flow with
                   (* Its edge lands past the computation's steps, and the
                      verifier counts nothing reserved where an edge lands. *)
                   | Flow_refusal -> Isa_types.Ends
                   | Flow_seq | Flow_cond | Flow_jump | Flow_end | Flow_pause | Flow_return
                   | Flow_call | Flow_tail | Flow_opening ->
                       info.balance_effect)
        | By_convention -> []
      in
      let has action = List.mem action effects in
      match (reservation, has Isa_types.Takes, has Isa_types.Ends) with
      | Some { words; _ }, true, false ->
          if not takes_message then Allocates words
          else if Select.gives_up instruction.operation then Receives_by words
          else Receives words
      | None, false, true -> Ends
      | None, false, false -> Passes
      | Some _, _, _ | None, true, _ ->
          Internal_error.at (Place.span instruction.place)
            "emission met a computation whose reservation disagrees with what its steps take \
             from or end")

(* A block's instructions with each computation's reservation replaced by
   the RESERVE emitted before it: one for each straight-line group of
   allocations (Reservations), at the group's first allocation, counting
   the words of the whole group, with that allocation's root map, which
   lists what is live where the RESERVE may collect; the later
   allocations of the group take from it and reserve nothing.  That one
   map suffices: nothing between the RESERVE and the group's end
   collects, so what is made after it is never a root of that
   collection.  The rewritten reservation means the RESERVE before the
   instruction, no longer that allocation's own need. *)
let grouped ~span ~before roles ~after (slots : Slots_ir.instruction list) =
  let counts = Reservations.counts ~span ~limit:reserve_limit ~before roles ~after in
  List.map2
    (fun (slot : Slots_ir.instruction) count ->
      match (slot, count) with
      | Compute ({ reservation = Some reservation; _ } as compute), Some words ->
          Slots_ir.Compute { compute with reservation = Some { reservation with words } }
      | Compute compute, None -> Compute { compute with reservation = None }
      | Call _, None -> slot
      | (Compute { reservation = None; _ } | Call _), Some _ ->
          Internal_error.at span "emission placed a reservation before no allocation")
    slots counts

(* Closure code's entry: an LDF of each word of each capture from the
   closure in slot 0, under the shape of the code's closures, whose payload
   is the captures' words in order.  Slot assignment keeps every capture
   clear of slot 0 and of the others, so the loads run in any order. *)
let capture_loads cx ~at code captures =
  let id = shape_id cx (Closure code) in
  ignore
    (List.fold_left
       (fun index capture ->
         let words = Layout.count cx.layout [ Core_name.var_type capture ] in
         if words > 0 then begin
           let first = first cx capture in
           for word = 0 to words - 1 do
             add cx ~at
               (made Opcode_ldf (function
                 | Slot_a -> first + word
                 | Slot_b -> 0
                 | Shape -> id
                 | Word_index -> index + word
                 | (Immediate | Constant | Delta | Function | Descriptor | Need
                 | Index_slot | Operation | Addend | Width | Displacement) as operand ->
                     operand_not_given operand))
           done
         end;
         index + words)
       0 captures)

(* Field runs *)

type field_steps = Fields_together | Fields_apart
type field_additions = Add_in_place | Add_apart

(* [items] with [rewrite] of each list of instructions that stand between two
   other items.  A label, a site and a root map are items of their own, so no
   list holds one: nothing jumps into it. *)
let side_by_side rewrite items =
  let flush instructions written =
    List.map (fun (at, instruction) -> (at, Instruction instruction))
      (rewrite instructions)
    @ written
  in
  let instructions, written =
    List.fold_right
      (fun (at, item) (instructions, written) ->
        match item with
        | Instruction instruction -> ((at, instruction) :: instructions, written)
        | Place _ | Call_named _ | Jump _ | Branch _ | Root_map _ | Site _ ->
            ([], (at, item) :: flush instructions written))
      items ([], [])
  in
  flush instructions written

(* A function as emission lays it out before its callees are numbered: the
   items its code, origins, root maps and closure sites are encoded from,
   and the last slot of its frame.  Everything the image holds of the function follows
   from it and the function ID of each callee. *)
type form = { ssa : Ssa_ir.func; last_slot : int; written : (Place.t * item) list }

let form_of ~search ~order ~jumps ~fields ~additions ~layout ~shapes ~constants ~constructor_of
    (func : Ssa_ir.func)
    (slots : Slots_ir.func) =
  let span = Core_name.func_span func.name in
  let firsts =
    List.fold_left
      (fun firsts (value : Slots_ir.value) ->
        Var_map.add value.var value.first firsts)
      Var_map.empty slots.values
  in
  let blocks = Array.of_list func.blocks in
  let parameters target =
    if target >= 0 && target < Array.length blocks then
      blocks.(target).parameters
    else Internal_error.at span "emission met an edge to no block"
  in
  let cx =
    {
      switch_search = search;
      layout;
      shapes;
      constants;
      constructor_of;
      firsts;
      items = [];
      stubs = [];
      uppers = 0;
      pasts = 0;
      wraps = Core_name.wrapped func.name;
    }
  in
  (match func.role with
  | Direct -> ()
  | Closure { captures } ->
      let at = Place.v span ~written_in:func.name ~entered_at:None in
      capture_loads cx ~at func.name captures);
  let block_slots = Array.of_list slots.blocks in
  if Array.length block_slots <> Array.length blocks then
    Internal_error.at span "emission met slots of another count of blocks";
  let roles label =
    let instructions = blocks.(label).instructions and slots = block_slots.(label).instructions in
    if List.compare_lengths instructions slots <> 0 then
      Internal_error.at span "emission met slots of another count of instructions";
    List.map2 (role cx) instructions slots
  in
  let edges = edge_counts blocks in
  (* [before] holds the roles of the block written last, where its code goes on
     to the next and no other edge reaches that one. *)
  let rec write ~before = function
    | [] -> ()
    | label :: rest ->
        let block = blocks.(label) and slots = block_slots.(label) in
        let next = match rest with next :: _ -> Some next | [] -> None in
        let only =
          Option.bind next (fun next ->
              if edges.(next) = 1 && falls_past_branch cx block next then Some next else None)
        in
        let own = roles label in
        put cx ~at:block.place (Place (Block label));
        zip "instructions" ~span (write_instruction cx) block.instructions
          (grouped ~span ~before own
             ~after:(Option.fold ~none:[] ~some:roles only)
             slots.instructions);
        terminator cx ~next ~parameters block slots.terminator;
        write ~before:(if Option.is_some only then own else []) rest
  in
  write ~before:[] (block_order cx order blocks);
  List.iter
    (fun (stub, at, edge) ->
      put cx ~at (Place (Stub stub));
      transfer cx ~at edge;
      jump cx ~at (Block edge.target))
    (List.rev cx.stubs);
  (* The additions first: a run would take the load or the store of one. *)
  let steps instructions =
    let added =
      match additions with
      | Add_in_place -> Field_additions.together instructions
      | Add_apart -> instructions
    in
    match fields with Fields_together -> Field_runs.together added | Fields_apart -> added
  in
  { ssa = func;
    last_slot = slots.frame - 1;
    written = side_by_side steps (straightened jumps cx.items) }

let encoded ~function_id form =
  let span = Core_name.func_span form.ssa.name in
  let code, origins, root_maps, closure_sites, allocation_sites, service_sites =
    code ~function_id span form.written
  in
  {
    name = form.ssa.name;
    code = { Code_sections.code; last_slot = form.last_slot; root_maps };
    origins;
    closure_sites;
    allocation_sites;
    service_sites;
  }

(* Keys *)

(* No two different forms have one key: every number is followed by a comma,
   every path is preceded by its length, and an item is its place, a tag of
   its kind and what it holds, an instruction being its bytes, whose count
   the first gives; a newline ends every item, and a site that adds nothing
   is its place and that newline. *)
let add_number buffer n =
  Buffer.add_string buffer (Int.to_string n);
  Buffer.add_char buffer ','

let add_span buffer (span : Span.t) =
  let path = Source_text.escaped_path span.file in
  add_number buffer (String.length path);
  Buffer.add_string buffer path;
  List.iter (add_number buffer)
    [ span.start.line; span.start.column; span.stop.line; span.stop.column ]

(* The spans of [place]'s chain, and of the calls it was reached by, which the
   debug section gives and the chain does not.  The names of the functions its
   constructs are written in stay out: two functions whose whole forms are
   equal, spans included, come from the same constructs. *)
let add_place buffer place =
  let add_links links =
    add_number buffer (List.length links);
    List.iter (fun link -> add_span buffer (Place.span link)) links
  in
  add_links (Place.chain place);
  add_links (Place.reached place)

let add_label buffer label =
  let letter, n = match label with Block n -> ('b', n) | Stub n -> ('s', n) | Upper n -> ('u', n) | Past n -> ('e', n) in
  Buffer.add_char buffer letter;
  add_number buffer n

let add_words buffer words =
  List.iter
    (fun (word : Layout.word) ->
      Buffer.add_char buffer
        (match word with Scalar -> 's' | Reference -> 'r' | Nullable_reference -> 'n'))
    words;
  Buffer.add_char buffer ';'

(* The layout of a function ID: whether a closure comes first, then which
   words of its parameters and of its result hold references. *)
let add_layout buffer layout (func : Ssa_ir.func) =
  Buffer.add_string buffer
    (match func.role with Direct -> "direct;" | Closure _ -> "closure;");
  (match func.blocks with
  | entry :: _ ->
      add_words buffer
        (List.concat_map
           (fun parameter -> Layout.words layout (Core_name.var_type parameter))
           entry.parameters)
  | [] -> Internal_error.at (Core_name.func_span func.name) "emission met a function with no block");
  add_words buffer (List.concat_map (Layout.words layout) func.results)

let add_item buffer ~callee (at, item) =
  add_place buffer at;
  (match item with
  | Instruction instruction ->
      Buffer.add_char buffer 'i';
      Buffer.add_string buffer (Instruction.encode instruction)
  | Call_named { opcode; slot; words; callee = named } ->
      Buffer.add_string buffer (Isa.opcode_info opcode).mnemonic;
      Buffer.add_char buffer ' ';
      List.iter (add_number buffer) [ slot; words ];
      (match (callee named : Merging.callee) with
      | Self -> Buffer.add_string buffer "self"
      | Member n ->
          Buffer.add_string buffer "member ";
          add_number buffer n
      | Class n ->
          Buffer.add_string buffer "class ";
          add_number buffer n)
  | Jump target ->
      Buffer.add_char buffer 'j';
      add_label buffer target
  | Branch { opcode; a; b; target } ->
      Buffer.add_string buffer (Isa.opcode_info opcode).mnemonic;
      Buffer.add_char buffer ' ';
      List.iter (add_number buffer) [ a; b ];
      add_label buffer target
  | Place label ->
      Buffer.add_char buffer 'p';
      add_label buffer label
  | Root_map { slots; record } ->
      Buffer.add_char buffer 'm';
      List.iter (add_number buffer) (List.sort_uniq Int.compare slots);
      Buffer.add_char buffer '/';
      Option.iter (add_number buffer) record
  | Site (Allocation _ | Service _) ->
      (* Only the item's origin goes in: an instruction holds the number of its
         service, and the opcode decides where an
         allocation goes, and the region it names is the source's name
         for the innermost region open, which the code does not hold. *)
      ()
  | Site (Closure site) -> (
      Buffer.add_char buffer 'c';
      match site with
      | Closure_built { captures } ->
          Buffer.add_char buffer 'b';
          add_number buffer captures
      | Closure_call -> Buffer.add_char buffer 'k'
      | Wrapper_bounce -> Buffer.add_char buffer 'w'));
  Buffer.add_char buffer '\n'

(* The key of [form]: its layout, the last slot of its frame, and each item
   with its origin, a callee named by [callee].  The selected instructions
   with their slots, the root maps, the closure sites, and the shapes and
   constants the instructions name by number are all items, so two
   functions that differ only in what a closure counter reports at one of
   their instructions are never merged. *)
let key layout form ~callee =
  let buffer = Buffer.create 1024 in
  add_layout buffer layout form.ssa;
  add_number buffer form.last_slot;
  Buffer.add_char buffer '\n';
  List.iter (add_item buffer ~callee) form.written;
  Buffer.contents buffer

(* Programs *)

type merging = Merge_equal | Emit_every

type program = {
  functions : func list;
  function_id : Core_name.func -> int;
  duplicate_bytes : int;
}

let numbered (functions : Ssa_ir.func list) =
  List.fold_left
    (fun (numbers, n) (func : Ssa_ir.func) -> (Func_map.add func.name n numbers, n + 1))
    (Func_map.empty, 0) functions
  |> fst

let number_of numbers func =
  match Func_map.find_opt func numbers with
  | Some n -> n
  | None ->
      Internal_error.at (Core_name.func_span func) "emission met a call of no function of the program"

let callees numbers form =
  List.filter_map
    (fun (_, item) ->
      match item with
      | Call_named { callee; _ } -> Some (number_of numbers callee)
      | Instruction _ | Jump _ | Branch _ | Place _ | Root_map _ | Site _ ->
          None)
    form.written

let code_bytes (func : func) = String.length func.code.code

module Int_set = Set.Make (Int)

(* The code bytes of every function [written] but the first of its class
   among them, the classes named by [kept]: zero exactly when no two
   functions written are equal. *)
let duplicate_bytes kept written =
  List.fold_left
    (fun (sum, seen) (f, func) ->
      if Int_set.mem kept.(f) seen then (sum + code_bytes func, seen)
      else (sum, Int_set.add kept.(f) seen))
    (0, Int_set.empty) written
  |> fst

let program search order jumps merging fields additions layout shapes constants checked =
  let ssa = Slots_check.program checked in
  let slots = Slots_check.slots checked in
  if List.compare_lengths ssa.functions slots.functions <> 0 then
    Internal_error.unlocated "emission met slots of another count of functions";
  let forms =
    Array.of_list
      (List.map2
         (form_of ~search ~order ~jumps ~fields ~additions ~layout ~shapes ~constants
            ~constructor_of:(Select.object_constructor ssa.objects))
         ssa.functions slots.functions)
  in
  let numbers = numbered ssa.functions in
  let kept =
    Merging.kept ~count:(Array.length forms)
      ~callees:(fun f -> callees numbers forms.(f))
      ~key:(fun f name -> key layout forms.(f) ~callee:(fun func -> name (number_of numbers func)))
  in
  (* The functions the image holds, in the program's order, each with the
     function it stands for: under merging, the one kept for its class. *)
  let emitted =
    List.filter
      (fun f -> match merging with Merge_equal -> kept.(f) = f | Emit_every -> true)
      (List.init (Array.length forms) Fun.id)
  in
  let ids =
    List.fold_left (fun (ids, id) f -> (Func_map.add forms.(f).ssa.name id ids, id + 1))
      (Func_map.empty, 0) emitted
    |> fst
  in
  let function_id func =
    let n = number_of numbers func in
    let standing = match merging with Merge_equal -> kept.(n) | Emit_every -> n in
    number_of ids forms.(standing).ssa.name
  in
  let rec encode written = function
    | [] -> Ok (List.rev written)
    | f :: rest -> (
        let form = forms.(f) in
        match encoded ~function_id form with
        | func -> encode ((f, func) :: written) rest
        | exception Refused { span; reason } -> Error { func = form.ssa.name; span; reason })
  in
  (* A function ID past the table's bound refuses the program before any
     call is encoded with it. *)
  match List.filteri (fun id _ -> id >= Image.max_functions) emitted with
  | first_past :: _ ->
      let name = forms.(first_past).ssa.name in
      Error { func = name; span = Core_name.func_span name; reason = Too_many_functions }
  | [] ->
      Result.map
        (fun written ->
          {
            functions = List.map snd written;
            function_id;
            duplicate_bytes = duplicate_bytes kept written;
          })
        (encode [] emitted)

let constant_bytes layout constants =
  Constant_section.bytes constants ~words:(words_of_constant layout constants)

let describe { func; span; reason } =
  let name = Core_name.func_text func in
  match reason with
  | Branch_out_of_reach ->
      Printf.sprintf
        "%s: %s is too large: a branch of its code reaches past the %d to %d \
         bytes a branch spans; split the function"
        (Span.describe span) name (Instruction.range Delta).low
        (Instruction.range Delta).high
  | Too_many_functions ->
      Printf.sprintf "%s: %s is past the %d functions an image holds"
        (Span.describe span) name Image.max_functions
