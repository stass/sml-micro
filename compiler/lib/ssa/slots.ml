(* Slot assignment: a validated SSA program and its Layout in, the slots of
   each function (Slots_ir) out, or the first function whose frame exceeds 256
   slots.

   For each function: its liveness (Liveness); then one walk of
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
type additions = Add_constant | Load_constant
type elements = Access_in_place | Copy_operands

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

module Var_set = Liveness.Var_set

module Int_set = Set.Make (Int)
module Int_map = Map.Make (Int)

let operand_leaf = Select.operand_leaf
let var_set = Liveness.var_set
let operands = Liveness.operands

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
  branches : Slots_ir.branches;
  additions : additions;
  elements : elements;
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
  mutable rooms : room list;
      (* of the last value placed at each slot, one for each slot beside it *)
  mutable top : int;  (* one above the highest slot a value has taken *)
  crossing : Var_set.t Lazy.t;
      (* the values live across a call, which only an added constant's result
         is looked up in *)
  mutable kept : word Int_map.t;
      (* what a slot that no value lives in still holds of the scratch
         words the block has put there *)
  mutable first_slots : int Var_map.t;
  mutable placed : Slots_ir.value list;  (* in reverse order of placement *)
}

(* One word of a value or of a constant. *)
and word =
  | Value_part of { var : Core_name.var; word : int }
  | Constant_part of { constant : Core_ir.constant; word : int }

(* The slot where each value of [wanted] lies beside the one whose first slot
   is [beside], in a run that an instruction reads both from. *)
and room = { slot : int; beside : int; wanted : Core_name.var list }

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

(* The words an instruction writes from its result's first slot: the result's
   own, or, where it is all that is [defined], those its selection writes
   there when more (a comparison of two 64-bit values places two, the seal of
   an append writes three).  What is written of several results lies within
   the run of them all. *)
let written_width layout (selection : Select.selection) ~defined result =
  let own = width layout result in
  match (selection, defined) with
  | Selected selection, [ _ ] -> max own (Select.written selection)
  | Selected _, ([] | _ :: _ :: _) | By_convention, _ -> own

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

let uses cx var = Option.value (Var_map.find_opt var cx.uses) ~default:[]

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

let preferred_by_uses cx var = List.concat_map (preferred_by_use cx) (uses cx var)

