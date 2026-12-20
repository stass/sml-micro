(* Effect_summary: the effects each function of the core program SSA
   construction takes may have, and the effect annotations checked against
   them (see the interface).

   Each function is walked once, its nested blocks included, for its
   operations that have an effect
   and for the calls it may make, a call through a function value standing
   for a call of every closure code of the value's type.  Then, for each
   effect, one breadth-first walk over the calls backwards, from every
   function that runs such an operation itself, reaches exactly the
   functions that have the effect, each first through one of its shortest
   chains of calls.  The walk records, for each function it reaches, the
   call it was reached through; a witness follows those records from a
   function down to the operation, and an annotation is broken where its
   function has an effect the annotation forbids.

   Entry points: [program], [witness], [check], [describe]. *)

type kind = Heap_allocation | Region_allocation

type call = { callee : Core_name.func; span : Span.t }

type witness = { calls : call list; operation : string; span : Span.t }

type obligation = {
  func : Core_name.func;
  annotation : Annotation.t;
  span : Span.t;
}

type violation = { obligation : obligation; kind : kind; witness : witness }

module Func_order = struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end

module Func_map = Map.Make (Func_order)
module Func_set = Set.Make (Func_order)

module Type_table = Hashtbl.Make (struct
  type t = Core_type.leaf

  let equal = Core_type.equal
  let hash = Core_type.hash
end)

(* The object an allocation builds, named only when a witness shows it. *)
type built =
  | Closure of Core_name.func
  | Constructed of Core_ir.constructor
  | Ref_cell
  | Array_object

(* What one operation does, as the summary sees it: builds [built] with
   [kind], may enter [Enters] (a call), or neither. *)
type step =
  | Allocates of { kind : kind; built : built }
  | Enters of Core_name.func list
  | Plain

