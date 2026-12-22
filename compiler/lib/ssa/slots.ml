(* Slot assignment: a validated SSA program and its Layout in, the slots of
   each function (Slots_ir) out, or the first function whose frame exceeds 256
   slots.

   For each function: liveness by backward dataflow over the blocks to a
   fixed point, then the live set after each instruction; then one walk of
   the blocks in reverse postorder that places each value at its
   definition in the lowest run of slots free there, after trying the
   places its uses prefer; then the moves of each terminator, once every
   block's parameters have slots.  A call's record slot is the slot above
   every value live across it, its results are its window, and its
   arguments are placed into the window by a simultaneous assignment.
   The frame size is read off the result.  Slots_check checks the result
   with a liveness of its own; read it next, then Slots_print. *)

type reason = Frame_full
type refusal = { func : Core_name.func; reason : reason }
type coalescing = Coalesce | Keep_moves

(* A slot at or above [max_frame] was needed, which is known as soon as a
   slot is fixed (pin, place_call, placement, span_moves), so no search
   runs past the frame bound; or selection named an instruction, switch or
   constant it does not compile (place_instruction, terminator_slots,
   sources).  Caught once
   in [program]. *)
exception Refused of reason

let max_frame = Image.max_frame_slots

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Var_set = Set.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Int_set = Set.Make (Int)

let operand_leaf = Select.operand_leaf

(* Parallel moves *)

let reads slot (move : Slots_ir.move) =
  match move.source with
  | Slot source -> source = slot
  | Constant_word _ -> false

let redirect ~from ~into (move : Slots_ir.move) : Slots_ir.move =
  if reads from move then { move with source = Slot into } else move

(* A move whose destination no pending move still reads can run; when
   none can, every pending destination is read by another pending move,
   so they form cycles: one destination is saved in the temporary and its
   readers read the temporary instead.  The cycle's moves then run as a
   chain before the next cycle is broken, so one temporary serves all. *)
let sequential ~(temporary : unit -> int) moves =
  let pending =
    ref (List.filter (fun (move : Slots_ir.move) -> not (reads move.destination move)) moves)
  in
  let ran = ref [] in
  while !pending <> [] do
    let ready (move : Slots_ir.move) =
      not (List.exists (reads move.destination) !pending)
    in
    match List.find_opt ready !pending with
    | Some move ->
        ran := move :: !ran;
        pending := List.filter (fun other -> other != move) !pending
    | None -> (
        match !pending with
        | [] -> ()
        | (first : Slots_ir.move) :: _ ->
            let temporary = temporary () in
            ran := { Slots_ir.destination = temporary; source = Slot first.destination } :: !ran;
            pending := List.map (redirect ~from:first.destination ~into:temporary) !pending)
  done;
  List.rev !ran

(* The function being assigned: its layout, blocks, liveness, and the
   slots placed so far. *)
type cx = {
  coalescing : coalescing;
  layout : Layout.t;
  role : Ssa_ir.role;
  blocks : Ssa_ir.block array;
  parameters : Core_name.var array array;
  entry_live : Var_set.t array;
      (* live on entry to each block's first instruction, the live
         parameters included *)
  live_after : Var_set.t array array;
      (* live after each instruction of each block *)
  live_out : Var_set.t array;  (* live after each block's terminator *)
  incoming : Core_ir.operand list list array;
      (* the arguments of each jump into each block *)
  payloads : payload list array;
      (* what each constructor case into each block passes it *)
  uses : use list Var_map.t;
  mutable first_slots : int Var_map.t;
  mutable placed : Slots_ir.value list;  (* in reverse order of placement *)
}

(* The payload leaves at [fields] of [subject], built by [constructor],
   which a case's edge passes to its target's parameters in order. *)
and payload = {
  subject : Core_ir.operand;
  constructor : Core_ir.constructor;
  fields : int list;
}

(* A use of a value that prefers a place for it. *)
and use =
  | Argument of { target : int; position : int }
      (* the [position]-th argument of a jump to block [target] *)
  | Window of { across : Var_set.t; offset : int }
      (* a call argument at word [offset] of the call's window; [across]
         is live across the call *)
  | Span_word of int  (* at this word of a return's or tail call's span *)
  | Run_word of { run : (Core_name.var * int) list; words : int; offset : int }
      (* at word [offset] of the [words] of the scratch run its
         instruction reads, whose values are at the offsets [run] gives *)

let width layout var = Layout.count layout [ Core_name.var_type var ]

let reference_offsets layout var =
  List.concat
    (List.mapi
       (fun offset (word : Layout.word) ->
         match word with
         | Reference | Nullable_reference -> [ offset ]
         | Scalar -> [])
       (Layout.words layout (Core_name.var_type var)))

let vars operands =
  List.filter_map
    (fun (operand : Core_ir.operand) ->
      match operand with Var var -> Some var | Constant _ -> None)
    operands

let var_set operands = Var_set.of_list (vars operands)

(* [operands span ~parameters operation]: what [operation] reads, in an
   instruction of the block whose parameters are [parameters], which a
   leave gives. *)
let operands span ~parameters (operation : Ssa_ir.operation) =
  match operation with
  | Enter_region { region = _; limit } -> Core_tree.limit_operands limit
  | Leave_region { region = _ } -> List.map (fun var -> Core_ir.Var var) parameters
  | Compute computation -> (
  match computation with
  | Operation { left; right; _ } | Integer_operation { left; right; _ } ->
      [ left; right ]
  | Convert { operand; _ } | Reverse_bytes { operand; _ } -> [ operand ]
  | Load_window { owner; offset; _ } -> [ owner; offset ]
  | Call _ | Call_value _ | Call_with_environment _ ->
      Select.window_operands (Option.get (Select.call_window operation))
  | Fn { captures; _ } -> captures
  | Construct { payload; _ } -> payload
  | New_ref { contents; _ } -> contents
  | Read_ref { ref; _ } -> [ ref ]
  | Write_ref { ref; value; _ } -> [ ref; value ]
  | New_array { length; initial; placement = _ } -> length :: initial
  | New_zeroed_array { length; _ } -> [ length ]
  | Freeze array -> [ array ]
  | Read_element { indexed; index } -> [ indexed; index ]
  | Write_element { array; index; value } -> array :: index :: value
  | Length indexed -> [ indexed ]
  | Fault _ | Match _ | Decide _ | Region_block _ ->
      Internal_error.at span
        "slot assignment met an instruction that is not a leaf computation")

(* The words an instruction writes from its result's first slot: the result's
   own, or the words of its selection's parts placed there when more (a
   comparison of two 64-bit values writes two). *)
