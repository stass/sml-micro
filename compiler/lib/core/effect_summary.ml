(* Effect_summary: the effects each function of the core program the
   locality rules accepted may have, and the effect annotations checked
   against them (see the interface).

   Each function is walked once, its nested blocks included, for its
   operations that have an effect and for the calls it may make.  The
   calls make a graph with a node per function and a node per function
   value type: a call naming a function is an edge to that function, a
   call through a function value an edge to the node of the value's type,
   and that node has an edge to every closure code of the type.  So the
   graph holds one edge per call and one per closure code, however many
   calls go through values of a type with many codes.

   Then, for each effect, one breadth-first walk over the edges backwards,
   from every function that runs such an operation itself, reaches
   exactly the functions that have the effect, each first through one of
   its shortest chains of calls.  A type's node is passed through, not
   stopped at: reaching a closure code reaches the calls through values of
   its type at once, as calls of that code, so a chain counts calls and
   names functions alone.  The walk records, for each function it
   reaches, the call it was reached through; a witness follows those
   records from a function down to the operation, and an annotation is
   broken where its function has an effect the annotation forbids.

   Entry points: [program], [witness], [check], [describe]. *)

type kind = Heap_allocation | Region_allocation | Waiting

type call = { callee : Core_name.func; span : Span.t }

type placed_by = At | In_function

type witness = {
  calls : call list;
  operation : string;
  placed_by : placed_by;
  span : Span.t;
}

type violation = {
  func : Core_name.func;
  annotation : Core_ir.effect_annotation;
  kind : kind;
  witness : witness;
}

module Func_order = struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end

module Func_map = Map.Make (Func_order)

module Type_table = Hashtbl.Make (struct
  type t = Core_type.leaf

  let equal = Core_type.equal
  let hash = Core_type.hash
end)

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

(* What a call enters: the function it names, or the node of the type of
   the function value it goes through. *)
type target = Named of Core_name.func | Value_of of Core_type.leaf

type effect_ = { kind : kind; built : built }

(* What one operation does, as the summary sees it: has effects of its own,
   enters [target] (a call), or neither. *)
type step = Has of effect_ list | Enters of target

let plain = Has []