(* An operation of a function's own with an effect, at [span]. *)
type own = { kind : kind; built : built; span : Span.t }

(* What the walk of one function finds, each in the order it runs. *)
type walked = { func : Core_name.func; owns : own list; calls : call list }

(* Why the backward walk reached a function: it runs [own] itself, or it
   makes [call] of a function reached before it. *)
type source = Runs of own | Calls of call

(* A call of the function whose callers these are, made in [caller]. *)
type site = { caller : Core_name.func; span : Span.t }

type t = {
  layout : Layout.t;
  functions : Func_set.t;  (** every function of the program *)
  heap : source Func_map.t;
  region : source Func_map.t;
}

(* The walk's context: the layout, and the closure codes of each function
   value type, in the order of the program's functions. *)
type context = { layout : Layout.t; codes : Core_name.func list Type_table.t }

let placed (placement : Core_ir.placement) =
  match placement with Heap -> Heap_allocation | In _ -> Region_allocation

let array_placed (placement : Core_ir.array_placement) =
  match placement with Placed placement -> placed placement | Checked _ -> Region_allocation

(* A constructor builds an object only where its value is one built from
   its payload; any other lies in the value's slots or is the image's
   singleton. *)
let constructed (cx : context) (constructor : Core_ir.constructor) placement =
  match Layout.placement cx.layout constructor.datatype constructor.index with
  | Object_built -> Allocates { kind = placed placement; built = Constructed constructor }
  | In_slots | Image_singleton -> Plain

(* The type of the function value [callee] a call goes through. *)
let value_type span (callee : Core_ir.operand) =
  match callee with
  | Var var -> Core_name.var_type var
  | Constant (Object { object_id = _; object_type }) -> object_type
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
      Internal_error.at span "effect summaries met a call through a constant that is no closure"

let entered cx span callee =
  match Type_table.find_opt cx.codes (value_type span callee) with
  | Some codes -> codes
  | None -> []

let computation_step cx span (computation : Core_ir.computation) =
  match computation with
  | Fn { code; placement; captures = _ } ->
      Allocates { kind = placed placement; built = Closure code }
  | Construct { constructor; placement; payload = _ } -> constructed cx constructor placement
  | New_ref { placement; contents = _ } -> Allocates { kind = placed placement; built = Ref_cell }
  | New_array { placement; length = _; initial = _ } ->
      Allocates { kind = array_placed placement; built = Array_object }
  | New_zeroed_array { placement; length = _; element = _ } ->
      Allocates { kind = placed placement; built = Array_object }
  | Call { callee; _ } | Call_with_environment { callee; _ } -> Enters [ callee ]
  | Call_value { callee; _ } -> Enters (entered cx span callee)
  | Operation _ | Integer_operation _ | Convert _ | Read_ref _ | Write_ref _ | Freeze _
  | Read_element _ | Write_element _ | Length _ | Fault _ ->
      Plain
  (* What runs inside these is in their nested blocks, whose bindings the
     walk visits on their own; opening a region allocates nothing. *)
  | Match _ | Decide _ | Region_block _ -> Plain

(* The operations with an effect and the calls of [func], in the order of
   its bindings, each before the ones nested in it. *)
let walk cx (func : Core_ir.func) =
  let owns = ref [] and calls = ref [] in
  let record (binding : Core_ir.binding) =
    let span = binding.span in
    match computation_step cx span binding.computation with
    | Plain -> ()
    | Allocates { kind; built } -> owns := { kind; built; span } :: !owns
    | Enters callees ->
        calls := List.rev_append (List.map (fun callee -> { callee; span }) callees) !calls
  in
  List.iter record (Core_tree.bindings func.body);
  { func = func.name; owns = List.rev !owns; calls = List.rev !calls }

(* The closure codes of the program by the type of their closures, each
   list in the order of the program's functions. *)
let closure_codes decided =
  let codes = Type_table.create 64 in
  let add (func : Core_ir.func) =
    match Core_check.role decided func.name with
    | Direct -> ()
    | Closure ->
        let value = Core_check.closure_type decided func in
        let known = Option.value (Type_table.find_opt codes value) ~default:[] in
        Type_table.replace codes value (func.name :: known)
  in
  List.iter add (List.rev (Core_check.program decided).functions);
  codes

(* For each function, the calls of it, in the order of the program's
   functions and, in each, of its calls. *)
let callers walks =
  let add_call caller callers (call : call) =
    Func_map.update call.callee
      (fun sites -> Some ({ caller; span = call.span } :: Option.value sites ~default:[]))
      callers
  in
  let add_function callers (walked : walked) =
    List.fold_left (add_call walked.func) callers walked.calls
  in
  Func_map.map List.rev (List.fold_left add_function Func_map.empty walks)

let has kind (own : own) =
  match (kind, own.kind) with
  | Heap_allocation, Heap_allocation | Region_allocation, Region_allocation -> true
  | Heap_allocation, Region_allocation | Region_allocation, Heap_allocation -> false

(* The functions that have [kind], each with why: breadth first from the
   functions that run an operation with it themselves, backwards over the
   calls, so each is reached first through a shortest chain. *)
let reach walks callers kind =
  let sources = ref Func_map.empty and queue = Queue.create () in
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
    let sites = Option.value (Func_map.find_opt callee callers) ~default:[] in
    List.iter (reach_caller callee) sites
  done;
  !sources

let program layout decided =
  let program = Core_check.program decided in
  let cx = { layout; codes = closure_codes decided } in
  let walks = List.map (walk cx) program.functions in
  let callers = callers walks in
  {
    layout;
    functions = Func_set.of_list (List.map (fun (walked : walked) -> walked.func) walks);
    heap = reach walks callers Heap_allocation;
    region = reach walks callers Region_allocation;
  }

let sources (t : t) kind =
  match kind with Heap_allocation -> t.heap | Region_allocation -> t.region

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

let witness t func kind =
  let sources = sources t kind in
  (* Each call leads to a function the walk reached before the caller, so
     the chain ends at a function that runs the operation itself. *)
  let rec follow calls func =
    match Func_map.find_opt func sources with
    | None -> Internal_error.unlocated "effect summaries met a call chain that ends nowhere"
    | Some (Runs own) ->
        { calls = List.rev calls; operation = description t own.span own.built; span = own.span }
    | Some (Calls call) -> follow (call :: calls) call.callee
  in
  if Func_map.mem func sources then Some (follow [] func) else None

(* The effects [annotation] forbids.  [@nosuspend] forbids waiting, and no
   computation of the core IR waits. *)
let forbidden (annotation : Annotation.t) =
  match annotation with
  | Noheap -> [ Heap_allocation ]
  | Noalloc -> [ Heap_allocation; Region_allocation ]
  | Nosuspend -> []

(* An obligation on a function the program does not hold would pass
   unchecked, so it stops the compiler. *)
let check t obligations =
  let broken obligation kind =
    Option.map (fun witness -> { obligation; kind; witness }) (witness t obligation.func kind)
  in
  let violations (obligation : obligation) =
    if not (Func_set.mem obligation.func t.functions) then
      Internal_error.at obligation.span
        ("effect summaries met an annotation on " ^ Core_name.func_text obligation.func
       ^ ", which the program does not hold")
    else List.filter_map (broken obligation) (forbidden obligation.annotation)
  in
  List.concat_map violations obligations

let kind_text kind =
  match kind with
  | Heap_allocation -> "allocates on the heap"
  | Region_allocation -> "allocates in a region"

let describe { obligation; kind; witness } =
  let name = Core_name.func_name obligation.func in
  let path = name :: List.map (fun (call : call) -> Core_name.func_name call.callee) witness.calls in
  Printf.sprintf "%s is annotated %s, but %s -> %s %s at %s" name
    (Annotation.spelling obligation.annotation)
    (String.concat " -> " path) witness.operation (kind_text kind)
    (Span.describe witness.span)