(* The places beside the other values of [var]'s runs. *)
let preferred_by_runs cx var =
  List.concat_map
    (fun use ->
      match use with
      | Run_word _ -> preferred_by_use cx use
      | Argument _ | Window _ | Span_word _ -> [])
    (uses cx var)

(* The lowest places [var] can take in the windows of its uses by calls
   not all of whose live values have a place yet: above as many words as
   those values have. *)
let lowest_windows cx var =
  let lowest use =
    match use with
    | Window { across; offset } when not (placed_all cx across) ->
        let below = Var_set.fold (fun var words -> words + width cx.layout var) across 0 in
        Some (below + 1 + offset)
    | Window _ | Argument _ | Span_word _ | Run_word _ -> None
  in
  List.filter_map lowest (uses cx var)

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

(* The rooms that [var] at [first] gives the values of its runs that have no
   place yet. *)
let rooms_beside cx var first =
  let add rooms (slot, value) =
    let same, others = List.partition (fun (room : room) -> room.slot = slot) rooms in
    let wanted = List.concat_map (fun (room : room) -> room.wanted) same in
    { slot; beside = first; wanted = value :: wanted } :: others
  in
  let wanted_by use =
    match use with
    | Run_word { run; words = _; offset } ->
        List.filter_map
          (fun (value, at) ->
            if Core_name.same_var value var || Option.is_some (slot cx value) then None
            else Some (first - offset + at, value))
          run
    | Argument _ | Window _ | Span_word _ -> []
  in
  List.fold_left add [] (List.concat_map wanted_by (uses cx var))

let pin cx var first =
  let above = first + width cx.layout var in
  if above > max_frame then raise (Refused Frame_full);
  cx.rooms <-
    rooms_beside cx var first
    @ List.filter (fun room -> room.beside < first || room.beside >= above) cx.rooms;
  cx.top <- max cx.top above;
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
  Option.bind (List.find_map run_word (uses cx var)) (fun (words, offset) ->
      let free = fits ~avoid ~shared:None ~width:words in
      let rec from start =
        if start + words > max_frame then None
        else if free start then Some (start + offset)
        else from (start + 1)
      in
      from 0)

(* The rooms beside the values that live in [avoid], for others than [var].
   A value that has its place is wanted no more. *)
let rooms_kept cx ~avoid var =
  let rec unplaced = function
    | value :: rest when Option.is_some (slot cx value) -> unplaced rest
    | wanted -> wanted
  in
  let for_another = function
    | [] -> false
    | [ value ] -> not (Core_name.same_var value var)
    | _ :: _ :: _ -> true
  in
  cx.rooms <-
    List.filter_map
      (fun room ->
        match unplaced room.wanted with [] -> None | wanted -> Some { room with wanted })
      cx.rooms;
  List.filter (fun room -> Int_set.mem room.beside avoid && for_another room.wanted) cx.rooms
  |> List.map (fun room -> room.slot)
  |> Int_set.of_list

(* The place that [choose] gives [var] clear of the slots it is passed:
   [avoid], and the rooms of other values where that takes no slot above
   those already taken. *)
let clear_of_rooms cx ~avoid ~written var choose =
  let plain = choose avoid in
  let rooms = rooms_kept cx ~avoid var in
  let takes_a_room =
    List.exists (fun offset -> Int_set.mem (plain + offset) rooms) (List.init written Fun.id)
  in
  if not takes_a_room then plain
  else
    match choose (Int_set.union avoid rooms) with
    | clear when clear + written <= cx.top -> clear
    | _ -> plain
    | exception Refused Frame_full -> plain

(* Places [var] at the first of [preferred] where the [written] words its
   definition writes from its first slot fit, or else where it has room
   for a run of operands, or else at the lowest such run of slots; the last
   two clear of the rooms of others where that costs the frame nothing. *)
let place cx ~avoid ~shared ~preferred ~written var =
  if width cx.layout var > 0 then begin
    let fit avoid = fits ~avoid ~shared ~width:written in
    let choose avoid =
      match with_room cx ~avoid var with
      | Some first when fit avoid first -> first
      | Some _ | None -> lowest (fit avoid) written
    in
    let first =
      match List.find_opt (fit avoid) preferred with
      | Some first -> first
      | None -> clear_of_rooms cx ~avoid ~written var choose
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
   the places beside the other values of a run it is read from, since a
   loop reads the run each pass and enters once, and then the slot an
   incoming jump's argument is in. *)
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
        ~preferred:
          (Option.to_list in_place @ preferred_by_runs cx parameter @ incoming
         @ preferred_by_uses cx parameter)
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

(* The form [instruction]'s selection takes: an element access with its
   array and index copied where that is asked for; a constant added in one step
   where that is on and it can be, or else the order of a commutative
   operation's operands. *)
let form cx (instruction : Ssa_ir.instruction) (selection : Select.t) ~live_after :
    Slots_ir.form =
  if cx.elements = Copy_operands && Select.accesses_element selection then Element_copied
  else
    match (cx.additions, Select.added_constant instruction.operation) with
    | Add_constant, Some _ -> Constant_added
    | Add_constant, None | Load_constant, _ ->
        if exchanged cx instruction selection ~live_after then Exchanged else Chosen

(* Results that one step writes together, the leaves of an element read,
   take one run of slots in leaf order, which avoids [avoid]: from [shared]'s
   first slot where it fits there, and otherwise clear of its words. *)
let place_run cx ~avoid ~shared defined =
  let widths = List.map (width cx.layout) defined in
  let total = List.fold_left ( + ) 0 widths in
  let fit = fits ~avoid ~shared ~width:total in
  let first =
    match shared with
    | Some (first, _) when fit first -> first
    | Some _ | None -> lowest fit total
  in
  if total > 0 then
    ignore
      (List.fold_left2
         (fun at var width ->
           if width > 0 then pin cx var at;
           at + width)
         first defined widths)

(* A result avoids what is live after its instruction and every operand
   but a shared first one; several results are one run. *)
let place_results cx label (instruction : Ssa_ir.instruction) selection ~scratch ~live_after =
  let operands =
    operands (Place.span instruction.place) ~parameters:cx.blocks.(label).parameters instruction.operation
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
  (* An operand copied to the result's place saves that copy where it is
     already there.  The object a field is loaded from is not copied, so the
     places the field's uses want, which save a move, come first, and those
     a call's window may have.  The value a constant is added to is not
     copied either, so where it dies its slot is a place like any other; a
     result kept in a high slot raises the record of a call it lives across,
     so one that itself lives across a call then takes the lowest place of
     all, which is no higher than that slot. *)
  let written = written_width cx.layout (Selected selection) ~defined:instruction.defined in
  let preferred result =
    match (instruction.operation, shared_slot, selection.Select.parts) with
    | (Load_field _ | Read_flat _), _ :: _, _ ->
        preferred_by_uses cx result @ lowest_windows cx result @ shared_slot
    | (Compute _ | Write_flat _ | Enter_region _ | Leave_region _), _ :: _, []
      when Var_set.mem result (Lazy.force cx.crossing) ->
        [ lowest (fits ~avoid ~shared ~width:(written result)) (written result) ]
    | (Load_field _ | Read_flat _), [], _
    | (Compute _ | Write_flat _ | Enter_region _ | Leave_region _), _, [] ->
        preferred_by_uses cx result
    | (Compute _ | Write_flat _ | Enter_region _ | Leave_region _), _, _ :: _ ->
        shared_slot @ preferred_by_uses cx result
  in
  match instruction.defined with
  | [] | [ _ ] ->
      List.iter
        (fun result ->
          place cx ~avoid ~shared
            ~preferred:(preferred result)
            ~written:(written result) result)
        instruction.defined
  | _ :: _ :: _ -> place_run cx ~avoid ~shared instruction.defined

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
        (written_words cx result
           (written_width cx.layout (Selected selection) ~defined:instruction.defined result)))
    Int_set.empty instruction.defined

(* The words of [operand], each with where a move reads it. *)
let words_of cx span (operand : Core_ir.operand) =
  List.mapi
    (fun word source ->
      match operand with
      | Var var -> (source, Value_part { var; word })
      | Constant constant -> (source, Constant_part { constant; word }))
    (sources cx span operand)

let same_word a b =
  match (a, b) with
  | Value_part a, Value_part b -> a.word = b.word && Core_name.same_var a.var b.var
  | Constant_part a, Constant_part b ->
      a.word = b.word && Core_tree.same_constant a.constant b.constant
  | Value_part _, Constant_part _ | Constant_part _, Value_part _ -> false

(* The slots that still hold [word]. *)
let kept_at cx word =
  Int_map.fold (fun slot held slots -> if same_word held word then slot :: slots else slots) cx.kept []

let still_holds cx slot word =
  match Int_map.find_opt slot cx.kept with Some held -> same_word held word | None -> false

(* The moves that put [words] in the run from [first], but for the words
   that are still there. *)
let run_moves cx first words =
  List.concat
    (List.mapi
       (fun offset (source, word) ->
         let destination = first + offset in
         if still_holds cx destination word then [] else [ { Slots_ir.destination; source } ])
       words)

(* The scratch run of [sources], the words a computation loads into it:
   the lowest that avoids [avoid]; or, where the steps only read the run,
   one that lies on a word of [sources] already in its place and leaves
   the fewest words to move, if it takes fewer moves.  A word not in place
   there takes no slot of [taken], which the steps read or write or which is
   live after them; it may take an operand's that dies, the placement being
   simultaneous.  A word is in its place where it is the value's own slot,
   or a slot that still holds it from an earlier run.  Each word of
   [sources] gives a run to try for each place it is in.  [results] are the
   words the steps write. *)
let place_operands cx label (instruction : Ssa_ir.instruction) (selection : Select.t) ~results
    ~live_after : Slots_ir.scratch option =
  let sources =
    List.concat_map (words_of cx (Place.span instruction.place)) selection.scratch
  in
  let across = Var_set.diff live_after (Var_set.of_list instruction.defined) in
  let taken =
    Int_set.union results
      (words cx (Var_set.union across (Var_set.of_list (Select.step_values selection))))
  in
  let avoid =
    let read =
      operands (Place.span instruction.place) ~parameters:cx.blocks.(label).parameters instruction.operation
    in
    Int_set.union taken (words cx (var_set read))
  in
  let words = List.length sources in
  let apart = place_scratch ~avoid words in
  let own slot ((source : Slots_ir.source), _) =
    match source with Slot source -> source = slot | Constant_word _ -> false
  in
  let at_slot slot ((_, word) as source) = own slot source || still_holds cx slot word in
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
              (own slot source && not (Int_set.mem slot results))
              || not (Int_set.mem slot taken))
            sources)
  in
  let around offset ((source : Slots_ir.source), word) =
    let own = match source with Slot slot -> [ slot ] | Constant_word _ -> [] in
    List.filter fits (List.map (fun slot -> slot - offset) (own @ kept_at cx word))
  in
  let better best first =
    match best with
    | Some best when (moved best, best) <= (moved first, first) -> Some best
    | Some _ | None -> Some first
  in
  (* Moves that form a cycle take one more each, so the moves are counted. *)
  let moves first = placement ~preserve:taken (run_moves cx first sources)
  in
  if cx.coalescing = Coalesce && Select.keeps_scratch selection then
    match List.fold_left better None (List.concat (List.mapi around sources)) with
    | Some first when List.length (moves first) < words -> Some { first; words }
    | Some _ | None -> apart
  else apart

