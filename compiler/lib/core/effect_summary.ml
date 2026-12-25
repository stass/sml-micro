(* Effect_summary: the effects each function of the core program the
   locality rules accepted may have, and the effect annotations checked
   against them (see the interface).

   Each function is walked once, its nested blocks included, for its
   operations that have an effect; Function_values says which functions it
   calls by name, what each function value can be and which of them it calls.
   From the two comes one graph of facts, the same for every kind of effect,
   with an edge from a fact to each that follows from it: that a function has
   the effect whatever it is given, that a closure code has it with what its
   closures capture, that a function has it with what the program gives it,
   and that what a value can hold has it.  An edge costs the calls it stands
   for.

   Then, for each kind, the facts are settled in order of cost from the
   functions that run such an operation themselves, so each has a reason that
   is a shortest chain of calls.  A witness follows the reasons from a
   function down to the operation, and an annotation is broken where its
   function has an effect the annotation forbids.  A scoped call forbids its
   callback to wait: that rule is broken where a closure code that the
   callback can hold does.

   Entry points: [program], [witness], [check], [describe]. *)

type kind = Heap_allocation | Region_allocation | Waiting

type call = Function_values.call = { callee : Core_name.func; span : Span.t }

type placed_by = At | In_function

type witness = {
  calls : call list;
  then_in : Core_name.func option;
  operation : string;
  placed_by : placed_by;
  span : Span.t;
}

type rule =
  | Annotated of Core_ir.effect_annotation
  | Callback_of of Device_kind.call list

type violation = {
  func : Core_name.func;
  rule : rule;
  kind : kind;
  witness : witness;
}

module Func_order = struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end

module Func_map = Map.Make (Func_order)

(* What an operation with an effect builds or is, named only when a witness
   shows it. *)
type built =
  | Closure of Core_name.func
  | Constructed of Core_ir.constructor
  | Ref_cell
  | Array_object
  | Bit_string_object
  | Message
  | Receive
  | Sleep
  | Scope of Device_kind.call