let written_width layout (selection : Select.selection) result =
  let own = width layout result in
  match selection with
  | Selected selection -> max own (Select.placed selection)
  | By_convention -> own

let case_target (case : Ssa_ir.case) =
  match case with
  | Value_case { target; _ } | Constructor_case { target; _ } -> target

let successors (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; _ } | Exit { target; _ } -> [ target ]
  | Switch { cases; default; _ } ->
      List.map case_target cases @ Option.to_list default
  | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> []

(* Blocks in reverse postorder from the entry, so a block follows its
   dominator.  The order follows every edge a terminator names, so every
   block of the function is in it and gets its slots, even a case's block
   that a switch whose case is known never goes to; liveness follows only
   the edges the code can take (Select.flow). *)
let reverse_postorder (blocks : Ssa_ir.block array) =
  let seen = Array.make (Array.length blocks) false in
  let order = ref [] in
  let rec visit label =
    if not seen.(label) then begin
      seen.(label) <- true;
      List.iter visit (successors blocks.(label).terminator);
      order := label :: !order
    end
  in
  visit 0;
  !order

(* Liveness *)

(* [terminator_uses blocks entry flow terminator]: the variables
   [terminator] reads, given what is live on entry to each block
   ([entry]) and its [flow]: what that says it reads.  A jump
   reads an argument only where the parameter it is passed to is live
   there: passed to a dead parameter, the argument is moved nowhere, so
   it is no use: a value used last by such a jump is dead before it, so
   no root map after its last real use lists it.  Liveness is the
   least solution, so a parameter a loop only passes back to itself is
   dead. *)
let terminator_uses (blocks : Ssa_ir.block array) entry (flow : Select.flow)
    (terminator : Ssa_ir.terminator) =
  match terminator with
  | Jump { target; arguments } | Exit { target; arguments } ->
      var_set
        (List.concat
           (List.map2
              (fun parameter argument ->
                if Var_set.mem parameter entry.(target) then [ argument ] else [])
              blocks.(target).parameters arguments))
  | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Switch _ | Return _
  | Fault _ ->
      var_set flow.reads

let live_before_terminator blocks entry flow (block : Ssa_ir.block) live_out =
  Var_set.union live_out (terminator_uses blocks entry flow block.terminator)

