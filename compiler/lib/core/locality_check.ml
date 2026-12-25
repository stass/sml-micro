(* Locality_check: the locality rules on the rows of the core program.

   Data flow.  [index] reads the rows once into tables keyed by symbol.
   [fixpoint] computes the summaries: it evaluates one function at a time
   from a worklist, each evaluation computing the provenance of the
   function's values on demand from the summaries known so far and
   deriving the function's summary from it; a summary that grew sends the
   functions that read it back to the worklist.  [violations] then reads
   the last provenance of each function and the final summaries, and
   [never_left] the shape of the program alone: where its calls stand and
   which functions they reach.  [verdict] runs all of it on the rows of one
   core program and wraps that program as the token of its acceptance.

   Why the fixpoint is least and ends.  Every summary starts empty.  The
   provenance of a value grows with the summaries of the functions it
   calls, and a summary grows with the provenance of its function's
   values: nothing derived is ever read negatively, only rows are.  So an
   evaluation never shrinks a summary, a summary can grow only as often
   as it has elements, and the worklist empties at the least fixpoint.

   Within one function the provenance of a value depends on its
   definition's operands only, and the rows' integrity makes that a chain
   with no cycle, so a memo visits each value once per evaluation. *)

module S = Set.Make (String)

type finding =
  | Local_in_heap_object of { whole : string; part : string; origin : string }
  | Heap_closure_captures_local of { closure : string; value : string; origin : string }
  | Closure_retains_local_capture of {
      closure : string;
      value : string;
      code : string;
      origin : string;
    }
  | Local_argument_retained of { call : string; index : int; value : string; origin : string }
  | Local_in_mutable_field of { store : string; target : string; value : string; origin : string }
  | Block_result_borrows_block of { block : string; value : string }
  | Fn_use_retains_local_param of { code : string; type_ : string; index : int }
  | Fn_use_result_borrows of { code : string; type_ : string; result : int }
  | Region_never_left of { call : string; fn : string; block : string; callee : string }

let label = function
  | Local_in_heap_object _ -> "local_in_heap_object"
  | Heap_closure_captures_local _ -> "heap_closure_captures_local"
  | Closure_retains_local_capture _ -> "closure_retains_local_capture"
  | Local_argument_retained _ -> "local_argument_retained"
  | Local_in_mutable_field _ -> "local_in_mutable_field"
  | Block_result_borrows_block _ -> "block_result_borrows_block"
  | Fn_use_retains_local_param _ -> "fn_use_retains_local_param"
  | Fn_use_result_borrows _ -> "fn_use_result_borrows"
  | Region_never_left _ -> "region_never_left"

let labels =
  [
    "local_in_heap_object";
    "heap_closure_captures_local";
    "closure_retains_local_capture";
    "local_argument_retained";
    "local_in_mutable_field";
    "block_result_borrows_block";
    "fn_use_retains_local_param";
    "fn_use_result_borrows";
    "region_never_left";
  ]