(* A selected computation's moves: its parts placed from its first result's
   place on (the two-address copy, or the load of a constant, which replaces it;
   a constructor's tag, payload and unused words) and its scratch
   operands in the run [scratch], each word that is not there already
   loaded or copied; run as one simultaneous placement
   that keeps what is live across it and what its steps still read.  An
   allocation reserves its object's words first, while only what is live
   on entry holds a reference: the values live across it and its
   operands.  A computation that places no part (a ref's write, an
   element's read or write) has only its scratch operands to load. *)
let compute cx label (instruction : Ssa_ir.instruction) ~form (selection : Select.t)
    ~(scratch : Slots_ir.scratch option) ~live_after : Slots_ir.instruction =
  let span = (Place.span instruction.place) in
  let parameters = cx.blocks.(label).parameters in
  let result =
    match instruction.defined with
    | [ result ] -> Some result
    | result :: _ :: _
      when Select.placed selection
           <= Layout.count cx.layout (List.map Core_name.var_type instruction.defined) ->
        Some result
    | [] when Select.placed selection = 0 -> None
    | [] | _ :: _ :: _ ->
        Internal_error.at span
          "a selected computation places more words than its results have"
  in
  let across = Var_set.diff live_after (Var_set.of_list instruction.defined) in
  let preserve =
    Int_set.union (scratch_slots scratch)
      (words cx (Var_set.union across (Var_set.of_list (Select.step_values selection))))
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
    | Some { first; _ } ->
        run_moves cx first (List.concat_map (words_of cx span) selection.scratch)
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
     instruction's first step: what it must keep is what lives across the
     instruction, what the steps read from their own slots, and the
     references among the placed parts and the scratch words. *)
  let step_roots =
    if not (Select.collects selection) then None
    else if not (Select.collects_first selection) then
      Internal_error.at span "a step that collects is not its instruction's first step"
    else
      let placed =
        match (Select.placed_references cx.layout selection, Option.bind result (slot cx)) with
        | [], _ -> []
        | offsets, Some first -> List.map (fun offset -> first + offset) offsets
        | _ :: _, None ->
            Internal_error.at span "slot assignment placed no result of a step that collects"
      in
      let loaded =
        match scratch with
        | Some { first; words = _ } ->
            List.map (fun offset -> first + offset) (Select.scratch_references cx.layout selection)
        | None -> []
      in
      Some
        (List.sort_uniq Int.compare
           (reference_slots cx
              (Var_set.union across (Var_set.of_list (Select.step_values selection)))
           @ placed @ loaded))
  in
  Compute
    {
      form;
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
  let span = (Place.span instruction.place) in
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
                 (sources cx (Place.span instruction.place) operand)
           | Some _ | None -> [])
         instruction.defined results)
  in
  Compute
    {
      form = Chosen;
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
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fault _
      | Match _ | Decide _ | Region_block _ | Scoped_call _ )
  | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ -> (
      (* A run of operands is placed before the results where no part is
         placed at a result: an operand can keep its slot in the run, and
         a result is as well anywhere else. *)
      let place form (selection : Select.t) =
        (* A reservation may collect before the moves. *)
        if Option.is_some (Select.reserved selection) then cx.kept <- Int_map.empty;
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
        compute cx label instruction ~form selection ~scratch ~live_after
      in
      match Select.computation cx.layout instruction.operation with
      | Selected chosen -> (
          let form = form cx instruction chosen ~live_after in
          match Select.computation ~form cx.layout instruction.operation with
          | Selected selection -> place form selection
          | By_convention ->
              Internal_error.at (Place.span instruction.place) "selection gave a computation the form of a call")
      | By_convention ->
          Internal_error.at (Place.span instruction.place) "selection placed by the calling convention no call")

(* The words that stay in the slots once [instruction] has run in [slots]:
   those of a run that its steps only read stay until their slots are
   written.  None stays past a call, whose callee writes above its record, a
   collection, which moves objects and corrects only the slots of its root
   map, or the entry or the leave of a region. *)
let keep_words cx (instruction : Ssa_ir.instruction) (slots : Slots_ir.instruction) =
  let forget written =
    cx.kept <- Int_map.filter (fun slot _ -> not (Int_set.mem slot written)) cx.kept
  in
  match
    ( cx.coalescing, instruction.operation, slots,
      Select.assigned cx.layout instruction.operation slots )
  with
  | ( Coalesce, (Compute _ | Load_field _ | Read_flat _ | Write_flat _),
      Compute { reservation = None; step_roots = None; moves; scratch; form = _ },
      Selected selection ) ->
      forget
        (Int_set.of_list (List.map (fun (move : Slots_ir.move) -> move.destination) moves));
      (match scratch with
      | Some { first; words = _ } when Select.keeps_scratch selection ->
          List.concat_map (words_of cx (Place.span instruction.place)) selection.scratch
          |> List.iteri (fun offset (_, word) ->
                 cx.kept <- Int_map.add (first + offset) word cx.kept)
      | Some _ | None -> forget (scratch_slots scratch));
      forget (result_words cx instruction selection)
  | ( (Coalesce | Keep_moves), (Compute _ | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _),
      (Compute _ | Call _), (Selected _ | By_convention) ) ->
      cx.kept <- Int_map.empty

let place_block cx label =
  cx.kept <- Int_map.empty;
  place_parameters cx label;
  let placed = ref [] in
  List.iteri
    (fun index instruction ->
      let slots = place_instruction cx label index instruction in
      keep_words cx instruction slots;
      placed := slots :: !placed)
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
      Jump { moves = jump_moves cx (Place.span block.place) target arguments }
  | Switch { subject; cases; default = _ } ->
      (* The case constants are loaded where nothing live after the
         switch, and not the subject, is. *)
      let avoid = words cx (Var_set.union cx.live_out.(label) (var_set [ subject ])) in
      Switch
        {
          branches = cx.branches;
          scratch =
            place_scratch ~avoid
              (Select.switch_words cx.branches cx.layout
                 (Select.switch cx.layout subject)
                 cases);
        }
  | Compare_branch { comparison = { left; right; _ } as comparison; holds = _; fails = _ } ->
      let avoid = words cx (Var_set.union cx.live_out.(label) (var_set [ left; right ])) in
      let constants = (Select.branch cx.layout comparison).scratch in
      Compare_branch { scratch = place_scratch ~avoid (total_width cx.layout constants) }
  | Return operands ->
      over_limit (Place.span block.place) "a return's results" ~limit:Call_limits.max_result_words
        (total_width cx.layout operands);
      let first, words, moves = span_moves cx (Place.span block.place) operands in
      Return { first; words; moves }
  | Tail_call _ | Tail_call_with_environment _ | Tail_call_value _ ->
      let window = Option.get (Select.tail_call_window block.terminator) in
      over_argument_limit cx (Place.span block.place) "a tail call's arguments" window;
      let first, words, moves = span_moves cx (Place.span block.place) (Select.window_operands window) in
      Tail_call { first; words; moves }
  | Fault _ -> Fault

(* The frame *)

(* The frame size: one above the highest slot a value, a move, a record,
   a span or scratch words name or a step of [code] writes, and at least one. *)
let frame layout (values : Slots_ir.value list) (code : Ssa_ir.block array)
    (blocks : Slots_ir.block list) =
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
  let firsts =
    List.fold_left
      (fun firsts ({ var; first } : Slots_ir.value) -> Var_map.add var first firsts)
      Var_map.empty values
  in
  let reach_written (instruction : Ssa_ir.instruction) selection =
    List.iter
      (fun result ->
        Option.iter
          (fun first ->
            reach (first + written_width layout selection ~defined:instruction.defined result))
          (Var_map.find_opt result firsts))
      instruction.defined
  in
  List.iteri
    (fun label (block : Slots_ir.block) ->
      List.iter2
        (fun (computed : Ssa_ir.instruction) (instruction : Slots_ir.instruction) ->
          reach_written computed (Select.assigned layout computed.operation instruction);
          match instruction with
          | Compute { moves; scratch; _ } ->
              reach_scratch scratch;
              reach_moves moves
          | Call { record; moves; _ } ->
              reach (record + 1);
              reach_moves moves)
        code.(label).instructions block.instructions;
      match block.terminator with
      | Jump { moves } -> reach_moves moves
      | Return { first; words; moves } | Tail_call { first; words; moves } ->
          reach (first + words);
          reach_moves moves
      | Switch { branches = _; scratch } | Compare_branch { scratch } -> reach_scratch scratch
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
        | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Fault _ | Match _ | Decide _ | Region_block _ | Scoped_call _ )
    | Load_field _ | Read_flat _ | Write_flat _ | Enter_region _ | Leave_region _ ->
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
    | Switch _ | Compare_branch _ | Fault _ -> ()
  in
  List.iter
    (fun label ->
      let block : Ssa_ir.block = blocks.(label) in
      List.iteri (add_instruction label) block.instructions;
      add_terminator block.terminator)
    order;
  Var_map.map List.rev !uses

(* The values live after a call that it does not define, for the calls that
   have at most as many as a frame has slots, so that the work for each call
   is bounded.  A call with more has a frame that is refused, is in a block
   the code never goes to, or crosses values of no word; leaving it out
   changes only which places are preferred. *)
let live_across_calls (blocks : Ssa_ir.block array) (live_after : Var_set.t array array) =
  let fit_a_frame live =
    Seq.length (Seq.take (max_frame + 1) (Var_set.to_seq live)) <= max_frame
  in
  let across label index crossing (instruction : Ssa_ir.instruction) =
    match Select.call_window instruction.operation with
    | Some _ ->
        let live =
          Var_set.diff live_after.(label).(index) (Var_set.of_list instruction.defined)
        in
        if fit_a_frame live then Var_set.union crossing live else crossing
    | None -> crossing
  in
  let crossing = ref Var_set.empty in
  Array.iteri
    (fun label (block : Ssa_ir.block) ->
      List.iteri
        (fun index instruction -> crossing := across label index !crossing instruction)
        block.instructions)
    blocks;
  !crossing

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
      | Compare_branch _ | Return _ | Tail_call _ | Tail_call_with_environment _
      | Tail_call_value _ | Fault _ ->
          ())
    blocks;
  (Array.map List.rev incoming, Array.map List.rev payloads)