(* An operation of a function's own with an effect, at [span]. *)
type own = { kind : kind; built : built; span : Span.t }

(* A call a function makes, of [target], at [span]. *)
type outgoing = { target : target; span : Span.t }

(* What the walk of one function finds, each in the order it runs. *)
type walked = { func : Core_name.func; owns : own list; calls : outgoing list }

(* Why the backward walk reached a function: it runs [own] itself, or it
   makes [call] of a function reached before it. *)
type source = Runs of own | Calls of call

(* A call made in [caller] at [span], the [program_order]th of the
   program's calls, counted in the order of its functions and, in each, of
   its calls. *)
type site = { caller : Core_name.func; span : Span.t; program_order : int }

(* The call graph backwards: [named] the calls naming each function,
   [through] the calls through a value of each function type, and
   [code_type] the type of each closure code, whose node has an edge to
   it.  [edges] counts the sites stored and the codes. *)
type graph = {
  named : site list Func_map.t;
  through : site list Type_table.t;
  code_type : Core_type.leaf Func_map.t;
  edges : int;
}

type t = {
  layout : Layout.t;
  heap : source Func_map.t;
  region : source Func_map.t;
  waiting : source Func_map.t;
  edges : int;
  visits : int;  (** the sites the backward walks took *)
}

let placed (placement : Core_ir.placement) =
  match placement with Heap -> Heap_allocation | In _ -> Region_allocation

let array_placed (placement : Core_ir.array_placement) =
  match placement with Placed placement -> placed placement | Checked _ -> Region_allocation

(* A constructor builds an object only where its value is one built from
   its payload; any other lies in the value's slots or is the image's
   singleton. *)
let constructed layout (constructor : Core_ir.constructor) placement =
  match Layout.placement layout constructor.datatype constructor.index with
  | Object_built -> Has [ { kind = placed placement; built = Constructed constructor } ]
  | In_slots | Image_singleton -> plain

(* The type of the function value [callee] a call goes through. *)
let value_type span (callee : Core_ir.operand) =
  match callee with
  | Var var -> Core_name.var_type var
  | Constant (Object { object_id = _; object_type }) -> object_type
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
      Internal_error.at span "effect summaries met a call through a constant that is no closure"

(* A receive whose message is an allocation of [kind].  A message of no object takes
   no room, wherever it is placed. *)
let received kind (message : Core_ir.message) =
  let made = if message.words = 0 then [] else [ { kind; built = Message } ] in
  Has (made @ [ { kind = Waiting; built = Receive } ])

let computation_step layout span (computation : Core_ir.computation) =
  match computation with
  | Fn { code; placement; captures = _ } ->
      Has [ { kind = placed placement; built = Closure code } ]
  | Construct { constructor; placement; payload = _ } -> constructed layout constructor placement
  | New_ref { placement; contents = _ } -> Has [ { kind = placed placement; built = Ref_cell } ]
  | New_array { placement; length = _; initial = _ } ->
      Has [ { kind = array_placed placement; built = Array_object } ]
  | New_zeroed_array { placement; length = _; element = _ } ->
      Has [ { kind = placed placement; built = Array_object } ]
  | Build { place = Made { placement; string = _ }; length = _; fields = _ } ->
      Has [ { kind = placed placement; built = Bit_string_object } ]
  | Build_step (Reserve { placement; length = _ }) ->
      Has [ { kind = placed placement; built = Bit_string_object } ]
  | Build { place = Appended_to _; length = _; fields = _ }
  | Build_step (Copy _ | Put _ | Seal _) ->
      plain
  | Message_step (Receive { placement; message; origin = _ }) ->
      received (placed placement) message
  | Message_step (Receive_by { deadline = _; closes = _; message; origin = _; given = _ }) ->
      received Heap_allocation message
  | Message_step (Sleep _) -> Has [ { kind = Waiting; built = Sleep } ]
  | Message_step
      ( Send _ | Instant_after _ | Timer _ | Device_call _ | Watch _ | Cancel _ | Expect | Reply _ | Own_address
      | Service_address _ ) ->
      plain
  | Call { callee; _ } | Call_with_environment { callee; _ } -> Enters (Named callee)
  | Call_value { callee; _ } -> Enters (Value_of (value_type span callee))
  | Operation _ | Integer_operation _ | Convert _ | Read_ref _ | Write_ref _ | Freeze _
  | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Fault _ ->
      plain
  (* What runs inside these is in their nested blocks, whose bindings the
     walk visits on their own; opening a region allocates nothing. *)
  | Match _ | Decide _ | Region_block _ -> plain

(* The operations with an effect and the calls of [func], in the order of
   its bindings, each before the ones nested in it. *)
let walk layout (func : Core_ir.func) =
  let owns = ref [] and calls = ref [] in
  let record (binding : Core_ir.binding) =
    let span = binding.span in
    match computation_step layout span binding.computation with
    | Has effects ->
        List.iter (fun ({ kind; built } : effect_) -> owns := { kind; built; span } :: !owns) effects
    | Enters target -> calls := { target; span } :: !calls
  in
  List.iter record (Core_tree.bindings func.body);
  { func = func.name; owns = List.rev !owns; calls = List.rev !calls }

(* The type of the closures of each closure code of the program. *)
let code_types checked =
  let add types (func : Core_ir.func) =
    match Core_check.role checked func.name with
    | Direct -> types
    | Closure -> Func_map.add func.name (Core_check.closure_type checked func) types
  in
  List.fold_left add Func_map.empty (Core_check.program checked).functions

(* The graph of [walks]' calls, each list of sites in the order of the
   program's calls. *)
let graph checked walks =
  let named = ref Func_map.empty and through = Type_table.create 64 and order = ref 0 in
  let add_call caller (outgoing : outgoing) =
    let site = { caller; span = outgoing.span; program_order = !order } in
    incr order;
    match outgoing.target with
    | Named callee ->
        named :=
          Func_map.update callee
            (fun sites -> Some (site :: Option.value sites ~default:[]))
            !named
    | Value_of value ->
        let sites = Option.value (Type_table.find_opt through value) ~default:[] in
        Type_table.replace through value (site :: sites)
  in
  List.iter (fun (walked : walked) -> List.iter (add_call walked.func) walked.calls) walks;
  Type_table.filter_map_inplace (fun _ sites -> Some (List.rev sites)) through;
  let named = Func_map.map List.rev !named and code_type = code_types checked in
  let stored sites count = count + List.length sites in
  let edges =
    Func_map.fold (fun _ sites count -> stored sites count) named
      (Type_table.fold (fun _ sites count -> stored sites count) through
         (Func_map.cardinal code_type))
  in
  { named; through; code_type; edges }

(* Two lists of sites, each in program order, as one in program order;
   tail-recursive, since a closure code can have as many callers as the
   program has calls. *)
let merge_in_order named through =
  let rec merge merged (named : site list) (through : site list) =
    match (named, through) with
    | [], rest | rest, [] -> List.rev_append merged rest
    | n :: named', t :: through' ->
        if n.program_order < t.program_order then merge (n :: merged) named' through
        else merge (t :: merged) named through'
  in
  merge [] named through

let has kind (own : own) =
  match (kind, own.kind) with
  | Heap_allocation, Heap_allocation
  | Region_allocation, Region_allocation
  | Waiting, Waiting ->
      true
  | (Heap_allocation | Region_allocation | Waiting), _ -> false

(* The functions that have [kind], each with why: breadth first from the
   functions that run an operation with it themselves, backwards over the
   calls, so each is reached first through a shortest chain.  Among the
   calls of one callee, the walk takes them in the order of the program's
   calls, whether they name it or go through a value.  Also the number of
   sites the walk took.

   The first closure code of a type the walk reaches takes the calls
   through values of that type out of [unentered], the walk's own copy of
   them: those calls reach their callers then, so a later code of the type
   has nothing more to take, and each call is taken once. *)
let reach walks graph kind =
  let sources = ref Func_map.empty and queue = Queue.create () and visits = ref 0 in
  let unentered = Type_table.copy graph.through in
  let take_through value =
    let sites = Option.value (Type_table.find_opt unentered value) ~default:[] in
    Type_table.remove unentered value;
    sites
  in
  let sites_entering callee =
    let named = Option.value (Func_map.find_opt callee graph.named) ~default:[] in
    match Func_map.find_opt callee graph.code_type with
    | Some value -> merge_in_order named (take_through value)
    | None -> named
  in
  let seed walked =
    match List.find_opt (has kind) walked.owns with
    | None -> ()
    | Some own ->
        sources := Func_map.add walked.func (Runs own) !sources;
        Queue.add walked.func queue
  in
  let reach_caller callee (site : site) =
    if not (Func_map.mem site.caller !sources) then (
      sources := Func_map.add site.caller (Calls { callee; span = site.span }) !sources;
      Queue.add site.caller queue)
  in
  List.iter seed walks;
  while not (Queue.is_empty queue) do
    let callee = Queue.pop queue in
    let sites = sites_entering callee in
    visits := !visits + List.length sites;
    List.iter (reach_caller callee) sites
  done;
  (!sources, !visits)

let program layout checked =
  let walks = List.map (walk layout) (Core_check.program checked).functions in
  let graph = graph checked walks in
  let heap, heap_visits = reach walks graph Heap_allocation in
  let region, region_visits = reach walks graph Region_allocation in
  let waiting, waiting_visits = reach walks graph Waiting in
  {
    layout;
    heap;
    region;
    waiting;
    edges = graph.edges;
    visits = heap_visits + region_visits + waiting_visits;
  }

let edges (t : t) = t.edges
let visits (t : t) = t.visits

let sources (t : t) kind =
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

(* A receive builds nothing itself and shares the text of its message. *)
let placed_by = function
  | Closure _ | Constructed _ | Ref_cell -> At
  | Array_object | Bit_string_object | Message | Receive | Sleep -> In_function

let witness t func kind =
  let sources = sources t kind in
  (* Each call leads to a function the walk reached before the caller, so
     the chain ends at a function that runs the operation itself. *)
  let rec follow calls func =
    match Func_map.find_opt func sources with
    | None -> Internal_error.unlocated "effect summaries met a call chain that ends nowhere"
    | Some (Runs own) ->
        {
          calls = List.rev calls;
          operation = description t own.span own.built;
          placed_by = placed_by own.built;
          span = own.span;
        }
    | Some (Calls call) -> follow (call :: calls) call.callee
  in
  if Func_map.mem func sources then Some (follow [] func) else None

(* The effects [annotation] forbids. *)
let forbidden (annotation : Annotation.t) =
  match annotation with
  | Noheap -> [ Heap_allocation ]
  | Noalloc -> [ Heap_allocation; Region_allocation ]
  | Nosuspend -> [ Waiting ]

(* The annotations are read from the functions that carry them, so no
   instance of an annotated function goes unchecked; with none, no
   summary is needed.  Each kind a function has is reported once, at the
   first of its annotations that forbids it, so repeated annotations
   add no diagnostic: at most one per function and kind. *)
let check layout checked =
  let functions = (Core_check.program checked).functions in
  let annotated (func : Core_ir.func) = func.annotations <> [] in
  if not (List.exists annotated functions) then []
  else
    let t = program layout checked in
    let violation (func : Core_ir.func) kind =
      let forbids (annotation : Core_ir.effect_annotation) =
        List.mem kind (forbidden annotation.annotation)
      in
      match List.find_opt forbids func.annotations with
      | None -> None
      | Some annotation ->
          Option.map
            (fun witness -> { func = func.name; annotation; kind; witness })
            (witness t func.name kind)
    in
    List.concat_map
      (fun func ->
        List.filter_map (violation func) [ Heap_allocation; Region_allocation; Waiting ])
      functions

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

let describe { func; annotation; kind; witness } =
  let name = Core_name.func_name func in
  let path = name :: List.map (fun (call : call) -> Core_name.func_name call.callee) witness.calls in
  Printf.sprintf "%s is annotated %s, but %s -> %s %s at %s%s" name
    (Annotation.spelling annotation.annotation)
    (String.concat " -> " path) witness.operation (kind_text kind)
    (Span.describe witness.span)
    (instead annotation.annotation witness.placed_by)