(* The live sets after each instruction of [block], given what is live
   on entry to each block and after [block]'s terminator. *)
let live_after_instructions blocks entry flow (block : Ssa_ir.block) live_out =
  let instructions = Array.of_list block.instructions in
  let after = Array.make (Array.length instructions) Var_set.empty in
  let live = ref (live_before_terminator blocks entry flow block live_out) in
  for index = Array.length instructions - 1 downto 0 do
    let instruction = instructions.(index) in
    after.(index) <- !live;
    live :=
      Var_set.union
        (var_set
           (operands instruction.span ~parameters:block.parameters instruction.operation))
        (Var_set.diff !live (Var_set.of_list instruction.defined))
  done;
  (after, !live)

let entry_live blocks entry flow (block : Ssa_ir.block) live_out =
  snd (live_after_instructions blocks entry flow block live_out)

let liveness (flows : Select.flow array) (blocks : Ssa_ir.block array) order =
  let count = Array.length blocks in
  let entry = Array.make count Var_set.empty in
  let out = Array.make count Var_set.empty in
  let changed = ref true in
  let postorder = List.rev order in
  while !changed do
    changed := false;
    List.iter
      (fun label ->
        let block = blocks.(label) in
        let live_out =
          List.fold_left
            (fun live target ->
              Var_set.union live
                (Var_set.diff entry.(target)
                   (Var_set.of_list blocks.(target).parameters)))
            Var_set.empty
            flows.(label).targets
        in
        let live_in = entry_live blocks entry flows.(label) block live_out in
        if not (Var_set.equal live_out out.(label) && Var_set.equal live_in entry.(label))
        then begin
          changed := true;
          out.(label) <- live_out;
          entry.(label) <- live_in
        end)
      postorder
  done;
  (entry, out)


(* Words of values and operands *)

let total_width layout operands =
  Layout.count layout (List.map operand_leaf operands)

let slot cx var = Var_map.find_opt var cx.first_slots

(* The slots of [vars] that have been placed. *)
let words cx vars =
  Var_set.fold
    (fun var words ->
      match slot cx var with
      | None -> words
      | Some first ->
          let width = width cx.layout var in
          List.fold_left
            (fun words offset -> Int_set.add (first + offset) words)
            words
            (List.init width Fun.id))
    vars Int_set.empty

(* The reference slots of [vars], ascending. *)
let reference_slots cx vars =
  Var_set.fold
    (fun var slots ->
      match slot cx var with
      | None -> slots
      | Some first ->
          List.map (fun offset -> first + offset) (reference_offsets cx.layout var)
          @ slots)
    vars []
  |> List.sort_uniq Int.compare

(* The words of [operand], where a move reads them. *)
let sources cx span (operand : Core_ir.operand) : Slots_ir.source list =
  let count = Layout.count cx.layout [ operand_leaf operand ] in
  match operand with
  | Constant constant ->
      List.init count (fun word -> Slots_ir.Constant_word { constant; word })
  | Var var -> (
      match slot cx var with
      | Some first -> List.init count (fun offset -> Slots_ir.Slot (first + offset))
      | None when count = 0 -> []
      | None -> Internal_error.at span "slot assignment read a value before placing it")

(* The record slot of a call: the slot above every value live across it. *)
let record_slot cx across =
  Var_set.fold
    (fun var top ->
      match slot cx var with
      | Some first -> max top (first + width cx.layout var)
      | None -> top)
    across 0

(* [moves] made sequential, with a temporary slot that holds no word of
   [preserve] and that [moves] neither read nor write.  The temporary is
   sought only when a cycle needs it, so a placement without one fits a
   full frame. *)
let placement ~preserve (moves : Slots_ir.move list) =
  let busy =
    List.fold_left
      (fun busy (move : Slots_ir.move) ->
        let busy = Int_set.add move.destination busy in
        match move.source with
        | Slot source -> Int_set.add source busy
        | Constant_word _ -> busy)
      preserve moves
  in
  let rec free slot =
    if slot >= max_frame then raise (Refused Frame_full)
    else if Int_set.mem slot busy then free (slot + 1)
    else slot
  in
  sequential ~temporary:(fun () -> free 0) moves

(* Preferred places *)

let placed_all cx vars =
  Var_set.for_all
    (fun var -> Option.is_some (slot cx var) || width cx.layout var = 0)
    vars

let preferred_by_use cx use =
  match use with
  | Run_word { run; words = _; offset } ->
      List.filter_map
        (fun (other, at) ->
          match slot cx other with
          | Some first when first >= at -> Some (first - at + offset)
          | Some _ | None -> None)
        run
  | Argument { target; position } ->
      let parameters = cx.parameters.(target) in
      if position < Array.length parameters then
        Option.to_list (slot cx parameters.(position))
      else []
  | Window { across; offset } ->
      if placed_all cx across then [ record_slot cx across + 1 + offset ]
      else []
  | Span_word offset -> [ offset ]

let preferred_by_uses cx var =
  match Var_map.find_opt var cx.uses with
  | None -> []
  | Some uses -> List.concat_map (preferred_by_use cx) uses

(* Whether [width] slots from [start] avoid every slot of [avoid], and
   either start at [shared]'s first slot or avoid its words. *)
let fits ~avoid ~shared ~width start =
  let range = List.init width (fun offset -> start + offset) in
  start >= 0
  && start + width <= max_frame
  && (not (List.exists (fun slot -> Int_set.mem slot avoid) range))
  &&
  match shared with
  | None -> true
  | Some (first, shared_words) ->
      start = first
      || not (List.exists (fun slot -> Int_set.mem slot shared_words) range)

let pin cx var first =
  if first + width cx.layout var > max_frame then raise (Refused Frame_full);
  cx.first_slots <- Var_map.add var first cx.first_slots;
  cx.placed <- { Slots_ir.var; first } :: cx.placed

(* The lowest run of [width] slots that [fit] accepts. *)
let lowest fit width =
  let rec from start =
    if start + width > max_frame then raise (Refused Frame_full)
    else if fit start then start
    else from (start + 1)
  in
  from 0

(* The place of [var] in the lowest free run for the operands of the first
   instruction that reads it from one, so the others can come to lie
   beside it. *)
let with_room cx ~avoid var =
  let run_word use =
    match use with
    | Run_word { run = _; words; offset } -> Some (words, offset)
    | Argument _ | Window _ | Span_word _ -> None
  in
  let uses = Option.value (Var_map.find_opt var cx.uses) ~default:[] in
  Option.bind (List.find_map run_word uses) (fun (words, offset) ->
      let free = fits ~avoid ~shared:None ~width:words in
      let rec from start =
        if start + words > max_frame then None
        else if free start then Some (start + offset)
        else from (start + 1)
      in
      from 0)

(* Places [var] at the first of [preferred] where the [written] words its
   definition writes from its first slot fit, or else where it has room
   for a run of operands, or else at the lowest such run of slots. *)
let place cx ~avoid ~shared ~preferred ~written var =
  if width cx.layout var > 0 then begin
    let fit = fits ~avoid ~shared ~width:written in
    let first =
      match List.find_opt fit preferred with
      | Some first -> first
      | None -> (
          match with_room cx ~avoid var with
          | Some first when fit first -> first
          | Some _ | None -> lowest fit written)
    in
    pin cx var first
  end

let scratch_slots (scratch : Slots_ir.scratch option) =
  match scratch with
  | None -> Int_set.empty
  | Some { first; words } -> Int_set.of_list (List.init words (fun offset -> first + offset))

(* Scratch words: the lowest run of [words] slots that avoids [avoid]. *)
let place_scratch ~avoid words : Slots_ir.scratch option =
  if words = 0 then None
  else Some { first = lowest (fits ~avoid ~shared:None ~width:words) words; words }

(* Block parameters *)

(* The entry's parameter words are in slots 0 upward, in order; closure
   code's from slot 1, above the closure in slot 0 that every call of it
   passes first.  Closure code's captures, which it loads from that
   closure before its entry block runs, then take places clear of the
   closure, the entry's parameters and each other, so no load writes over
   what a later one reads or the entry block takes. *)
let pin_entry_parameters cx =
  let closure = match cx.role with Direct -> 0 | Closure _ -> 1 in
  let top =
    Array.fold_left
      (fun first parameter ->
        let width = width cx.layout parameter in
        if width > 0 then pin cx parameter first;
        first + width)
      closure cx.parameters.(0)
  in
  match cx.role with
  | Direct -> ()
  | Closure { captures } ->
      ignore
        (List.fold_left
           (fun avoid capture ->
             place cx ~avoid ~shared:None ~preferred:(preferred_by_uses cx capture)
               ~written:(width cx.layout capture) capture;
             Int_set.union avoid (words cx (Var_set.singleton capture)))
           (Int_set.of_list (List.init top Fun.id))
           captures)

(* The first word in [subject]'s slots of the payload leaf that a case
   passes to the parameter at [position], where its value lies in slots. *)
let payload_slot cx { subject; constructor; fields } position =
  match (Select.payload_source cx.layout constructor, subject) with
  | Subject_words, Var subject ->
      Option.map
        (fun first ->
          first
          + Select.tag_words cx.layout constructor
          + Select.payload_words_before cx.layout constructor (List.nth fields position))
        (slot cx subject)
  | Subject_words, Constant _ | Fields _, _ -> None

(* A parameter avoids what is live into its block and the block's other
   parameters.  Of the words of the subject of a constructor case into the
   block, it takes the very words its payload leaf already lies in, so the
   case's edge moves nothing, or none; that needs the subject dead in the
   block, and the one case the only way in with a payload.  It then tries
   the slot an incoming jump's argument is in. *)
let place_join_parameters cx label =
  let parameters = cx.parameters.(label) in
  let live =
    Var_set.diff cx.entry_live.(label) (Var_set.of_list (Array.to_list parameters))
  in
  let payloads = cx.payloads.(label) in
  let subject_words =
    words cx (var_set (List.map (fun payload -> payload.subject) payloads))
  in
  let avoid = ref (words cx live) in
  Array.iteri
    (fun position parameter ->
      let in_place =
        match (cx.coalescing, payloads) with
        | Coalesce, [ payload ] -> payload_slot cx payload position
        | (Coalesce | Keep_moves), _ -> None
      in
      let shared = Option.map (fun first -> (first, subject_words)) in_place in
      let avoid_subject =
        match in_place with Some _ -> !avoid | None -> Int_set.union !avoid subject_words
      in
      let incoming =
        List.filter_map
          (fun arguments ->
            match List.nth_opt arguments position with
            | Some (Core_ir.Var argument) -> slot cx argument
            | Some (Constant _) | None -> None)
          cx.incoming.(label)
      in
      place cx ~avoid:avoid_subject ~shared
        ~preferred:(Option.to_list in_place @ incoming @ preferred_by_uses cx parameter)
        ~written:(width cx.layout parameter) parameter;
      avoid := Int_set.union !avoid (words cx (Var_set.singleton parameter)))
    parameters

let place_parameters cx label =
  if label = 0 then pin_entry_parameters cx else place_join_parameters cx label

(* Instructions *)

(* The first operand of a two-address form, or the first payload leaf of
   a constructor without a tag (its selection's first part), when the
   instruction is its last use: the result may take its first slot. *)
let shared_first cx selection live_after =
  match Select.first selection with
  | Some first when (not (Var_set.mem first live_after)) && Option.is_some (slot cx first) ->
      Some first
  | Some _ | None -> None

(* Whether the operands of a commutative operation are taken in the order
   selection does not choose by itself.  An operand in front saves its copy
   where the instruction is its last use, and one move more where a use of
   the result wants that operand's place; a constant in front costs the
   load it costs in a scratch word.  The order that saves more is taken. *)
let exchanged cx (instruction : Ssa_ir.instruction) (selection : Select.t) ~live_after =
  let wanted = List.concat_map (preferred_by_uses cx) instruction.defined in
  let saves (operand : Core_ir.operand) =
    match operand with
    | Constant _ -> 1
    | Var var -> (
        match slot cx var with
        | Some first when not (Var_set.mem var live_after) ->
            if List.mem first wanted then 2 else 1
        | Some _ | None -> 0)
  in
  match (cx.coalescing, selection.exchange, selection.parts) with
  | Coalesce, Some other, { operand = first; _ } :: _ -> saves other > saves first
  | (Coalesce | Keep_moves), (Some _ | None), _ -> false

(* Results that one step writes together, the leaves of an element read,
   take one run of slots in leaf order, which avoids [avoid]. *)
let place_run cx ~avoid defined =
  let widths = List.map (width cx.layout) defined in
  let total = List.fold_left ( + ) 0 widths in
  if total > 0 then
    ignore
      (List.fold_left2
         (fun at var width ->
           if width > 0 then pin cx var at;
           at + width)
         (lowest (fits ~avoid ~shared:None ~width:total) total)
         defined widths)

(* A result avoids what is live after its instruction and every operand
   but a shared first one; several results are one run. *)
let place_results cx label (instruction : Ssa_ir.instruction) selection ~scratch ~live_after =
  let operands =
    operands instruction.span ~parameters:cx.blocks.(label).parameters instruction.operation
  in
  let shared_var = shared_first cx selection live_after in
  let defined = Var_set.of_list instruction.defined in
  let operand_vars =
    match shared_var with
    | Some first -> Var_set.remove first (var_set operands)
    | None -> var_set operands
  in
  let avoid =
    Int_set.union (scratch_slots scratch)
      (words cx (Var_set.union (Var_set.diff live_after defined) operand_vars))
  in
  let shared =
    Option.bind shared_var (fun first ->
        Option.map
          (fun first_slot -> (first_slot, words cx (Var_set.singleton first)))
          (slot cx first))
  in
  let shared_slot = Option.to_list (Option.map fst shared) in
  match instruction.defined with
  | [] | [ _ ] ->
      List.iter
        (fun result ->
          place cx ~avoid ~shared
            ~preferred:(shared_slot @ preferred_by_uses cx result)
            ~written:(written_width cx.layout (Selected selection) result)
            result)
        instruction.defined
  | _ :: _ :: _ -> place_run cx ~avoid instruction.defined

(* The words [written] from [var]'s first slot. *)
let written_words cx var written =
  match slot cx var with
  | Some first -> Int_set.of_list (List.init written (fun offset -> first + offset))
  | None -> Int_set.empty

(* The words the steps of [selection] write at the instruction's results. *)
let result_words cx (instruction : Ssa_ir.instruction) selection =
  List.fold_left
    (fun written result ->
      Int_set.union written
        (written_words cx result (written_width cx.layout (Selected selection) result)))
    Int_set.empty instruction.defined

(* The scratch run of [sources], the words a computation loads into it:
   the lowest that avoids [avoid]; or, where the steps only read the run,
   one that lies on a word of [sources] already in its place and leaves
   the fewest words to move, if it takes fewer moves.  A word not in place
   there takes no slot of [kept], which the steps read or write or which is
   live after them; it may take an operand's that dies, the placement being
   simultaneous.  Each word of [sources] gives one run to try.  [results]
   are the words the steps write. *)
let place_operands cx label (instruction : Ssa_ir.instruction) (selection : Select.t) ~results
    ~live_after : Slots_ir.scratch option =
  let sources = List.concat_map (sources cx instruction.span) selection.scratch in
  let across = Var_set.diff live_after (Var_set.of_list instruction.defined) in
  let kept =
    Int_set.union results
      (words cx (Var_set.union across (Var_set.of_list (Select.step_values selection))))
  in
  let avoid =
    let read =
      operands instruction.span ~parameters:cx.blocks.(label).parameters instruction.operation
    in
    Int_set.union kept (words cx (var_set read))
  in
  let words = List.length sources in
  let apart = place_scratch ~avoid words in
  let at_slot slot (source : Slots_ir.source) =
    match source with Slot source -> source = slot | Constant_word _ -> false
  in
  let moved first =
    List.length
      (List.filteri (fun offset source -> not (at_slot (first + offset) source)) sources)
  in
  let fits first =
    first >= 0
    && first + words <= max_frame
    && List.for_all Fun.id
         (List.mapi
            (fun offset source ->
              let slot = first + offset in
              (at_slot slot source && not (Int_set.mem slot results))
              || not (Int_set.mem slot kept))
            sources)
  in
  let around offset (source : Slots_ir.source) =
    match source with
    | Slot slot when fits (slot - offset) -> Some (slot - offset)
    | Slot _ | Constant_word _ -> None
  in
  let better best first =
    match best with
    | Some best when (moved best, best) <= (moved first, first) -> Some best
    | Some _ | None -> Some first
  in
  (* Moves that form a cycle take one more each, so the moves are counted. *)
  let moves first =
    placement ~preserve:kept
      (List.mapi (fun offset source -> { Slots_ir.destination = first + offset; source }) sources)
  in
  if cx.coalescing = Coalesce && Select.keeps_scratch selection then
    match List.fold_left better None (List.filter_map Fun.id (List.mapi around sources)) with
    | Some first when List.length (moves first) < words -> Some { first; words }
    | Some _ | None -> apart
  else apart

(* A selected computation's moves: its parts placed at its result's place
   (the two-address copy, or the load of a constant, which replaces it;
   a constructor's tag, payload and unused words) and its scratch
   operands in the run [scratch], each word that is not there already
   loaded or copied; run as one simultaneous placement
   that keeps what is live across it and what its steps still read.  An
   allocation reserves its object's words first, while only what is live
   on entry holds a reference: the values live across it and its
   operands.  A computation that places no part (a ref's write, an
   element's read or write) has only its scratch operands to load. *)
let compute cx label (instruction : Ssa_ir.instruction) ~exchanged (selection : Select.t)
    ~(scratch : Slots_ir.scratch option) ~live_after : Slots_ir.instruction =
  let span = instruction.span in
  let parameters = cx.blocks.(label).parameters in
  let result =
    match instruction.defined with
    | [ result ] -> Some result
    | ([] | _ :: _ :: _) when Select.placed selection = 0 -> None
    | [] | _ :: _ :: _ ->
        Internal_error.at span
          "a selected computation places parts at a result's place and defines other than one leaf"
  in
  let across = Var_set.diff live_after (Var_set.of_list instruction.defined) in
  let preserve =
    words cx (Var_set.union across (Var_set.of_list (Select.step_values selection)))
  in
  let into first sources =
    List.mapi (fun offset source -> { Slots_ir.destination = first + offset; source }) sources
  in
  let part_sources (part : Select.part) =
    List.filteri (fun word _ -> word < part.words) (sources cx span part.operand)
  in
  let first_moves =
    match Option.bind result (slot cx) with
    | Some first -> into first (List.concat_map part_sources selection.parts)
    | None when Select.placed selection = 0 -> []
    | None -> Internal_error.at span "slot assignment placed no result of a selected computation"
  in
  let scratch_moves =
    match scratch with
    | Some { first; _ } -> into first (List.concat_map (sources cx span) selection.scratch)
    | None -> []
  in
  let reservation =
    Option.map
      (fun words : Slots_ir.reservation ->
        {
          words;
          roots =
            reference_slots cx
              (Var_set.union across
                 (var_set (operands span ~parameters instruction.operation)));
        })
      (Select.reserved selection)
  in
  (* A step that collects runs once the parts are placed, as its
     instruction's only step, reading no scratch word: what it must keep
     is what lives across the instruction, what it reads from its own
     slots, and the references among the placed parts. *)
  let step_roots =
    if not (Select.collects selection) then None
    else if List.length selection.steps <> 1 || selection.scratch <> [] then
      Internal_error.at span
        "a step that collects is not its instruction's only step, or reads scratch words"
    else
      match Option.bind result (slot cx) with
      | Some first ->
          Some
            (List.sort_uniq Int.compare
               (reference_slots cx
                  (Var_set.union across (Var_set.of_list (Select.step_values selection)))
               @ List.map (fun offset -> first + offset)
                   (Select.placed_references cx.layout selection)))
      | None -> Internal_error.at span "slot assignment placed no result of a step that collects"
  in
  Compute
    {
      exchanged;
      reservation;
      moves = placement ~preserve (first_moves @ scratch_moves);
      scratch;
      step_roots;
    }

(* Call_limits refuses a function over a call's argument or result words,
   and Lower compiles a call through a function value over them as a
   fault, before slot assignment, so a call over [limit] here is the
   compiler's error. *)
let over_limit span what ~limit words =
  if words > limit then
    Internal_error.at span
      (Printf.sprintf "%s of %d words reached slot assignment, over the %d of a call" what
         words limit)

let over_argument_limit cx span what (window : Select.window) =
  over_limit span what ~limit:Call_limits.max_argument_words
    (total_width cx.layout window.arguments)
(* A call: its record slot is above every
   value live across it, its results are defined from the slot above the
   record upward, and its arguments are placed there. *)
let place_call cx (instruction : Ssa_ir.instruction) ~live_after window :
    Slots_ir.instruction =
  let span = instruction.span in
  over_argument_limit cx span "a call's arguments" window;
  over_limit span "a call's results" ~limit:Call_limits.max_result_words
    (Layout.count cx.layout (List.map Core_name.var_type instruction.defined));
  let arguments = Select.window_operands window in
  let across = Var_set.diff live_after (Var_set.of_list instruction.defined) in
  let record = record_slot cx across in
  let window =
    max (total_width cx.layout arguments)
      (Layout.count cx.layout (List.map Core_name.var_type instruction.defined))
  in
  if record + 1 + window > max_frame then raise (Refused Frame_full);
  ignore
    (List.fold_left
       (fun first result ->
         let width = width cx.layout result in
         if width > 0 then pin cx result first;
         first + width)
       (record + 1) instruction.defined);
  let moves =
    List.mapi
      (fun offset source -> { Slots_ir.destination = record + 1 + offset; source })
      (List.concat_map (sources cx span) arguments)
  in
  Call
    {
      record;
      moves = placement ~preserve:(words cx across) moves;
      roots = reference_slots cx live_after;
    }

(* A region's leave gives its block's parameters as the values it
   defines, as a jump gives its arguments to its target's parameters: each
   result first tries the slot of the parameter it renames where the leave
   is that parameter's last use, which no other result takes, so a
   renaming moves nothing, and its moves place each live result's words as
   one simultaneous assignment that keeps what is live across the leave.
   Its step reads no slot.  Unlike a jump's argument, a parameter the leave
   gives is a use like any instruction's operand, live up to the leave even
   where its result is dead. *)
let place_leave cx (instruction : Ssa_ir.instruction) results ~live_after :
    Slots_ir.instruction =
  let across = Var_set.diff live_after (Var_set.of_list instruction.defined) in
  let dying (operand : Core_ir.operand) =
    match operand with
    | Var var when not (Var_set.mem var live_after) -> Some var
    | Var _ | Constant _ -> None
  in
  let renamed = List.filter_map dying results in
  (* the words of the dying operands other results rename *)
  let others_renamed operand =
    let own = dying operand in
    words cx
      (Var_set.of_list
         (List.filter
            (fun var -> not (Option.equal Core_name.same_var own (Some var)))
            renamed))
  in
  ignore
    (List.fold_left2
       (fun avoid result operand ->
         place cx ~avoid:(Int_set.union avoid (others_renamed operand)) ~shared:None
           ~preferred:
             (Option.to_list (Option.bind (dying operand) (slot cx))
             @ preferred_by_uses cx result)
           ~written:(width cx.layout result) result;
         Int_set.union avoid (words cx (Var_set.singleton result)))
       (words cx across) instruction.defined results);
  let moves =
    List.concat
      (List.map2
         (fun result operand ->
           match slot cx result with
           | Some first when Var_set.mem result live_after ->
               List.mapi
                 (fun offset source -> { Slots_ir.destination = first + offset; source })
                 (sources cx instruction.span operand)
           | Some _ | None -> [])
         instruction.defined results)
  in
  Compute
    {
      exchanged = false;
      reservation = None;
      moves = placement ~preserve:(words cx across) moves;
      scratch = None;
      step_roots = None;
    }

let place_instruction cx label index (instruction : Ssa_ir.instruction) :
    Slots_ir.instruction =
  let live_after = cx.live_after.(label).(index) in
  match instruction.operation with
  | Leave_region { region = _ } ->
      place_leave cx instruction
        (List.map (fun var -> Core_ir.Var var) cx.blocks.(label).parameters)
        ~live_after
  | Compute (Call _ | Call_value _ | Call_with_environment _) ->
      place_call cx instruction ~live_after
        (Option.get (Select.call_window instruction.operation))
  | Compute
      ( Fn _ | Operation _ | Integer_operation _ | Convert _ | Construct _
      | New_ref _ | Read_ref _ | Write_ref _ | New_array _ | New_zeroed_array _
      | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Fault _
      | Match _ | Decide _ | Region_block _ )
  | Enter_region _ -> (
      (* A run of operands is placed before the results where no part is
         placed at a result: an operand can keep its slot in the run, and
         a result is as well anywhere else. *)
      let place ~exchanged (selection : Select.t) =
        let operands results =
          place_operands cx label instruction selection ~results ~live_after
        in
        let results scratch =
          place_results cx label instruction selection ~scratch ~live_after
        in
        let scratch =
          match (cx.coalescing, selection.parts) with
          | Coalesce, [] ->
              let scratch = operands Int_set.empty in
              results scratch;
              scratch
          | (Coalesce | Keep_moves), _ ->
              results None;
              operands (result_words cx instruction selection)
        in
        compute cx label instruction ~exchanged selection ~scratch ~live_after
      in
      match Select.computation cx.layout instruction.operation with
      | Selected selection when exchanged cx instruction selection ~live_after -> (
          match Select.computation ~exchanged:true cx.layout instruction.operation with
          | Selected selection -> place ~exchanged:true selection
          | By_convention ->
              Internal_error.at instruction.span "selection exchanged a call's operands")
      | Selected selection -> place ~exchanged:false selection
      | By_convention ->
          Internal_error.at instruction.span "selection placed by the calling convention no call")

let place_block cx label =
  place_parameters cx label;
  let placed = ref [] in
  List.iteri
    (fun index instruction ->
      placed := place_instruction cx label index instruction :: !placed)
    cx.blocks.(label).instructions;
  List.rev !placed

(* Terminators *)

(* A jump places each argument in its parameter's slots when the
   parameter is live, keeping what is live into the target. *)
let jump_moves cx span target arguments =
  let parameters = Array.to_list cx.parameters.(target) in
  let live = cx.entry_live.(target) in
  let moves =
    List.concat
      (List.map2
         (fun parameter argument ->
           match slot cx parameter with
           | Some first when Var_set.mem parameter live ->
               List.mapi
                 (fun offset source ->
                   { Slots_ir.destination = first + offset; source })
                 (sources cx span argument)
           | Some _ | None -> [])
         parameters arguments)
  in
  placement
    ~preserve:(words cx (Var_set.diff live (Var_set.of_list parameters)))
    moves

(* The span a return or a tail call moves to slot 0: of slot 0 and the
   places where one of its words already is, the one whose placement
   takes the fewest moves, the lowest of those.  Nothing is live after
   it, so any span serves. *)
let span_moves cx span operands =
  let words = total_width cx.layout operands in
  let sources = List.concat_map (sources cx span) operands in
  (* A word already in place is a move of a slot onto itself, which
     [placement] leaves out but keeps its temporary off. *)
  let moves_from first =
    placement ~preserve:Int_set.empty
      (List.mapi
         (fun offset source -> { Slots_ir.destination = first + offset; source })
         sources)
  in
  let candidates =
    List.concat
      (List.mapi
         (fun offset (source : Slots_ir.source) ->
           match source with
           | Slot slot when slot >= offset && slot - offset + words <= max_frame ->
               [ slot - offset ]
           | Slot _ | Constant_word _ -> [])
         sources)
  in
  let better (best, best_moves) first =
    let moves = moves_from first in
    let count = List.length moves and best_count = List.length best_moves in
    if count < best_count || (count = best_count && first < best) then (first, moves)
    else (best, best_moves)
  in
  let first, moves = List.fold_left better (0, moves_from 0) candidates in
  (first, words, moves)

let terminator_slots cx label : Slots_ir.terminator =
  let block = cx.blocks.(label) in
  match block.terminator with
  | Jump { target; arguments } | Exit { target; arguments } ->
      Jump { moves = jump_moves cx block.span target arguments }
  | Switch { subject; _ } -> (
      (* The case constants are loaded where nothing live after the
         switch, and not the subject, is. *)
      let avoid = words cx (Var_set.union cx.live_out.(label) (var_set [ subject ])) in
      Switch
        {
          scratch =
            place_scratch ~avoid
              (Select.switch_words (Select.switch cx.layout subject));
        })
  | Return operands ->
      over_limit block.span "a return's results" ~limit:Call_limits.max_result_words
        (total_width cx.layout operands);
      let first, words, moves = span_moves cx block.span operands in
      Return { first; words; moves }
  | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ ->
      let window = Option.get (Select.tail_call_window block.terminator) in
      over_argument_limit cx block.span "a tail call's arguments" window;
      let first, words, moves = span_moves cx block.span (Select.window_operands window) in
      Tail_call { first; words; moves }
  | Fault _ -> Fault

(* The frame *)

(* The frame size: one above the highest slot a value, a move, a record,
   a span or scratch words name, and at least one. *)
let frame layout (values : Slots_ir.value list) (blocks : Slots_ir.block list) =
  let top = ref 1 in
  let reach slots = top := max !top slots in
  let reach_scratch (scratch : Slots_ir.scratch option) =
    Option.iter (fun ({ first; words } : Slots_ir.scratch) -> reach (first + words)) scratch
  in
  let reach_moves moves =
    List.iter
      (fun (move : Slots_ir.move) ->
        reach (move.destination + 1);
        match move.source with
        | Slot source -> reach (source + 1)
        | Constant_word _ -> ())
      moves
  in
  List.iter
    (fun ({ var; first } : Slots_ir.value) -> reach (first + width layout var))
    values;
  List.iter
    (fun (block : Slots_ir.block) ->
      List.iter
        (fun (instruction : Slots_ir.instruction) ->
          match instruction with
          | Compute { moves; scratch; _ } ->
              reach_scratch scratch;
              reach_moves moves
          | Call { record; moves; _ } ->
              reach (record + 1);
              reach_moves moves)
        block.instructions;
      match block.terminator with
      | Jump { moves } -> reach_moves moves
      | Return { first; words; moves } | Tail_call { first; words; moves } ->
          reach (first + words);
          reach_moves moves
      | Switch { scratch } -> reach_scratch scratch
      | Fault -> ())
    blocks;
  !top

(* The function *)

(* The uses of each value that prefer a place, in the order of the
   blocks, each block's after its instructions'. *)
let use_sites coalescing layout blocks order live_after =
  let uses = ref Var_map.empty in
  let add var use =
    uses :=
      Var_map.update var
        (fun found -> Some (use :: Option.value found ~default:[]))
        !uses
  in
  let add_words make operands =
    ignore
      (List.fold_left
         (fun offset (operand : Core_ir.operand) ->
           (match operand with
           | Var var -> add var (make offset)
           | Constant _ -> ());
           offset + Layout.count layout [ operand_leaf operand ])
         0 operands)
  in
  (* The values a computation reads from one scratch run, which are in
     place there when they lie side by side. *)
  let add_run (instruction : Ssa_ir.instruction) =
    match (coalescing, Select.computation layout instruction.operation) with
    | Coalesce, Selected ({ scratch = _ :: _ :: _ as scratch; _ } as selection)
      when Select.keeps_scratch selection ->
        let words, run =
          List.fold_left
            (fun (offset, run) (operand : Core_ir.operand) ->
              ( offset + Layout.count layout [ operand_leaf operand ],
                match operand with Var var -> (var, offset) :: run | Constant _ -> run ))
            (0, []) scratch
        in
        List.iter (fun (var, offset) -> add var (Run_word { run; words; offset })) run
    | (Coalesce | Keep_moves), (Selected _ | By_convention) -> ()
  in
  let add_instruction label index (instruction : Ssa_ir.instruction) =
    match instruction.operation with
    | Compute (Call _ | Call_value _ | Call_with_environment _) ->
        let across =
          Var_set.diff live_after.(label).(index)
            (Var_set.of_list instruction.defined)
        in
        add_words (fun offset -> Window { across; offset })
          (Select.window_operands
             (Option.get (Select.call_window instruction.operation)))
    | Compute
        ( Fn _ | Operation _ | Integer_operation _ | Convert _ | Construct _
        | New_ref _ | Read_ref _ | Write_ref _ | New_array _
        | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
        | Length _
        | Load_window _ | Reverse_bytes _ | Fault _ | Match _ | Decide _ | Region_block _ )
    | Enter_region _ | Leave_region _ ->
        add_run instruction
  in
  let add_terminator (terminator : Ssa_ir.terminator) =
    match terminator with
    | Jump { target; arguments } | Exit { target; arguments } ->
        List.iteri
          (fun position (argument : Core_ir.operand) ->
            match argument with
            | Var var -> add var (Argument { target; position })
            | Constant _ -> ())
          arguments
    | Return operands -> add_words (fun offset -> Span_word offset) operands
    | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ ->
        add_words (fun offset -> Span_word offset)
          (Select.window_operands (Option.get (Select.tail_call_window terminator)))
    | Switch _ | Fault _ -> ()
  in
  List.iter
    (fun label ->
      let block : Ssa_ir.block = blocks.(label) in
      List.iteri (add_instruction label) block.instructions;
      add_terminator block.terminator)
    order;
  Var_map.map List.rev !uses

(* The jumps' arguments and the constructor cases' payloads into each
   block. *)
let edges (blocks : Ssa_ir.block array) =
  let count = Array.length blocks in
  let incoming = Array.make count [] in
  let payloads = Array.make count [] in
  let add_case subject (case : Ssa_ir.case) =
    match case with
    | Constructor_case { constructor; fields; target } ->
        payloads.(target) <- { subject; constructor; fields } :: payloads.(target)
    | Value_case _ -> ()
  in
  Array.iter
    (fun (block : Ssa_ir.block) ->
      match block.terminator with
      | Jump { target; arguments } | Exit { target; arguments } ->
          incoming.(target) <- arguments :: incoming.(target)
      | Switch { subject; cases; _ } -> List.iter (add_case subject) cases
      | Return _ | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ | Fault _ -> ())
    blocks;
  (Array.map List.rev incoming, Array.map List.rev payloads)

let assign_function coalescing layout ~constructor_of (func : Ssa_ir.func) : Slots_ir.func =
  let blocks = Array.of_list func.blocks in
  let order = reverse_postorder blocks in
  let parameters target = blocks.(target).Ssa_ir.parameters in
  let flows =
    Array.map
      (fun (block : Ssa_ir.block) ->
        Select.flow layout ~constructor_of ~parameters block.terminator)
      blocks
  in
  let entry_live, live_out = liveness flows blocks order in
  let live_after =
    Array.mapi
      (fun label block ->
        fst (live_after_instructions blocks entry_live flows.(label) block live_out.(label)))
      blocks
  in
  let incoming, payloads = edges blocks in
  let cx =
    {
      coalescing;
      layout;
      role = func.role;
      blocks;
      parameters =
        Array.map
          (fun (block : Ssa_ir.block) -> Array.of_list block.parameters)
          blocks;
      entry_live;
      live_after;
      live_out;
      incoming;
      payloads;
      uses = use_sites coalescing layout blocks order live_after;
      first_slots = Var_map.empty;
      placed = [];
    }
  in
  let instructions = Array.make (Array.length blocks) [] in
  List.iter (fun label -> instructions.(label) <- place_block cx label) order;
  let assigned =
    List.init (Array.length blocks) (fun label ->
        {
          Slots_ir.instructions = instructions.(label);
          terminator = terminator_slots cx label;
        })
  in
  let values = List.rev cx.placed in
  {
    name = func.name;
    frame = frame layout values assigned;
    values;
    blocks = assigned;
  }

(* A place that saves a move can take a slot more than the lowest one, so a
   function whose frame is full with [Coalesce] is assigned with
   [Keep_moves]: coalescing refuses no function. *)
let assign coalescing layout ~constructor_of func =
  match assign_function coalescing layout ~constructor_of func with
  | slots -> slots
  | exception Refused Frame_full when coalescing = Coalesce ->
      assign_function Keep_moves layout ~constructor_of func

let program coalescing layout checked =
  let ssa = Ssa_check.program checked in
  let constructor_of = Select.object_constructor ssa.objects in
  let rec each assigned (functions : Ssa_ir.func list) =
    match functions with
    | [] -> Ok { Slots_ir.functions = List.rev assigned }
    | func :: rest -> (
        match assign coalescing layout ~constructor_of func with
        | slots -> each (slots :: assigned) rest
        | exception Refused reason -> Error { func = func.name; reason })
  in
  each [] ssa.functions

let describe { func; reason } =
  match reason with
  | Frame_full ->
      Printf.sprintf "%s needs more than the %d slots a frame holds" (Core_name.func_text func)
        max_frame