let assign_function coalescing branches additions elements layout ~constructor_of (func : Ssa_ir.func) :
    Slots_ir.func =
  let blocks = Array.of_list func.blocks in
  let order = Liveness.reverse_postorder blocks in
  let { Liveness.entry = entry_live; out = live_out; after = live_after } =
    Liveness.of_blocks layout ~constructor_of blocks
  in
  let incoming, payloads = edges blocks in
  let cx =
    {
      coalescing;
      branches;
      additions;
      elements;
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
      crossing = lazy (live_across_calls blocks live_after);
      kept = Int_map.empty;
      rooms = [];
      top = 0;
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
    frame = frame layout values blocks assigned;
    values;
    blocks = assigned;
  }

(* A place that saves a move can take a slot more than the lowest one, so a
   function whose frame is full with [Coalesce] is assigned with
   [Keep_moves]: coalescing refuses no function. *)
let assign coalescing branches additions elements layout ~constructor_of func =
  match assign_function coalescing branches additions elements layout ~constructor_of func with
  | slots -> slots
  | exception Refused Frame_full when coalescing = Coalesce ->
      assign_function Keep_moves branches additions elements layout ~constructor_of func

let func coalescing branches additions elements layout ~constructor_of func =
  match assign coalescing branches additions elements layout ~constructor_of func with
  | slots -> Some slots
  | exception Refused Frame_full -> None

let program coalescing branches additions elements layout checked =
  let ssa = Ssa_check.program checked in
  let constructor_of = Select.object_constructor ssa.objects in
  let rec each assigned (functions : Ssa_ir.func list) =
    match functions with
    | [] -> Ok { Slots_ir.functions = List.rev assigned }
    | func :: rest -> (
        match assign coalescing branches additions elements layout ~constructor_of func with
        | slots -> each (slots :: assigned) rest
        | exception Refused reason -> Error { func = func.name; reason })
  in
  each [] ssa.functions

let describe { func; reason } =
  match reason with
  | Frame_full ->
      Printf.sprintf "%s needs more than the %d slots a frame holds" (Core_name.func_text func)
        max_frame