(* The variables of the specification's constraint, in its order. *)
let bindings finding =
  let s name = ":" ^ name in
  match finding with
  | Local_in_heap_object { whole; part; origin } ->
      [ ("w", s whole); ("p", s part); ("o", s origin) ]
  | Heap_closure_captures_local { closure; value; origin } ->
      [ ("c", s closure); ("v", s value); ("o", s origin) ]
  | Closure_retains_local_capture { closure; value; code; origin } ->
      [ ("c", s closure); ("v", s value); ("g", s code); ("o", s origin) ]
  | Local_argument_retained { call; index; value; origin } ->
      [ ("c", s call); ("i", string_of_int index); ("a", s value); ("o", s origin) ]
  | Local_in_mutable_field { store = _; target; value; origin } ->
      [ ("t", s target); ("v", s value); ("o", s origin) ]
  | Block_result_borrows_block { block; value } -> [ ("b", s block); ("v", s value) ]
  | Fn_use_retains_local_param { code; type_; index } ->
      [ ("g", s code); ("t", s type_); ("i", string_of_int index) ]
  | Fn_use_result_borrows { code; type_; result } ->
      [ ("g", s code); ("t", s type_); ("j", string_of_int result) ]
  | Region_never_left { call; fn; block; callee } ->
      [ ("c", s call); ("f", s fn); ("b", s block); ("g", s callee) ]

let text finding =
  label finding ^ " "
  ^ String.concat ", " (List.map (fun (name, cell) -> name ^ ": " ^ cell) (bindings finding))

type result = {
  findings : finding list;
  evaluations : int;
  visits : int;
  components : int;
}

(* ------------------------------------------------------------------ *)
(* The rows as tables. *)

(* How a value is defined: its one definition row, the flows of a value
   gathered into one. *)
type definition =
  | Parameter
  | Environment of string  (** of the function named *)
  | Heap
  | In_region of string
  | Made_of_nothing
  | Flows of string list
  | Result_of of { call : string; index : int }
  | Block_out of { block : string; inner : string }

(* What a call runs: code, read through its summary, or a function read
   through the marks of [type_]: a native function, what a client of an
   opaque signature calls, or a function value.  A marked
   result of a call through a function value also borrows from that
   value. *)
type target = Code of string | Through_type of { type_ : string; value : string option }

type program = {
  functions : string list;  (** the functions that are code, in row order *)
  through_type : (string, string) Hashtbl.t;
      (** native function, or what a client of an opaque signature calls -> its type *)
  ascribed : (string, string * string) Hashtbl.t;
      (** what a client of an opaque signature calls -> its code and type *)
  definitions : (string, definition) Hashtbl.t;
  value_fn : (string, string) Hashtbl.t;
  values : (string, string) Hashtbl.t;  (** function -> each of its values *)
  parts : (string, string) Hashtbl.t;  (** whole -> each part *)
  captures : (string, string) Hashtbl.t;  (** closure -> each capture *)
  closure_code : (string, string * string) Hashtbl.t;
      (** closure -> its code and the type it is built at *)
  fn_type : (string, string) Hashtbl.t;
  within : (string, string) Hashtbl.t;
  tails : (string, unit) Hashtbl.t;  (** each site that is the last thing its block or function does *)
  blocks : (string, unit) Hashtbl.t;
  strict : (string, unit) Hashtbl.t;  (** the strict origins *)
  region_param : (string, string) Hashtbl.t;
  params : (string, int * string * Core_type.mark) Hashtbl.t;  (** function -> each *)
  returns : (string, int * string) Hashtbl.t;  (** function -> each *)
  calls : (string, string) Hashtbl.t;  (** function -> each call *)
  direct : (string, string) Hashtbl.t;
  indirect : (string, string) Hashtbl.t;
  call_args : (string, int * string) Hashtbl.t;  (** call -> each *)
  call_env : (string, string) Hashtbl.t;
  call_region : (string, string) Hashtbl.t;
  stores : (string, string * string * string) Hashtbl.t;
      (** function -> each store, its target and its value *)
  block_results : (string * string) list ref;  (** each block and inner value *)
  type_params : (string, int * Core_type.mark) Hashtbl.t;  (** type -> each *)
  type_results : (string, int * Core_type.mark) Hashtbl.t;  (** type -> each *)
}

let integrity what = Internal_error.unlocated ("Locality_check: the rows lack integrity: " ^ what)

let define p value definition =
  match (Hashtbl.find_opt p.definitions value, definition) with
  | None, _ -> Hashtbl.replace p.definitions value definition
  | Some (Flows sources), Flows more ->
      Hashtbl.replace p.definitions value (Flows (more @ sources))
  | ( Some
        ( Parameter | Environment _ | Heap | In_region _ | Made_of_nothing | Flows _ | Result_of _
        | Block_out _ ),
      _ ) ->
      integrity (value ^ " has two definitions")

let index rows =
  let table () = Hashtbl.create 64 in
  let p =
    {
      functions = [];
      through_type = table ();
      ascribed = table ();
      definitions = table ();
      value_fn = table ();
      values = table ();
      parts = table ();
      captures = table ();
      closure_code = table ();
      fn_type = table ();
      within = table ();
      tails = table ();
      blocks = table ();
      strict = table ();
      region_param = table ();
      params = table ();
      returns = table ();
      calls = table ();
      direct = table ();
      indirect = table ();
      call_args = table ();
      call_env = table ();
      call_region = table ();
      stores = table ();
      block_results = ref [];
      type_params = table ();
      type_results = table ();
    }
  in
  let fns = ref [] in
  List.iter
    (fun (row : Locality_facts.Row.t) ->
      match row with
      | Fn id -> fns := id :: !fns
      | Native { fn; type_ } -> Hashtbl.replace p.through_type fn type_
      | Ascribed { fn; code; type_ } ->
          Hashtbl.replace p.through_type fn type_;
          Hashtbl.replace p.ascribed fn (code, type_)
      | Type_param { type_; index; mark } -> Hashtbl.add p.type_params type_ (index, mark)
      | Type_result { type_; index; mark } -> Hashtbl.add p.type_results type_ (index, mark)
      | Value { id; fn } ->
          Hashtbl.replace p.value_fn id fn;
          Hashtbl.add p.values fn id
      | Function { value; type_ } -> Hashtbl.replace p.fn_type value type_
      | Region_param { fn; id } ->
          Hashtbl.replace p.region_param fn id;
          Hashtbl.replace p.strict id ()
      | Block { id; _ } ->
          Hashtbl.replace p.blocks id ();
          Hashtbl.replace p.strict id ()
      | Within { site; block } -> Hashtbl.replace p.within site block
      | Tail site -> Hashtbl.replace p.tails site ()
      | Param { fn; index; value; mark } ->
          Hashtbl.add p.params fn (index, value, mark);
          if mark = Core_type.Local then Hashtbl.replace p.strict value ();
          define p value Parameter
      | Env { fn; value; _ } -> define p value (Environment fn)
      | Heap_alloc value -> define p value Heap
      | Region_alloc { value; region } -> define p value (In_region region)
      | Standalone value -> define p value Made_of_nothing
      | Flow { from; to_ } -> define p to_ (Flows [ from ])
      | Call_result { call; index; value } -> define p value (Result_of { call; index })
      | Block_result { block; value; out; _ } ->
          define p out (Block_out { block; inner = value });
          p.block_results := (block, value) :: !(p.block_results)
      | Part { whole; part } -> Hashtbl.add p.parts whole part
      | Store { id; fn; target; value } -> Hashtbl.add p.stores fn (id, target, value)
      | Closure { value; code; type_ } ->
          Hashtbl.replace p.closure_code value (code, type_);
          Hashtbl.replace p.fn_type value type_
      | Capture { closure; value; _ } -> Hashtbl.add p.captures closure value
      | Call { id; fn } ->
          Hashtbl.add p.calls fn id
      | Direct { call; callee } -> Hashtbl.replace p.direct call callee
      | Indirect { call; target } -> Hashtbl.replace p.indirect call target
      | Call_arg { call; index; value } -> Hashtbl.add p.call_args call (index, value)
      | Call_env { call; value } -> Hashtbl.replace p.call_env call value
      | Call_region { call; region } -> Hashtbl.replace p.call_region call region
      | Return { fn; index; value } -> Hashtbl.add p.returns fn (index, value)
      (* Rows no rule here reads: the function-position rows are read by
         integrity alone, known code by the identity check of a call's
         environment. *)
      | Fntype _ | Type_region _ | Scoped _ | Type_param_function _ | Type_result_function _ | Known_code _ ->
          ())
    rows;
  let code = List.rev !fns |> List.filter (fun f -> not (Hashtbl.mem p.through_type f)) in
  { p with functions = code }

let all = Hashtbl.find_all

let target p call =
  match (Hashtbl.find_opt p.direct call, Hashtbl.find_opt p.indirect call) with
  | Some callee, None -> (
      match Hashtbl.find_opt p.through_type callee with
      | Some type_ -> Through_type { type_; value = None }
      | None -> Code callee)
  | None, Some value -> (
      match Hashtbl.find_opt p.fn_type value with
      | Some type_ -> Through_type { type_; value = Some value }
      | None -> integrity (call ^ " calls a value of no function type"))
  | _ -> integrity (call ^ " has no one target")

let mark_at entries index = List.assoc_opt index entries

let is_heap p v = Hashtbl.find_opt p.definitions v = Some Heap

(* Whether [v] is placed in a region. *)
let in_region p v =
  match Hashtbl.find_opt p.definitions v with
  | Some (In_region _) -> true
  | None
  | Some
      ( Parameter | Environment _ | Heap | Made_of_nothing | Flows _ | Result_of _ | Block_out _ )
    ->
      false

(* [outer] is [inner], or a block that encloses the block [inner].  The
   walk up the blocks takes at most one step per block, so blocks that
   nest in a cycle stop it. *)
let encloses p ~outer inner =
  let rec up steps block =
    if String.equal outer block then true
    else if steps > Hashtbl.length p.blocks then integrity (block ^ " nests in a cycle")
    else if not (Hashtbl.mem p.blocks block) then false
    else
      match Hashtbl.find_opt p.within block with
      | Some parent -> up (steps + 1) parent
      | None -> false
  in
  up 0 inner

(* The strongly connected component of each function, named by one of
   its members: Tarjan's algorithm over the direct calls, from every
   function that is code, so in time linear in the calls.  A native
   function or what a client calls through a contract has no call, so it
   is a component of its own. *)
let components p =
  let callees f = List.filter_map (Hashtbl.find_opt p.direct) (all p.calls f) in
  let order = Hashtbl.create 64 and low = Hashtbl.create 64 in
  let component = Hashtbl.create 64 and on_stack = Hashtbl.create 64 in
  let stack = ref [] in
  let lower f n = Hashtbl.replace low f (min (Hashtbl.find low f) n) in
  let rec visit f =
    let n = Hashtbl.length order in
    Hashtbl.replace order f n;
    Hashtbl.replace low f n;
    stack := f :: !stack;
    Hashtbl.replace on_stack f ();
    List.iter
      (fun g ->
        if not (Hashtbl.mem order g) then (
          visit g;
          lower f (Hashtbl.find low g))
        else if Hashtbl.mem on_stack g then lower f (Hashtbl.find order g))
      (callees f);
    (* [f] is the first member of its component visited: pop the
       component, which lies on the stack above and including [f]. *)
    if Hashtbl.find low f = n then
      let rec pop = function
        | [] ->
            Internal_error.unlocated
              "Locality_check: a component's first member is off the stack"
        | g :: rest ->
            Hashtbl.remove on_stack g;
            Hashtbl.replace component g f;
            if String.equal g f then rest else pop rest
      in
      stack := pop !stack
  in
  List.iter (fun f -> if not (Hashtbl.mem order f) then visit f) p.functions;
  component

(* Whether a block is the last thing its function does: it is last in the
   block that encloses it, which is itself such a block, or no block
   encloses it and it is last in the function.  Each answer is kept; a
   walk up takes at most one step per block, as in [encloses]. *)
let last_blocks p =
  let known = Hashtbl.create 16 in
  let rec last steps block =
    match Hashtbl.find_opt known block with
    | Some answer -> answer
    | None ->
        if steps > Hashtbl.length p.blocks then integrity (block ^ " nests in a cycle");
        let answer =
          Hashtbl.mem p.blocks block && Hashtbl.mem p.tails block
          &&
          match Hashtbl.find_opt p.within block with
          | Some parent -> last (steps + 1) parent
          | None -> true
        in
        Hashtbl.replace known block answer;
        answer
  in
  last 0

(* The tail-call build error.  A direct call of [callee] in [fn] is
   reported when all three hold:
   - the call is the last thing the region block it stands in does;
   - that block is the last thing [fn] does, directly or as the last
     thing of an enclosing block that is itself last;
   - [callee] leads back to [fn] through one or more direct calls.
   Each turn of the cycle then enters one more region before it leaves
   any.  The rule reads the shape of the program and no provenance.

   The call is itself an edge from [fn] to [callee], so [callee] leads
   back to [fn] exactly when both lie in one strongly connected component
   of the graph of direct calls ([callee] = [fn] included).  With the
   components computed once and each block's answer kept, the rule takes
   time linear in the rows.  With no region block no call stands in one,
   so nothing is reported and the components are not computed.  The
   findings come with the number of functions the components were
   computed over. *)
let never_left_in_blocks p =
  let component = components p and last_block = last_blocks p in
  (* Every code function is a root of [components] and every callee is
     reached from its caller, so both have a component. *)
  let component_of f =
    match Hashtbl.find_opt component f with
    | Some c -> c
    | None -> integrity (f ^ " is in no component of the direct calls")
  in
  let cycle fn callee = String.equal (component_of fn) (component_of callee) in
  let per_call fn call =
    match (Hashtbl.find_opt p.within call, Hashtbl.find_opt p.direct call) with
    | Some block, Some callee
      when Hashtbl.mem p.tails call && last_block block && cycle fn callee ->
        Some (Region_never_left { call; fn; block; callee })
    | Some _, Some _ | None, _ | _, None -> None
  in
  ( List.concat_map (fun fn -> List.filter_map (per_call fn) (all p.calls fn)) p.functions,
    Hashtbl.length component )

let never_left p =
  let has_region_block = Hashtbl.length p.blocks > 0 in
  if has_region_block then never_left_in_blocks p else ([], 0)

(* ------------------------------------------------------------------ *)
(* Summaries. *)

(* What result position may borrow from: parameter positions, the
   environment, the region parameter. *)
type borrow = { from_params : int list; from_env : bool; from_region : bool }

(* Each list sorted, so two summaries are equal exactly when they say the
   same. *)
type summary = { retains : int list; retains_env : bool; borrows : (int * borrow) list }

let nothing = { retains = []; retains_env = false; borrows = [] }
let no_borrow = { from_params = []; from_env = false; from_region = false }

let borrow_of summary result =
  Option.value (List.assoc_opt result summary.borrows) ~default:no_borrow

let summary_of summaries f = Option.value (Hashtbl.find_opt summaries f) ~default:nothing

(* Every function below reads a summary only through [read], the
   summary of a function of code as it stands; the fixpoint gives each
   evaluation a [read] that records who read what, so the functions to
   evaluate again follow from the reads themselves. *)

(* The parameter positions of [call] that retain their argument: by the
   callee's summary, or where the type does not mark a parameter. *)
let retained p read call index =
  match target p call with
  | Code g -> List.mem index (read g).retains
  | Through_type { type_; _ } ->
      mark_at (all p.type_params type_) index = Some Core_type.Plain

(* The provenance of the values of one evaluation, as a memoized
   function, read with the summaries as they stand: a fresh memo for each
   evaluation, so each value is visited at most once in it.  [visits]
   counts the values whose provenance is computed. *)
let provenance_in p read ~visits =
  let memo = Hashtbl.create 64 and active = Hashtbl.create 16 in
  let rec provenance v =
    match Hashtbl.find_opt memo v with
    | Some origins -> origins
    | None ->
        if Hashtbl.mem active v then integrity (v ^ " is defined by itself");
        Hashtbl.replace active v ();
        incr visits;
        let origins =
          S.union (defined v)
            (S.union
               (if is_heap p v then S.empty else union (all p.parts v))
               (if in_region p v then union (all p.captures v) else S.empty))
        in
        Hashtbl.remove active v;
        Hashtbl.replace memo v origins;
        origins
  and union values = List.fold_left (fun acc v -> S.union acc (provenance v)) S.empty values
  and defined v =
    match Hashtbl.find_opt p.definitions v with
    | None -> integrity (v ^ " has no definition")
    | Some Parameter -> S.singleton v
    | Some (Environment f) -> S.singleton f
    | Some (In_region region) -> S.singleton region
    | Some (Heap | Made_of_nothing) -> S.empty
    | Some (Flows sources) -> union sources
    | Some (Result_of { call; index }) -> result call index
    | Some (Block_out { block; inner }) ->
        S.filter (fun o -> not (encloses p ~outer:block o)) (provenance inner)
  (* What the environment of a called closure stands for: what a region
     closure captured, or the provenance of an operand that is no
     closure. *)
  and env_stands_for e =
    S.union
      (if in_region p e then union (all p.captures e) else S.empty)
      (if Hashtbl.mem p.closure_code e then S.empty else provenance e)
  and argument call i =
    union
      (List.filter_map
         (fun (k, a) -> if k = i then Some a else None)
         (all p.call_args call))
  and region_passed call =
    Option.fold ~none:S.empty ~some:S.singleton (Hashtbl.find_opt p.call_region call)
  and result call index =
    match target p call with
    | Code g -> code_result call (borrow_of (read g) index)
    | Through_type { type_; value } -> type_result call type_ value index
  (* Rule 3: the arguments, the environment and the region the borrow set
     of the callee's result position names. *)
  and code_result call b =
    let from_args = union_over (argument call) b.from_params in
    let from_env =
      match Hashtbl.find_opt p.call_env call with
      | Some e when b.from_env -> env_stands_for e
      | Some _ | None -> S.empty
    in
    let from_region = if b.from_region then region_passed call else S.empty in
    S.union from_args (S.union from_env from_region)
  (* A marked result borrows from every marked argument, the region
     passed and the function value called through; an unmarked one is
     global. *)
  and type_result call type_ value index =
    if mark_at (all p.type_results type_) index <> Some Core_type.Local then S.empty
    else
      let marked =
        List.filter_map
          (fun (i, mark) -> if mark = Core_type.Local then Some i else None)
          (all p.type_params type_)
      in
      let through = Option.fold ~none:S.empty ~some:provenance value in
      S.union (union_over (argument call) marked) (S.union (region_passed call) through)
  and union_over provenance_of keys =
    List.fold_left (fun acc key -> S.union acc (provenance_of key)) S.empty keys
  in
  provenance

(* A value put where only a global value may be, and the finding a strict
   origin of it makes there: the operation that keeps the value and the
   site where it does. *)
type sink = { value : string; violation : string -> finding }

(* The values of [f] put where only a global value may be: a part of a
   heap object; a capture of a heap closure, or of a region closure whose
   code retains its environment; a value stored in a mutable field; an
   argument the callee retains.  The one enumeration of what keeps a
   value: [summarize] makes [f] retain every parameter one comes from,
   and its environment where one comes from that, and [violations] reports every strict origin of one, so a call that
   passes a local value to a function retaining it and the operation
   inside that function are judged by the same list. *)
let sinks p read f =
  let parts whole =
    if not (is_heap p whole) then []
    else
      List.map
        (fun part ->
          { value = part; violation = (fun origin -> Local_in_heap_object { whole; part; origin }) })
        (all p.parts whole)
  in
  let captures closure =
    let each finding_of =
      List.map (fun value -> { value; violation = finding_of value }) (all p.captures closure)
    in
    if not (in_region p closure) then
      each (fun value origin -> Heap_closure_captures_local { closure; value; origin })
    else
      match Hashtbl.find_opt p.closure_code closure with
      | Some (code, _) when (read code).retains_env ->
          each (fun value origin -> Closure_retains_local_capture { closure; value; code; origin })
      | Some _ | None -> []
  in
  let stored (store, target, value) =
    { value; violation = (fun origin -> Local_in_mutable_field { store; target; value; origin }) }
  in
  let arguments call =
    List.filter_map
      (fun (index, value) ->
        if retained p read call index then
          Some
            {
              value;
              violation = (fun origin -> Local_argument_retained { call; index; value; origin });
            }
        else None)
      (all p.call_args call)
  in
  List.concat_map (fun v -> parts v @ captures v) (all p.values f)
  @ List.map stored (all p.stores f)
  @ List.concat_map arguments (all p.calls f)

let summarize p read f provenance =
  let union values = List.fold_left (fun acc v -> S.union acc (provenance v)) S.empty values in
  let sunk = union (List.map (fun sink -> sink.value) (sinks p read f)) in
  let params = all p.params f in
  let retains =
    List.filter_map
      (fun (i, v, mark) -> if mark = Core_type.Plain && S.mem v sunk then Some i else None)
      params
  in
  let region = Hashtbl.find_opt p.region_param f in
  let results = List.sort_uniq Int.compare (List.map fst (all p.returns f)) in
  let borrow j =
    let returned =
      List.filter_map (fun (k, v) -> if k = j then Some v else None) (all p.returns f)
    in
    let origins = union returned in
    {
      from_params =
        List.filter_map (fun (i, v, _) -> if S.mem v origins then Some i else None) params
        |> List.sort_uniq Int.compare;
      from_env = S.mem f origins;
      from_region = Option.fold ~none:false ~some:(fun r -> S.mem r origins) region;
    }
  in
  {
    retains = List.sort_uniq Int.compare retains;
    retains_env = S.mem f sunk;
    borrows =
      List.map (fun j -> (j, borrow j)) results
      |> List.filter (fun (_, b) -> b <> no_borrow);
  }

(* The functions whose summaries [f] is likely to read, the code it calls
   and the code of each closure it builds: only the order of the first
   evaluations, so it costs evaluations, never correctness, if it misses
   one. *)
let likely_reads p f =
  let callees =
    List.filter_map
      (fun call -> match target p call with Code g -> Some g | Through_type _ -> None)
      (all p.calls f)
  in
  let built =
    List.filter_map (fun v -> Option.map fst (Hashtbl.find_opt p.closure_code v)) (all p.values f)
  in
  List.sort_uniq String.compare (callees @ built)

(* The least fixpoint of the summaries, the last provenance of each
   function and the number of evaluations.  The worklist starts with every
   function, each after the functions it is likely to read where no cycle
   prevents it.  An evaluation of [f] records each summary it reads; a
   summary that grows sends every function that read it back to the
   worklist, so a function's last evaluation follows the last change of
   every summary it read. *)
let fixpoint p ~visits =
  let summaries = Hashtbl.create 64 and provenances = Hashtbl.create 64 in
  let readers = Hashtbl.create 64 in
  let reader f g =
    if not (List.mem f (all readers g)) then Hashtbl.add readers g f;
    summary_of summaries g
  in
  let visited = Hashtbl.create 64 and order = ref [] in
  let rec visit f =
    if not (Hashtbl.mem visited f) then begin
      Hashtbl.replace visited f ();
      List.iter visit (likely_reads p f);
      order := f :: !order
    end
  in
  List.iter visit p.functions;
  let queue = Queue.create () and queued = Hashtbl.create 64 in
  let push f =
    if not (Hashtbl.mem queued f) then begin
      Hashtbl.replace queued f ();
      Queue.add f queue
    end
  in
  List.iter push (List.rev !order);
  let evaluations = ref 0 in
  while not (Queue.is_empty queue) do
    let f = Queue.pop queue in
    Hashtbl.remove queued f;
    incr evaluations;
    let provenance = provenance_in p (reader f) ~visits in
    let summary = summarize p (reader f) f provenance in
    Hashtbl.replace provenances f provenance;
    if summary <> summary_of summaries f then begin
      Hashtbl.replace summaries f summary;
      List.iter push (all readers f)
    end
  done;
  (summaries, provenances, !evaluations)

(* ------------------------------------------------------------------ *)
(* Violations. *)

let violations p summaries provenances =
  let provenance v =
    match Option.bind (Hashtbl.find_opt p.value_fn v) (Hashtbl.find_opt provenances) with
    | Some of_fn -> of_fn v
    | None -> integrity (v ^ " is a value of no code")
  in
  let final g = summary_of summaries g in
  let local v = S.elements (S.filter (Hashtbl.mem p.strict) (provenance v)) in
  (* Each sink of [f] with a strict origin, read with the final summaries:
     the same sinks whose origins made [f]'s own summary. *)
  let per_fn f =
    List.concat_map
      (fun sink -> List.map sink.violation (local sink.value))
      (sinks p final f)
  in
  let leaving =
    List.filter_map
      (fun (block, value) ->
        if S.mem block (provenance value) then Some (Block_result_borrows_block { block; value })
        else None)
      !(p.block_results)
  in
  (* Code held to a type it is built or ascribed at: a result position the
     type leaves unmarked borrows from no parameter the type marks, not from
     the region parameter, and not from the environment where that holds a
     value with an origin ([holds_origin]). *)
  let result_borrows ~holds_origin (code, type_) =
    let marked i = mark_at (all p.type_params type_) i = Some Core_type.Local in
    List.filter_map
      (fun (result, b) ->
        let unmarked = mark_at (all p.type_results type_) result = Some Core_type.Plain in
        let borrows =
          List.exists marked b.from_params || b.from_region || (b.from_env && holds_origin)
        in
        if unmarked && borrows then Some (Fn_use_result_borrows { code; type_; result }) else None)
      (final code).borrows
  in
  (* A closure's environment counts for a region closure that captures a
     value with any origin.  The captures of a heap closure are sinks, so a
     local one is reported where it is captured and an open one makes the
     building function retain it. *)
  let built_at_type closure built =
    let holds_origin =
      in_region p closure
      && List.exists (fun v -> not (S.is_empty (provenance v))) (all p.captures closure)
    in
    result_borrows ~holds_origin built
  in
  let closures =
    Hashtbl.fold (fun closure built acc -> built_at_type closure built @ acc) p.closure_code []
  in
  (* The code a client of an opaque signature calls keeps its own marks, so
     it is also held to retain no parameter the contract marks; it is
     direct code, with no environment. *)
  let ascribed_at_type (code, type_) =
    List.filter_map
      (fun (index, mark) ->
        if mark = Core_type.Local && List.mem index (final code).retains then
          Some (Fn_use_retains_local_param { code; type_; index })
        else None)
      (all p.type_params type_)
    @ result_borrows ~holds_origin:false (code, type_)
  in
  let ascriptions =
    Hashtbl.fold (fun _ ascribed acc -> ascribed_at_type ascribed @ acc) p.ascribed []
  in
  List.concat_map per_fn p.functions @ leaving @ closures @ ascriptions

let check rows =
  let p = index rows in
  let visits = ref 0 in
  let summaries, provenances, evaluations = fixpoint p ~visits in
  let never_left, components = never_left p in
  let findings =
    violations p summaries provenances @ never_left
    |> List.sort_uniq (fun a b -> String.compare (text a) (text b))
  in
  { findings; evaluations; visits = !visits; components }

type accepted = Core_check.t

let verdict layout checked =
  let facts = Locality_facts.facts layout checked in
  match (check facts.rows).findings with
  | [] -> Ok checked
  | findings -> Error (facts, findings)

let program accepted = accepted