(* An operation of a function's own with an effect, at [span]. *)
type own = { kind : kind; built : built; span : Span.t }

type effect_ = { kind : kind; built : built }

(* What the walk of one function finds, in the order it runs. *)
type walked = { func : Core_name.func; owns : own list }

(* Facts of the program, for one kind of effect.  [Alone]: the function has it
   whatever it is given.  [Closed]: a closure of the code has it, whatever a
   call passes: alone, or in a captured value that it calls.  [Given]: the
   function has it with some argument or captured value the program gives it.
   [Held]: a closure that the value can hold has it. *)
type fact =
  | Alone of Core_name.func
  | Closed of Core_name.func
  | Given of Core_name.func
  | Held of Function_values.value

(* Why a fact holds.  One about what a value holds is a chain of calls that
   starts as the code it holds is entered, which [Holds] names. *)
type reason =
  | Runs of own
  | Calls of call  (** the function called has it alone *)
  | As of fact
  | Enters of { value : Function_values.value; code : Core_name.func }
      (** the function calls the value, a closure of [code], which has it alone *)
  | Enters_given of { called : Function_values.value; origin : Function_values.value }
      (** the function calls [called], where it holds what [origin] can hold *)
  | Holds of Core_name.func  (** a closure of this code *)

(* A fact that follows from another, a chain of [calls] longer. *)
type edge = { follows : int; calls : int; reason : reason }

type graph = {
  numbered : fact -> int;
  facts : int;
  edges : edge list array;  (** from each fact, by its number *)
}

type t = {
  layout : Layout.t;
  graph : graph;
  values : Function_values.t;
  heap : reason Shortest_derivation.settled option array;
  region : reason Shortest_derivation.settled option array;
  waiting : reason Shortest_derivation.settled option array;
  steps : int;  (** the derivations taken in all *)
}

let placed (placement : Core_ir.placement) =
  match placement with Heap -> Heap_allocation | In _ -> Region_allocation

let array_placed (placement : Core_ir.array_placement) =
  match placement with Placed placement -> placed placement | Checked _ -> Region_allocation

(* A constructor builds an object only where its value is one built from
   its payload; any other lies in the value's slots or is the image's
   singleton. *)
let constructed layout (constructor : Core_ir.constructor) placement : effect_ list =
  match Layout.placement layout constructor.datatype constructor.index with
  | Object_built -> [ { kind = placed placement; built = Constructed constructor } ]
  | In_slots | Image_singleton -> []

(* A receive whose message is an allocation of [kind].  A message of no object takes
   no room, wherever it is placed. *)
let received kind (message : Core_ir.message) : effect_ list =
  let made : effect_ list = if message.words = 0 then [] else [ { kind; built = Message } ] in
  made @ [ { kind = Waiting; built = Receive } ]

(* The effects [computation] has of its own; what it calls has others. *)
let own_effects layout (computation : Core_ir.computation) : effect_ list =
  match computation with
  | Fn { code; placement; captures = _ } ->
      [ { kind = placed placement; built = Closure code } ]
  | Construct { constructor; placement; payload = _ } -> constructed layout constructor placement
  | New_ref { placement; contents = _ } -> [ { kind = placed placement; built = Ref_cell } ]
  | New_array { placement; length = _; initial = _ } ->
      [ { kind = array_placed placement; built = Array_object } ]
  | New_zeroed_array { placement; length = _; element = _ } ->
      [ { kind = placed placement; built = Array_object } ]
  | Build { place = Made { placement; string = _ }; length = _; fields = _ } ->
      [ { kind = placed placement; built = Bit_string_object } ]
  | Build_step (Reserve { placement; length = _ }) ->
      [ { kind = placed placement; built = Bit_string_object } ]
  | Build { place = Appended_to _; length = _; fields = _ }
  | Build_step (Copy _ | Put _ | Seal _) ->
      []
  | Message_step (Receive { placement; message; origin = _ }) ->
      received (placed placement) message
  | Message_step (Receive_by { deadline = _; closes = _; message; origin = _; given = _ }) ->
      received Heap_allocation message
  | Message_step (Sleep _) -> [ { kind = Waiting; built = Sleep } ]
  | Message_step
      ( Send _ | Instant_after _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect | Reply _ | Own_address
      | Service_address _ ) ->
      []
  | Scoped_call { operation; callback = _; device = _; need = _; arguments = _ } ->
      [ { kind = Region_allocation; built = Scope operation } ]
  | Call _ | Call_with_environment _ | Call_value _
  | Operation _ | Integer_operation _ | Convert _ | Read_ref _ | Write_ref _ | Freeze _
  | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Fault _ ->
      []
  (* What runs inside these is in their nested blocks, whose bindings the
     walk visits on their own; opening a region allocates nothing. *)
  | Match _ | Decide _ | Region_block _ -> []

(* The operations with an effect of [func], in the order of its bindings, each
   before the ones nested in it. *)
let walk layout (func : Core_ir.func) =
  let owns ({ computation; span; defined = _ } : Core_ir.binding) =
    List.map
      (fun ({ kind; built } : effect_) : own -> { kind; built; span })
      (own_effects layout computation)
  in
  { func = func.name; owns = List.concat_map owns (Core_tree.bindings func.body) }

(* The facts of the program and the edges between them. *)
let graph walks values =
  let functions =
    Func_map.of_seq (Seq.mapi (fun number (walked : walked) -> (walked.func, number)) (List.to_seq walks))
  in
  let func name =
    match Func_map.find_opt name functions with
    | Some number -> number
    | None -> Internal_error.unlocated "effect summaries met a function the program does not declare"
  in
  let count = Func_map.cardinal functions and every_value = Function_values.values values in
  let numbered = function
    | Alone name -> func name
    | Closed name -> count + func name
    | Given name -> (2 * count) + func name
    | Held value -> (3 * count) + Function_values.number value
  in
  let facts = (3 * count) + List.length every_value in
  let edges = Array.make facts [] in
  let edge from into calls reason =
    let from = numbered from in
    edges.(from) <- { follows = numbered into; calls; reason } :: edges.(from)
  in
  let of_function { func; owns = _ } =
    edge (Alone func) (Closed func) 0 (As (Alone func));
    edge (Alone func) (Given func) 0 (As (Alone func));
    let through whole parameter =
      Option.iter
        (fun calls ->
          edge (Held parameter) whole calls
            (Enters_given { called = parameter; origin = parameter }))
        (Function_values.called values parameter)
    in
    let { own; captured } : Function_values.parameters = Function_values.parameters values func in
    List.iter (through (Closed func)) captured;
    List.iter (through (Given func)) (own @ captured)
  and of_value value =
    let called_in =
      match (Function_values.defined_in value, Function_values.called values value) with
      | Some func, Some calls -> Some (func, calls)
      | None, _ | _, None -> None
    in
    let into_caller from calls reason =
      Option.iter
        (fun (func, to_call) -> edge from (Alone func) (to_call + calls) reason)
        called_in
    in
    let of_source (source : Function_values.source) =
      match source with
      | Code code ->
          edge (Closed code) (Held value) 1 (Holds code);
          into_caller (Alone code) 1 (Enters { value; code })
      | Anything_of origin ->
          edge (Held origin) (Held value) 0 (As (Held origin));
          into_caller (Held origin) 0 (Enters_given { called = value; origin })
      (* A value the function got as a parameter is its caller's to answer
         for, and any other is a value of its own that has its own sources. *)
      | Value from -> edge (Held from) (Held value) 0 (As (Held from))
    in
    List.iter of_source (Function_values.sources value)
  in
  List.iter
    (fun (caller, call) -> edge (Alone call.callee) (Alone caller) 1 (Calls call))
    (Function_values.named_calls values);
  List.iter of_function walks;
  List.iter of_value every_value;
  { numbered; facts; edges = Array.map List.rev edges }

let has kind (own : own) =
  match (kind, own.kind) with
  | Heap_allocation, Heap_allocation
  | Region_allocation, Region_allocation
  | Waiting, Waiting ->
      true
  | (Heap_allocation | Region_allocation | Waiting), _ -> false

(* The facts that hold for [kind], and the derivations taken. *)
let settled walks graph kind =
  let runs (walked : walked) : reason Shortest_derivation.derived option =
    Option.map
      (fun own : reason Shortest_derivation.derived ->
        { fact = graph.numbered (Alone walked.func); cost = 0; reason = Runs own })
      (List.find_opt (has kind) walked.owns)
  in
  let consequences ~settled:_ fact cost =
    List.map
      (fun { follows; calls; reason } : reason Shortest_derivation.derived ->
        { fact = follows; cost = cost + calls; reason })
      graph.edges.(fact)
  in
  Shortest_derivation.settle ~facts:graph.facts ~given:(List.filter_map runs walks) ~consequences

let walks layout checked = List.map (walk layout) (Core_check.program checked).functions

let summarized layout walks values =
  let graph = graph walks values in
  let heap, heap_steps = settled walks graph Heap_allocation in
  let region, region_steps = settled walks graph Region_allocation in
  let waiting, waiting_steps = settled walks graph Waiting in
  { layout; graph; values; heap; region; waiting;
    steps = Function_values.steps values + heap_steps + region_steps + waiting_steps }

let program layout checked = summarized layout (walks layout checked) (Function_values.read checked)
let steps (t : t) = t.steps

let reasons (t : t) kind =
  match kind with
  | Heap_allocation -> t.heap
  | Region_allocation -> t.region
  | Waiting -> t.waiting

let constructor_name (t : t) span (constructor : Core_ir.constructor) =
  let declared (declaration : Core_ir.datatype_declaration) =
    Core_type.same_datatype declaration.declared constructor.datatype
  in
  let declaration = List.find_opt declared (Layout.declarations t.layout) in
  match
    Option.bind declaration (fun (declaration : Core_ir.datatype_declaration) ->
        List.nth_opt declaration.constructors constructor.index)
  with
  | Some constructor -> constructor.constructor_name
  | None -> Internal_error.at span "effect summaries met a constructor its layout does not declare"

let description t span built =
  match built with
  | Closure code -> "a closure of " ^ Core_name.func_name code
  | Constructed constructor -> "the constructor " ^ constructor_name t span constructor
  | Ref_cell -> "a ref"
  | Array_object -> "an array"
  | Bit_string_object -> "a bytes or bits value"
  | Message -> "a received message"
  | Receive -> "a receive"
  | Sleep -> "a sleep"
  | Scope operation -> "the scoped call " ^ Device_kind.spelled operation

(* A receive builds nothing itself and shares the text of its message. *)
let placed_by = function
  | Closure _ | Constructed _ | Ref_cell -> At
  | Array_object | Bit_string_object | Message | Receive | Sleep | Scope _ -> In_function

let most_calls = 24

let witness t func kind =
  let reasons = reasons t kind in
  let reason fact =
    match reasons.(t.graph.numbered fact) with
    | Some { reason; cost = _ } -> reason
    | None -> Internal_error.unlocated "effect summaries met a call chain that ends nowhere"
  in
  let no_function () =
    Internal_error.unlocated "effect summaries met a value where a function calls"
  in
  (* The code whose effect the fact about a value is. *)
  let rec held fact =
    match reason fact with
    | Holds code -> code
    | As fact -> held fact
    | Runs _ | Calls _ | Enters _ | Enters_given _ ->
        Internal_error.unlocated "effect summaries met a function where a value is held"
  in
  (* Every reason names a fact settled before the one it is for, so both walks
     end; the calls of a chain are made one by one, as its length can double
     with each function. *)
  let rec last fact =
    match reason fact with
    | Runs own -> (func_of fact, own)
    | Calls { callee; span = _ } | Enters { value = _; code = callee } -> last (Alone callee)
    | As fact -> last fact
    | Enters_given { called = _; origin } -> last (Closed (held (Held origin)))
    | Holds _ -> no_function ()
  and chain fact () =
    match reason fact with
    | Runs _ -> Seq.Nil
    | Calls call -> Seq.Cons (call, chain (Alone call.callee))
    | As fact -> chain fact ()
    | Enters { value; code } -> into value code (Alone code)
    | Enters_given { called; origin } ->
        let code = held (Held origin) in
        into called code (Closed code)
    | Holds _ -> no_function ()
  and into value callee fact =
    let enters () =
      Seq.Cons ({ callee; span = Function_values.entered_at t.values value }, chain fact)
    in
    Seq.append (Function_values.route t.values value) enters ()
  and func_of = function
    | Alone func | Closed func | Given func -> func
    | Held _ -> no_function ()
  in
  match reasons.(t.graph.numbered (Given func)) with
  | None -> None
  | Some { reason = _; cost } ->
      let runs_in, own = last (Given func) in
      Some
        { calls = List.of_seq (Seq.take most_calls (chain (Given func)));
          then_in = (if cost > most_calls then Some runs_in else None);
          operation = description t own.span own.built;
          placed_by = placed_by own.built;
          span = own.span }

(* The effects [annotation] forbids. *)
let forbidden (annotation : Annotation.t) =
  match annotation with
  | Noheap -> [ Heap_allocation ]
  | Noalloc -> [ Heap_allocation; Region_allocation ]
  | Nosuspend -> [ Waiting ]

(* The operations that may call each closure code back, each operation once,
   in the order of the program. *)
let called_back values =
  let lent = Function_values.lent_to values in
  let add operations operation =
    let given = List.filter_map (fun (to_, value) -> if to_ = operation then Some value else None) lent in
    List.fold_left
      (fun operations code ->
        let others = Option.value (Func_map.find_opt code operations) ~default:[] in
        Func_map.add code (others @ [ operation ]) operations)
      operations
      (Function_values.held values given)
  in
  let once operations (operation, _) =
    if List.mem operation operations then operations else operation :: operations
  in
  List.fold_left add Func_map.empty (List.rev (List.fold_left once [] lent))

(* What forbids [func] the effect [kind], where something does.  Each kind a
   function has is reported once, at the first of its annotations that forbids
   it, so repeated annotations add no diagnostic. *)
let rule_on operations (func : Core_ir.func) kind =
  let forbids (annotation : Core_ir.effect_annotation) =
    List.mem kind (forbidden annotation.annotation)
  in
  match (List.find_opt forbids func.annotations, kind) with
  | Some annotation, _ -> Some (Annotated annotation)
  | None, Waiting ->
      Option.map (fun operations -> Callback_of operations) (Func_map.find_opt func.name operations)
  | None, (Heap_allocation | Region_allocation) -> None

(* The annotations are read from the functions that carry them, so no
   instance of an annotated function goes unchecked; with none, and with no
   scoped call, no summary is needed. *)
let check layout checked =
  let functions = (Core_check.program checked).functions in
  let annotated (func : Core_ir.func) = func.annotations <> [] in
  let walks = walks layout checked in
  let scope (own : own) =
    match own.built with
    | Scope _ -> true
    | Closure _ | Constructed _ | Ref_cell | Array_object | Bit_string_object | Message | Receive
    | Sleep ->
        false
  in
  let lends (walked : walked) = List.exists scope walked.owns in
  if not (List.exists annotated functions || List.exists lends walks) then []
  else
    let values = Function_values.read checked in
    let t = summarized layout walks values in
    let rule_on = rule_on (called_back values) in
    let violation (func : Core_ir.func) kind =
      match (rule_on func kind, witness t func.name kind) with
      | Some rule, Some witness -> Some { func = func.name; rule; kind; witness }
      | None, _ | _, None -> None
    in
    List.concat_map
      (fun func ->
        List.filter_map (violation func) [ Heap_allocation; Region_allocation; Waiting ])
      functions

let place { func; rule; _ } =
  match rule with
  | Annotated annotation -> annotation.span
  | Callback_of _ -> Core_name.func_span func

let kind_text kind =
  match kind with
  | Heap_allocation -> "allocates on the heap"
  | Region_allocation -> "allocates in a region"
  | Waiting -> "waits"

(* What to write in place of an allocation that the annotation forbids.
   Only [@noheap] leaves another place to allocate in. *)
let instead (annotation : Annotation.t) placed_by =
  match (annotation, placed_by) with
  | Noheap, At -> "; allocate it in a region, as in `(x :: xs) at r`, or leave @noheap off the function"
  | Noheap, In_function ->
      "; allocate it in a region, with a function whose name ends in `In`, or leave @noheap off the \
       function"
  | Noalloc, (At | In_function) ->
      "; a region does not help, as @noalloc forbids allocation there too: allocate nothing in the \
       function, or leave @noalloc off it"
  | Nosuspend, (At | In_function) -> ""

let describe { func; rule; kind; witness } =
  let name = Core_name.func_name func in
  let path =
    (name :: List.map (fun (call : call) -> Core_name.func_name call.callee) witness.calls)
    @ Option.fold witness.then_in ~none:[] ~some:(fun func -> [ "..."; Core_name.func_name func ])
  in
  let held, instead =
    match rule with
    | Annotated { annotation; _ } ->
        ( Printf.sprintf "%s is annotated %s" name (Annotation.spelling annotation),
          instead annotation witness.placed_by )
    | Callback_of operations ->
        ( Printf.sprintf "%s may be the callback of %s, which must not wait" name
            (String.concat " or " (List.map Device_kind.spelled operations)),
          "; the driver lends its memory until the callback returns, so receive or sleep before \
           the operation or after it" )
  in
  Printf.sprintf "%s, but %s -> %s %s at %s%s" held (String.concat " -> " path) witness.operation
    (kind_text kind)
    (Span.describe witness.span)
    instead
