(* Eval: the reference evaluator; eval.mli states its contract.

   The walk.  [evaluate] dispatches an expression to one function per
   construct; [apply_function] applies a function value to its argument;
   [declaration] evaluates a declaration into a scope; [matches] is the
   pattern match, a quiet query.  Every stop (a language fault, a refusal,
   the depth bound, the step bound) raises [Stop_at] at its expression,
   and [program] catches it once per top-level declaration, which it
   adds.  A state a
   checked program never reaches (an unbound variable, a match no rule
   covers, an operand of the wrong shape) stops at the typing library's
   internal-error funnel, never with a value.

   Depth.  [depth] counts the evaluations open around an expression.  An
   operand, a component, a subject, a condition and a definition are
   evaluated at [depth + 1], since the host stack holds the evaluation
   that waits for them.  An expression in tail position is evaluated at
   [depth], by an OCaml tail call through [apply_function] and the rule
   and clause choosers, so it takes no host stack either.  Nothing may be
   evaluated in tail position inside an exception handler, which would
   keep the frame.  So that the depth bounds the host stack, each open
   evaluation holds a fixed number of host frames: a walk over the parts
   of one construct that evaluates them (components, fields) is a loop
   with an accumulator, never a recursion that keeps a frame per part.

   Processes.  Sends, receives, look-ups of a service, readings of the clock,
   timers and their cancellation, and operations of devices reach outside the
   process.  Each performs an effect, which suspends
   the evaluation wherever it stands and hands [process]'s caller what the
   process does and the function that goes on with the answer.  So the walk
   is one direct recursion for a program with processes and for one without,
   and only [process] handles the effects.  A suspended evaluation goes on
   once or is abandoned.

   Read next: Value (values), Integer_arithmetic (integer operations),
   App_run (the processes of an app together). *)

(* Deep enough for any recursion a process could make on a device, whose
   frames use far less than the evaluator's; shallow enough that the
   host stack OCaml grows for it stays within its default limit. *)
let max_depth = 100_000

type unsupported = Eval_types.unsupported

type stop = Eval_types.stop

type stopped = Eval_types.stopped

type binding = Eval_types.binding

type outcome = Eval_types.outcome

type process = Eval_types.process

exception Stop_at of { stop : Eval_types.stop; at : Span.t }

let stop_at at stop = raise (Stop_at { stop; at })

type _ Effect.t +=
  | Send : {
      destination : Eval_types.destination;
      message : Value.t;
    }
      -> Eval_types.send_outcome Effect.t
  | Receive : {
      deadline : Logical_time.ticks option;
      closes : Mailbox.token option;
    }
      -> Mailbox.item option Effect.t
      (** the item at the head of the mailbox, or none once the deadline has
          come, which closes a reply target *)
  | Expect : (Mailbox.token * Value.reply_address) Effect.t
  | Reply : { target : Value.reply_address; message : Value.t } -> Eval_types.send_outcome Effect.t
  | Make_instant : { microseconds : Exact.t } -> Logical_time.ticks Effect.t
  | Sleep_past : { instant : Logical_time.ticks } -> unit Effect.t
  | Call_device : {
      device : int;
      call : Device_kind.call;
      arguments : Exact.t list;
    }
      -> Exact.t list Effect.t
  | Open_scope : {
      device : int;
      call : Device_kind.call;
      arguments : Exact.t list;
    }
      -> Eval_types.opening Effect.t
  | Close_scope : {
      device : int;
      call : Device_kind.call;
      commit : Eval_types.commit;
    }
      -> unit Effect.t
  | Register : {
      microseconds : Exact.t;
      repeats : bool;
      message : Value.t;
    }
      -> Mailbox.token Effect.t
  | Watch : { device : int; message : Value.t } -> Mailbox.token Effect.t
  | Cancel : Mailbox.token -> unit Effect.t
  | Look_up : { class_name : string } -> Value.address option Effect.t
      (** the process a service has *)

(* Ends an evaluation that waits at an effect and will not go on, so that its
   stack is freed: the host frees no stack that an effect left waiting. *)
exception Abandoned

(* The build-time step bound: the steps the evaluation of all
   the program's top-level values may take together, the Basis's
   included.  Each step does at most a fixed amount of work and
   allocation, up to the logarithm of the scope's size, so the figure
   bounds the build's time and the memory the evaluator holds; test_eval's
   "steps" cases hold the allocation of a step at 400 bytes. *)
let step_bound = 10_000_000

(* The code of a closure: a [fn]'s rules, or the function [name] of a
   [fun] group, the rules and the group each known by the tree node
   itself, never by an equal copy. *)
type code =
  | Rules of Typed_tree.rule list
  | Member of { group : Typed_tree.function_binding list; name : Value_var.t }

module Code_table = Hashtbl.Make (struct
  type t = code

  let equal a b =
    match (a, b) with
    | Rules a, Rules b -> a == b
    | Member a, Member b -> a.group == b.group && Value_var.equal a.name b.name
    | Rules _, Member _ | Member _, Rules _ -> false

  let hash = function
    | Rules [] -> 0
    | Rules (rule :: _) -> Hashtbl.hash rule.pat.span
    | Member { name; group = _ } -> Hashtbl.hash (Value_var.span name)
end)

(* What a run evaluates: the program's top level, by build-time evaluation,
   which refuses refs, arrays and every primitive [at_build_time] does not let
   run; an entry of a program without processes; or a process, whose mailbox
   holds messages of the type [messages], where it has one.  The last two
   refuse nothing. *)
type running =
  | Build_time
  | Program_entry
  | App_process of { app : int; codec : Message_codec.t; messages : Types.t option }

(* One evaluation's state: its bound, the steps it may still take, and what it
   evaluates.  [open_regions] counts the scopes entered and not yet left, of
   region blocks and of device operations that lend memory; [code_names] holds,
   for each function code the run has built a closure of while a region was
   open, the variables it reaches; a [fun] group's members enter it
   together. *)
type run = {
  bound : int;
  mutable steps_left : int;
  running : running;
  stamps : stamps;
  mutable open_regions : int;
  code_names : unit Binder_map.t Code_table.t;
}

(* The stamp the next object gets (Value), shared by the runs of one
   [program], so no two of its objects hold one stamp. *)
and stamps = { mutable next_stamp : int }

let start running stamps bound =
  { bound;
    steps_left = bound;
    running;
    stamps;
    open_regions = 0;
    code_names = Code_table.create 16 }

(* A stamp for an object [run] builds, drawn in the order the run builds
   its objects, so stamps are a function of the program. *)
let stamp run =
  let drawn = run.stamps.next_stamp in
  run.stamps.next_stamp <- drawn + 1;
  drawn

let at_build run =
  match run.running with Build_time -> true | Program_entry | App_process _ -> false

let steps run = run.bound - run.steps_left

(* [charge run span count] takes [count] steps, or stops at [span] when
   fewer are left. *)
let charge run span count =
  if count > run.steps_left then stop_at span (Step_bound run.bound)
  else run.steps_left <- run.steps_left - count

let not_a span what =
  Internal_error.at span ("Eval: a value that is not " ^ what)

(* Values. *)

let unit = Value.Record (Iarray.of_list [])

(* The values built once for every run hold the first stamps; a run draws
   the others from [first_drawn_stamp]. *)
let nullary con stamp =
  Value.Constructed { con; arg = None; stamp; origin = Global }

let true_value = nullary Constructor.bool_true 0
let false_value = nullary Constructor.bool_false 1
let nil = nullary Constructor.nil 2
let none = nullary Constructor.none 3
let first_drawn_stamp = 4
let bool b = if b then true_value else false_value

let tuple components = Value.Record (Iarray.of_list components)

(* The origin of an object placed at [placed] that holds [parts].  While
   no region is open every value reaches none, so nothing is looked at. *)
let object_origin run (placed : Value.origin) parts =
  if run.open_regions = 0 then placed
  else
    List.fold_left
      (fun origin part -> Value.youngest origin (Value.origin part))
      placed
      parts

(* [unended span value] is [value], or stops at [span] when a region it
   reaches has ended.  It stands at the one place a value can come back
   from a region's end, the result of its scope: what mutable storage
   holds reaches no region ([stored]), and every other value was built of
   parts that were open when it was built (Value, "Origins"). *)
let unended span value =
  match Value.origin value with
  | Global -> value
  | Local region ->
      if region.ended then stop_at span (Region_ended region.scope) else value

(* [stored span into value] is [value] as a ref, an array slot or a
   vector element [into] may hold it, or stops at [span] when it reaches a
   region, while that region is still open. *)
let stored span into value =
  match Value.global value with
  | Ok global -> global
  | Error region -> stop_at span (Region_stored { region = region.scope; into })

(* [within_region run span scope use] is [use region], evaluated in a region of
   its own for [scope], which has ended behind it: a result that reaches it
   stops at [span].  A stop leaves the region too, so the count of open regions
   stays true for whoever catches it. *)
let within_region run span scope use =
  let region : Value.region = { scope; entered = stamp run; ended = false } in
  run.open_regions <- run.open_regions + 1;
  let leave () =
    region.ended <- true;
    run.open_regions <- run.open_regions - 1
  in
  match use region with
  | value ->
      leave ();
      unended span value
  | exception stopped ->
      leave ();
      raise stopped

let union first second = Binder_map.union (fun _ () () -> Some ()) first second

(* [reached functions names] is [names] plus, for each function of
   [functions] that [names] names, the variables it reaches: its own and,
   transitively, those of the functions it names.  [functions] holds, by
   name, what each function's own clauses name.  A function is reached
   only by naming it, in a call or as a value, so the variables of one
   that is never named are not. *)
let reached functions names =
  let named_functions names pending =
    Binder_map.fold
      (fun var () pending ->
        match Binder_map.find_opt var functions with
        | Some named -> (var, named) :: pending
        | None -> pending)
      names
      pending
  in
  (* [pending] holds functions still to visit, each with its own names. *)
  let rec reach seen names pending =
    match pending with
    | [] -> names
    | (func, _) :: pending when Binder_map.mem func seen -> reach seen names pending
    | (func, func_names) :: pending ->
        reach
          (Binder_map.add func () seen)
          (union names func_names)
          (named_functions func_names pending)
  in
  reach Binder_map.empty names (named_functions names [])

(* The variables [exp] reaches, added to [names]: those it names outside
   the [fun]s it declares, and what each declared function it names
   reaches ([reached]).  Compiled, a nested [fun] builds no closure; its
   variables are passed at its calls, so code that never calls or uses it
   reaches none of them.
   A variable is named wherever the code writes it as a value or as the
   region after [at]; a region value's origin is its region, so code that
   names a region reaches it.  A region block's own region is a binder,
   which names nothing, and its limit, which the evaluator never reads, is
   a count of bytes, which reaches no region.
   Binders are unique, so a variable a closure's code reaches is one the
   closure captures exactly when the closure's scope binds it. *)
let rec exp_names names (exp : Typed_tree.exp) =
  match exp.desc with
  | Literal _ | Con _ | Operation _ -> names
  | Var var -> Binder_map.add var () names
  | Tuple exps | Sequence exps | List exps -> List.fold_left exp_names names exps
  | Select { record; label = _ } -> exp_names names record
  | Record fields ->
      List.fold_left
        (fun names
             ({ value; label = _ } :
               (Typed_tree.position, Typed_tree.exp) Typed_tree.field) ->
          exp_names names value)
        names
        fields
  | Let { decs; body } ->
      let named, functions =
        List.fold_left dec_names (Binder_map.empty, Binder_map.empty) decs
      in
      union names (reached functions (exp_names named body))
  | Apply { func = first; arg = second }
  | Andalso { left = first; right = second }
  | Orelse { left = first; right = second }
  | While { condition = first; body = second } ->
      exp_names (exp_names names first) second
  | If { condition; consequent; alternative } ->
      exp_names (exp_names (exp_names names condition) consequent) alternative
  | Case { subject; rules; written = _ } -> rules_names (exp_names names subject) rules
  | Fn rules -> rules_names names rules
  | Region_block { limit; body; region = _binder } ->
      exp_names (exp_names names limit) body
  | At { exp; region } -> exp_names (Binder_map.add region () names) exp
  | Build { destination; segments } ->
      List.fold_left exp_names
        (List.fold_left
           (fun names var -> Binder_map.add var () names)
           names
           (Typed_tree_walk.build_size_vars segments))
        (Typed_tree_walk.build_exps destination segments)
  | Parse { subject; on_done; on_need; on_bad; _ } ->
      List.fold_left exp_names names [ subject; on_done; on_need; on_bad ]

and guarded_names names guard body =
  exp_names (Option.fold ~none:names ~some:(exp_names names) guard) body

and rules_names names rules =
  List.fold_left
    (fun names (rule : Typed_tree.rule) -> guarded_names names rule.guard rule.body)
    names
    rules

(* [functions] with each function of [group] added, by its name, with the
   variables its own clauses reach. *)
and add_functions functions (group : Typed_tree.function_binding list) =
  List.fold_left
    (fun functions (binding : Typed_tree.function_binding) ->
      let own =
        List.fold_left
          (fun names (clause : Typed_tree.clause Ast.node) ->
            guarded_names names clause.desc.clause_guard clause.desc.clause_body)
          Binder_map.empty
          binding.clauses
      in
      Binder_map.add binding.var own functions)
    functions
    group

(* [dec_names (names, functions) dec] adds what [dec]'s values name to
   [names], and the functions it declares to [functions], which a [let]
   resolves against what its scope names. *)
and dec_names ((names, functions) as declared) (dec : Typed_tree.dec) =
  match dec.desc with
  | Val bindings ->
      ( List.fold_left
          (fun names (binding : Typed_tree.val_binding) ->
            exp_names names binding.definition)
          names
          bindings,
        functions )
  | Fun { functions = group; generalized = _ } ->
      (names, add_functions functions group)
  | Datatype _ -> declared
  | Local { hidden; visible } ->
      List.fold_left dec_names (List.fold_left dec_names declared hidden) visible

(* For each function of [group], by its name, the variables it reaches: a
   member reaches a sibling only by naming it, so it does not reach what a
   sibling it never names does. *)
let group_reaches group =
  let own = add_functions Binder_map.empty group in
  Binder_map.map (reached own) own

(* The variables [code] reaches, walked once per code and run: a [fn]'s
   rules on their own, and the members of a [fun] group all at once, at
   the first closure built of any of them. *)
let code_names run code =
  match Code_table.find_opt run.code_names code with
  | Some names -> names
  | None -> (
      match code with
      | Rules rules ->
          let names = rules_names Binder_map.empty rules in
          Code_table.add run.code_names code names;
          names
      | Member { group; name } -> (
          let reaches = group_reaches group in
          Binder_map.iter
            (fun member names ->
              Code_table.add
                run.code_names
                (Member { group; name = member })
                names)
            reaches;
          match Binder_map.find_opt name reaches with
          | Some names -> names
          | None ->
              Internal_error.at
                (Value_var.span name)
                "Eval: a function missing from its group"))

(* The origin of a closure of [code] over [env], placed at [placed]: the
   youngest of what [env] binds to the variables [code] reaches.  Each
   closure built while a region is open looks up each name. *)
let closure_origin run (placed : Value.origin) code env =
  if run.open_regions = 0 then placed
  else
    let names = code_names run code in
    Binder_map.fold
      (fun var () origin ->
        match Binder_map.find_opt var env with
        | Some value -> Value.youngest origin (Value.origin value)
        | None -> origin)
      names
      placed

let cons run head tail =
  Value.Constructed
    { con = Constructor.cons;
      arg = Some (tuple [ head; tail ]);
      stamp = stamp run;
      origin = object_origin run Value.Global [ head; tail ] }

(* The list of the elements, first first, built from its end by a loop. *)
let list_value run elements =
  List.fold_left (Fun.flip (cons run)) nil (List.rev elements)

let truth span (value : Value.t) =
  match value with
  | Constructed { con; arg = None; _ }
    when Constructor.equal con Constructor.bool_true ->
      true
  | Constructed { con; arg = None; _ }
    when Constructor.equal con Constructor.bool_false ->
      false
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a bool"

(* Whether a value of a type [('a, 'e) result] is an [Ok]. *)
let succeeded span (value : Value.t) =
  match value with
  | Constructed { con; _ } when Constructor.equal con Constructor.ok -> true
  | Constructed { con; _ } when Constructor.equal con Constructor.err -> false
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a result"

let record_fields span (value : Value.t) =
  match value with
  | Record fields -> fields
  | Integer _ | Float _ | Char _ | String _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a record"

(* The field at [position] (Typed_tree.position): a value's fields stand
   in its type's label order, so finding one reads no label. *)
let field span fields position =
  if position < Iarray.length fields then Iarray.get fields position
  else Internal_error.at span "Eval: a record without the field at a position"

(* The two fields of a pair: [x :: xs] holds [(x, xs)], an operator's
   operation applies to [(a, b)]. *)
let pair span (value : Value.t) =
  match value with
  | Record fields when Iarray.length fields = 2 ->
      (Iarray.get fields 0, Iarray.get fields 1)
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a pair"

(* The cell at the head of a list value. *)
type list_cell = Nil_cell | Cons_cell of { head : Value.t; tail : Value.t }

let list_cell span (value : Value.t) =
  match value with
  | Constructed { con; arg = None; _ }
    when Constructor.equal con Constructor.nil ->
      Nil_cell
  | Constructed { con; arg = Some cell; _ }
    when Constructor.equal con Constructor.cons ->
      let head, tail = pair span cell in
      Cons_cell { head; tail }
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a list"

(* A list value's length, by a loop along its spine that keeps nothing. *)
let list_length span value =
  let rec walk value length =
    match list_cell span value with
    | Nil_cell -> length
    | Cons_cell { tail; head = _ } -> walk tail (length + 1)
  in
  walk value 0

(* A list value's elements, by a loop along its spine. *)
let list_elements span value =
  let rec walk value elements =
    match list_cell span value with
    | Nil_cell -> List.rev elements
    | Cons_cell { head; tail } -> walk tail (head :: elements)
  in
  walk value []

(* Literals: the value typing decided. *)
let literal_value (literal : Typed_tree.literal) : Value.t =
  match literal with
  | Integer_value { value; at = _ } -> Integer value
  | Float_value pattern -> Float pattern
  | Char_value c -> Char c
  | String_value text -> String { bits = Bit_string.of_text text; home = Global }

(* Operations: SMLMicro's [=] on scalars, arithmetic and ordering. *)

let operands span (arg : Value.t) = pair span arg

let integer_of span (value : Value.t) =
  match value with
  | Integer n -> n
  | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "an integer"

let record_of span (value : Value.t) =
  match value with
  | Record parts -> parts
  | Integer _ | Float _ | Char _ | String _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a tuple"

let float_of span (value : Value.t) =
  match value with
  | Float pattern -> pattern
  | Integer _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a float"

(* A float that typing gave [format]; one of the other format is a typing
   or elaboration mistake.  Float_arithmetic checks its own operands, so
   only the primitives that read a pattern elsewhere check here. *)
let float_at span format value =
  let pattern = float_of span value in
  if Float_pattern.format pattern <> format then
    Internal_error.at span "Eval: a float of the other format";
  pattern

let char_of span (value : Value.t) =
  match value with
  | Char c -> c
  | Integer _ | Float _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a char"

let string_of span (value : Value.t) =
  match value with
  | String { bits; home } -> (bits, home)
  | Integer _ | Float _ | Char _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a string"

let bit_string_of span (value : Value.t) =
  match value with
  | Bit_string { bits; home } -> (bits, home)
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ ->
      not_a span "a bytes or bits value"

(* The cell a ref value names. *)
let cell_of span (value : Value.t) =
  match value with
  | Ref cell -> cell
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a ref"

(* The locations an array value names. *)
let slots_of span (value : Value.t) =
  match value with
  | Array array -> array.slots
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "an array"

let elements_of span (value : Value.t) =
  match value with
  | Vector { elements; _ } -> elements
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a vector"

(* An [int] index or length as a host integer; typing gave it [int], so
   it fits one. *)
let int_of span value =
  match Exact.to_small_int (integer_of span value) with
  | Some n -> n
  | None -> Internal_error.at span "Eval: an int outside the host's integers"

(* [index] when it lies inside [length] elements; else the [Bounds] fault
   of SML's [Subscript]. *)
let checked_index span ~length index =
  let index = int_of span index in
  if index < 0 || index >= length then stop_at span (Fault Bounds) else index

(* A new object of [length] elements, which first takes a step per element, so
   the step bound limits an allocation before it is made; [Bounds] for a
   negative length, where SML raises [Size]. *)
let checked_length run span length =
  let length = int_of span length in
  if length < 0 then stop_at span (Fault Bounds);
  charge run span length;
  length

(* What a value names a process by; then the address of a process, the address
   of the process whose mailbox a value is, and where a send goes. *)
let process_name_of span (value : Value.t) =
  match value with
  | Process name -> name
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a process address, a service or a mailbox"

let address_of span value =
  match process_name_of span value with
  | Address address -> address
  | Class _ | Mailbox _ | Device _ | Reply_target _ -> not_a span "a process address"

let own_address_of span value =
  match process_name_of span value with
  | Mailbox address -> address
  | Class _ | Address _ | Device _ | Reply_target _ -> not_a span "a mailbox"

let destination_of span value : Eval_types.destination =
  match process_name_of span value with
  | Address address -> To_process address
  | Class { class_name } -> To_service { class_name }
  | Mailbox _ | Device _ | Reply_target _ -> not_a span "a process address or a service"

(* The constructor of a value of [bool] or of a nullary enum. *)
let nullary_of span (value : Value.t) =
  match value with
  | Constructed { con; arg = None; _ } -> con
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a constructor without an argument"

let is_unit span (value : Value.t) =
  match value with
  | Record fields when Iarray.length fields = 0 -> true
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "unit"

(* The order of two texts, by their bytes, unsigned: a step for each byte
   the comparison may read, taken before it reads any. *)
let compare_texts run span a b =
  let a = fst (string_of span a) and b = fst (string_of span b) in
  charge run span (min (Bit_string.length a) (Bit_string.length b) / 8);
  Bit_string.compare_bytes a b

(* Texts of two sizes are told apart unread. *)
let equal_texts run span a b =
  Bit_string.length (fst (string_of span a)) = Bit_string.length (fst (string_of span b))
  && compare_texts run span a b = 0

(* [unit]'s one value is equal to itself; an enumeration's values ([bool],
   a nullary enum) are equal when they are the same constructor. *)
let equal run span (at : Primitive.equality_type) a b =
  match at with
  | Equal_integer _ -> Exact.equal (integer_of span a) (integer_of span b)
  | Equal_char ->
      Source_text.compare_character (char_of span a) (char_of span b) = 0
  | Equal_string -> equal_texts run span a b
  | Equal_unit -> is_unit span a && is_unit span b
  | Equal_constructor ->
      Constructor.equal (nullary_of span a) (nullary_of span b)
  | Equal_address -> address_of span a = address_of span b

let integer_result span (result : (Exact.t, Integer_arithmetic.fault) result) =
  match result with
  | Ok n -> Value.Integer n
  | Error (fault : Integer_arithmetic.fault) ->
      let fault : Eval_types.fault =
        match fault with
        | Overflow -> Overflow
        | Divide_by_zero -> Divide_by_zero
      in
      stop_at span (Fault fault)

let arithmetic span (at : Primitive.number) operation a b =
  match at with
  | Integer_number integer ->
      integer_result span
        (Integer_arithmetic.arithmetic integer operation (integer_of span a)
           (integer_of span b))
  | Float_number format ->
      Float
        (Float_arithmetic.arithmetic format operation (float_of span a)
           (float_of span b))

let ring : Primitive.ring -> Infix.arithmetic = function
  | Add -> Add
  | Subtract -> Subtract
  | Multiply -> Multiply

let division : Primitive.division -> Infix.arithmetic = function
  | Floor_divide -> Floor_divide
  | Floor_modulo -> Floor_modulo

(* [ordering] holds of two totally ordered values whose [compare] gave
   [comparison]. *)
let holds_for_comparison (ordering : Infix.ordering) comparison =
  match ordering with
  | Less_than -> comparison < 0
  | Greater_than -> comparison > 0
  | Less_or_equal -> comparison <= 0
  | Greater_or_equal -> comparison >= 0

(* Integers, characters and texts are totally ordered; floats are not, as a NaN
   is unordered with everything (Float_arithmetic.holds). *)
let ordered run span ordering (at : Primitive.ordered) a b =
  match at with
  | Ordered_number (Integer_number _) ->
      holds_for_comparison ordering
        (Exact.compare (integer_of span a) (integer_of span b))
  | Ordered_char ->
      holds_for_comparison ordering
        (Source_text.compare_character (char_of span a) (char_of span b))
  | Ordered_string -> holds_for_comparison ordering (compare_texts run span a b)
  | Ordered_number (Float_number format) ->
      Float_arithmetic.holds format ordering (float_of span a)
        (float_of span b)

(* SMLMicro's operators at the operand type typing decided. *)
let operator_result run span (operator : Primitive.operator) arg =
  let a, b = operands span arg in
  match operator with
  | Ring { operation; at } -> arithmetic span at (ring operation) a b
  | Float_divide format ->
      arithmetic span (Float_number format) Float_divide a b
  | Integer_division { operation; at } ->
      arithmetic span (Integer_number at) (division operation) a b
  | Ordering { ordering; at } -> bool (ordered run span ordering at a b)
  | Equality { equality = Equal_to; at } -> bool (equal run span at a b)
  | Equality { equality = Not_equal_to; at } -> bool (not (equal run span at a b))

(* Primitives: the value of each, and whether build-time evaluation may run
   it, by total matches over the closed set. *)

(* Whether build-time evaluation may run a primitive: it [Runs], or it
   creates, reads or updates [State], the operation named for SMLMicro's
   diagnostic. *)
type build_time = Runs | State of string | No_value

(* What may run at build time: every primitive that [Runs] computes its
   result from its operands alone, or faults, the evaluator's own vector
   primitives included; those over refs and arrays create, read or
   update state, which a top-level value may not hold or depend on.  The
   operations only a primitive's body reaches have [No_value]: the reference
   semantics has no array with an element that holds no value yet, and no
   byte string whose bytes are not all written, so applying
   one, at build time or at run time, is a defect of the compiler. *)
let at_build_time : Primitive.t -> build_time = function
  | Overloaded (Operator _ | Negate _ | Absolute _) | Service _ -> Runs
  | Named
      ( Quotient _ | Remainder _ | Bitwise _ | Complement _ | Shift _
      | Convert _ | Char_to_u8 | U8_to_char | Bounds_fault | Overflow_fault | Unreachable_fault
      | Float_equal _ | Float_to_bits _ | Float_of_bits _ | Float_convert _
      | Integer_to_float _ | Float_to_integer _ | Vector_from_list
      | Vector_from_list_in | Vector_tabulate | Vector_tabulate_in | Vector_concat | Vector_sub
      | Vector_length | String_to_bytes | String_of_bytes | Strings_to_bytes
      | String_same_place | Bytes_length | Bytes_read _ | Bytes_slice | Bytes_to_bits | Bits_length | Bits_sub
      | Bits_read _ | Bits_slice | String_append
      | Bytes_limit | Object_too_large_fault
      | Bytes_concat | Bytes_concat_in | Bytes_concat_with
      | Bytes_from_list | Bytes_from_chars | Bytes_from_words
      | Bytes_copy_heap | Bytes_copy_in ) ->
      Runs
  | Named (Process_send | Service_send) -> State "sending a message"
  | Named (Process_receive _) -> State "receiving a message"
  | Named Time_due -> State "reading the clock"
  | Named Process_sleep -> State "a sleep"
  | Named (Process_send_after | Process_send_every) -> State "registering a timer"
  | Named Process_cancel -> State "canceling a timer"
  | Named (Device_operation _) -> State "an operation of a device"
  | Named Process_watch -> State "watching a device"
  | Named Reply_expect -> State "opening a reply target"
  | Named Reply_send -> State "sending a reply"
  | Named Reply_cancel -> State "canceling a reply target"
  | Named (Process_self | Service_whereis) -> State "asking for the address of a process"
  | Named Deref -> State "reading a ref"
  | Named Assign -> State "updating a ref"
  | Named
      ( Array_make | Array_new_in | Array_try_new_in | Array_from_list
      | Array_tabulate ) ->
      State "creating an array"
  | Named Array_sub -> State "reading an array"
  | Named Array_update -> State "updating an array"
  | Named Array_length -> State "reading an array's length"
  | Named
      ( Array_zeroed | Array_zeroed_in | Freeze | Bytes_reserve | Bytes_reserve_in | Bytes_copy
      | Bytes_put_u8 | Bytes_put_char | Bytes_put_last _ | Bytes_seal | Bytes_seal_in ) ->
      No_value

(* [~] or [abs] at its number type: the integer operation, which may
   fault, or the float one, a bit operation on the pattern. *)
let sign_operation span (at : Primitive.number) arg integer_operation
    float_operation =
  match at with
  | Integer_number integer ->
      integer_result span (integer_operation integer (integer_of span arg))
  | Float_number format ->
      Value.Float (float_operation format (float_of span arg))

let overload_result run span (overload : Primitive.overload) arg =
  match overload with
  | Operator operator -> operator_result run span operator arg
  | Negate at ->
      sign_operation span at arg Integer_arithmetic.negate
        Float_arithmetic.negate
  | Absolute at ->
      sign_operation span at arg Integer_arithmetic.absolute
        Float_arithmetic.absolute

let integer_pair span arg =
  let a, b = operands span arg in
  (integer_of span a, integer_of span b)

let option_value run (content : Value.t option) : Value.t =
  match content with
  | Some value ->
      Constructed
        { con = Constructor.some;
          arg = Some value;
          stamp = stamp run;
          origin = object_origin run Value.Global [ value ] }
  | None -> none

(* SMLMicro's conversion naming rule: a value that does not fit the
   target type faults with [Overflow], is [NONE], or keeps its low
   bits. *)
let conversion run span (into : Types.integer) (misfit : Primitive.misfit) n =
  let fits = Integer_arithmetic.fits into n in
  match misfit with
  | Fault_overflow ->
      if fits then Value.Integer n else stop_at span (Fault Overflow)
  | None_option -> option_value run (if fits then Some (Integer n) else None)
  | Keep_low_bits -> Integer (Integer_arithmetic.truncate into n)

(* The region a region argument names. *)
let region_of span : Value.t -> Value.region = function
  | Region region -> region
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
  | Array _ | Vector _ | Function _ | Process _ | Writer _ | Bit_string _ ->
      not_a span "a region"

(* Where a build's first failure stops the program. *)
let failed_build span ({ fault; at } : Bit_build.failure) =
  stop_at (Option.value at ~default:span) (Fault fault)

let writer_of span : Value.t -> Writer.t = function
  | Writer { writer; home = _ } -> writer
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _ | Ref _
  | Array _ | Vector _ | Function _ | Process _ | Region _ | Bit_string _ ->
      not_a span "a writer"

(* [Array.newIn (r, n, x)]: an array of [n] elements, each [x], placed in
   region [r], which a value of it reaches as a ref placed there does. *)
let region_array run span arg : Value.t =
  match Iarray.to_list (record_fields span arg) with
  | [ region; length; initial ] ->
      let region = region_of span region in
      let length = checked_length run span length in
      Array
        {
          slots = Array.make length (stored span Array_slot initial);
          home = Local region;
        }
  | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> not_a span "a triple"

(* [Vector.fromList] and [Vector.fromListIn]: the list's elements, in
   order, in a vector placed at [home]. *)
let vector_of_list run span home list : Value.t =
  charge run span (list_length span list);
  let elements = list_elements span list in
  Vector
    {
      elements = Iarray.of_list (List.map (stored span Vector_element) elements);
      stamp = stamp run;
      home;
    }

(* [Vector.concat]: the elements of each vector of [list], in order. *)
let concatenated_vectors run span list : Value.t =
  charge run span (list_length span list);
  let parts = List.map (elements_of span) (list_elements span list) in
  List.iter (fun part -> charge run span (Iarray.length part)) parts;
  Vector { elements = Iarray.concat parts; stamp = stamp run; home = Global }

(* [Vector.tabulate] and [Vector.tabulateIn]: [f] applied to each index
   in increasing order, in a vector placed at [home]; a negative length
   faults before [f] is applied. *)
let tabulated_vector run ~apply span home length f : Value.t =
  let length = checked_length run span length in
  let element i = stored span Vector_element (apply f (Value.Integer (Exact.of_int i))) in
  Vector { elements = Iarray.init length element; stamp = stamp run; home }

let byte_length bits = Bit_string.length bits / 8

(* The bytes of [parts], one after another, in a value of their own.  A
   step for each byte, taken before the value is made. *)
let joined_bytes run span parts =
  charge run span (List.fold_left (fun total part -> total + byte_length part) 0 parts);
  Bit_string.of_bytes (String.concat "" (List.map Bit_string.bytes parts))

(* [Bytes.concatHeap] and [Bytes.concatIn]: the parts of [list] joined in
   list order, in a value placed at [home].  A step per part and one per
   byte. *)
let concatenated_bytes run span home list : Value.t =
  charge run span (list_length span list);
  let parts = List.map (fun part -> fst (bit_string_of span part)) (list_elements span list) in
  Bit_string { bits = joined_bytes run span parts; home }

(* The bytes of a value, in a value of their own: a step a byte. *)
let copied_bytes run span value = joined_bytes run span [ fst (bit_string_of span value) ]

(* A heap value of the bytes that [byte] gives of a list's elements: a step
   an element. *)
let bytes_of_list run span ~byte list : Value.t =
  charge run span (list_length span list);
  let text = Buffer.create 16 in
  List.iter (fun value -> Buffer.add_uint8 text (byte value)) (list_elements span list);
  Bit_string { bits = Bit_string.of_bytes (Buffer.contents text); home = Global }

(* The [count] bits, as an unsigned integer, from an index of a value
   whose elements are [unit] bits each: the pair [arg]. *)
let read_bits span arg ~unit ~count =
  let value, index = operands span arg in
  let bits, _ = bit_string_of span value in
  let at = checked_index span ~length:(((Bit_string.length bits - count) / unit) + 1) index in
  Bit_string.unsigned bits ~at:(unit * at) ~count

(* The view of the elements, of [unit] bits each, that the triple [arg]
   names: a value, an index and a count. *)
let slice_bits span arg ~unit : Value.t =
  match Iarray.to_list (record_fields span arg) with
  | [ value; start; count ] ->
      let bits, home = bit_string_of span value in
      let size = Bit_string.length bits / unit in
      let at = checked_index span ~length:(size + 1) start in
      let count = checked_index span ~length:(size - at + 1) count in
      Bit_string
        { bits = Bit_string.sub bits ~at:(unit * at) ~length:(unit * count); home }
  | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> not_a span "a triple"

(* A constructed value of the operations below.  It reaches what its payload
   does, as one that the program constructs. *)
let constructed run con arg : Value.t =
  Constructed
    { con; arg; stamp = stamp run; origin = object_origin run Global (Option.to_list arg) }

let refusal_name : Eval_types.refusal -> string = function
  | Full -> "Full"
  | Closed -> "Closed"
  | Too_large -> "TooLarge"

let constructor_named span datatype name =
  match
    List.find_opt
      (fun (con : Constructor.t) -> String.equal con.name name)
      (Constructor.of_datatype datatype)
  with
  | Some con -> con
  | None -> Internal_error.at span "Eval: a refusal that its datatype has no constructor for"

let send_error_constructor span refusal =
  constructor_named span Types.send_error_datatype (refusal_name refusal)

let reply_error_constructor span refusal =
  constructor_named span Types.reply_error_datatype (refusal_name refusal)

let build_error_constructor span (refusal : Writer.refusal) =
  constructor_named span Types.build_error_datatype
    (match refusal with Too_large -> "TooLarge" | Full -> "Full")

(* The codec and the message type of the process that runs. *)
let process_of run span =
  match run.running with
  | App_process { app = _; codec; messages } -> (codec, messages)
  | Build_time | Program_entry ->
      Internal_error.at span "Eval: an operation on processes outside a process"

(* The result of a send, whose error [error] gives of a refusal. *)
let outcome_value run error : Eval_types.send_outcome -> Value.t = function
  | Ok () -> constructed run Constructor.ok (Some unit)
  | Error refusal ->
      constructed run Constructor.err (Some (constructed run (error refusal) None))

let send run span destination message =
  ignore (process_of run span : Message_codec.t * Types.t option);
  outcome_value run (send_error_constructor span) (Effect.perform (Send { destination; message }))

let number n : Value.t = Integer (Exact.of_int n)

(* Where [item] came from.  The app is the only one that a run has, so it sent
   every message that is no firing.  The parts stand in label order. *)
let origin_of run ~app (item : Mailbox.item) =
  let of_kind (kind : Isa.origin_kind) parts =
    constructed run (Constructor.of_origin_kind kind) (Some (tuple (List.map number parts)))
  in
  match item with
  | Message _ -> of_kind Origin_kind_peer [ app ]
  | Firing { token; missed; bytes = _ } -> of_kind Origin_kind_timer [ missed; token ]
  | Answer { token; bytes = _ } -> of_kind Origin_kind_reply [ token ]
  | Signal { token; bytes = _ } -> of_kind Origin_kind_device [ token ]

(* The message at the head of the mailbox, made of its bytes at [home].  The
   mailbox is that of the process that runs, the only one it has a value of.
   Its byte strings and vectors reach [home].  A constructed value reaches it
   through them alone: whether a datatype has an object of its own is the
   compiler's choice of layout, and a value without one may outlive the
   region. *)
let receive_by run span home ~origin ~deadline ~closes mailbox =
  ignore (own_address_of span mailbox : Value.address);
  match run.running with
  | Build_time | Program_entry | App_process { messages = None; _ } ->
      Internal_error.at span "Eval: a receive in a process without a mailbox"
  | App_process { app; codec; messages = Some messages } ->
      let builder : Message_codec.builder =
        { construct = constructed run; stamp = (fun () -> stamp run); home }
      in
      let received (item : Mailbox.item) : Value.t =
        let bytes =
          match item with
          | Message bytes
          | Firing { bytes; _ }
          | Answer { bytes; _ }
          | Signal { bytes; _ } ->
              bytes
        in
        let message = Message_codec.decode codec builder messages bytes in
        if origin then tuple [ message; origin_of run ~app item ] else message
      in
      Option.map received (Effect.perform (Receive { deadline; closes }))

let receive run span home ~origin mailbox =
  match receive_by run span home ~origin ~deadline:None ~closes:None mailbox with
  | Some message -> message
  | None -> Internal_error.at span "Eval: a receive without a deadline that gave up"

let device_place span device =
  match process_name_of span device with
  | Device place -> place
  | Class _ | Address _ | Mailbox _ | Reply_target _ -> not_a span "a device"

(* [scalar_arguments span scalars operands]: what the operands of the types
   [scalars] cross as, and the operands behind them. *)
let rec scalar_arguments span (scalars : Device_kind.scalar list) operands =
  match (scalars, operands) with
  | [], rest -> ([], rest)
  | scalar :: scalars, operand :: operands ->
      let word =
        match scalar with
        | Bool -> Exact.of_int (Bool.to_int (truth span operand))
        | Integer _ -> integer_of span operand
      in
      let words, rest = scalar_arguments span scalars operands in
      (word :: words, rest)
  | _ :: _, [] -> not_a span "the arguments of an operation"

let integers = List.map (fun answer : Value.t -> Integer answer)

(* The callback of a scope, applied to what the driver lent, and what its
   result gives the driver.  Of a take's result the driver gets nothing, so
   only a count is judged here. *)
let lent_to run ~apply span (call : Device_kind.call) (lent : Eval_types.lent) callback :
    Value.t * Eval_types.commit =
  let applied lend =
    within_region run span
      (Lent_by { operation = Device_kind.spelled call })
      (fun region -> apply callback (lend (Value.Local region)))
  in
  let to_read bytes home : Value.t = Bit_string { bits = Bit_string.of_bytes bytes; home } in
  match (call.called.form, lent) with
  | Take, Bytes bytes -> (applied (to_read bytes), Took_whole)
  | Take_prefix, Bytes bytes -> (
      let returned = applied (to_read bytes) in
      match Exact.to_small_int (integer_of span returned) with
      | Some count when count >= 0 && count <= String.length bytes ->
          (returned, Took_prefix count)
      | Some _ | None -> stop_at span (Fault Bounds))
  | Fill, Room capacity ->
      let writer = Writer.make ~capacity in
      let returned = applied (fun home -> Writer { writer; home }) in
      let sent = succeeded span returned in
      (returned, if sent then Sent_bytes (Writer.contents writer) else Sent_nothing)
  | (Take | Take_prefix), Room _ | Fill, Bytes _ | Call, (Bytes _ | Room _) ->
      Internal_error.at span "Eval: an operation lent what another form is"

(* An operation that lends memory: a status, the word that a declining answer
   carries and what the callback returned.  A declined one has run no callback,
   and what stands for its result is never read. *)
let call_in_scope run ~apply span device (call : Device_kind.call) arguments callback : Value.t =
  let parts ~status ~word returned = tuple (integers [ status; word ] @ [ returned ]) in
  match Effect.perform (Open_scope { device; call; arguments }) with
  | Declined [ status ] -> parts ~status ~word:Exact.zero unit
  | Declined [ status; word ] -> parts ~status ~word unit
  | Declined _ -> Internal_error.at span "Eval: an opening declined in no one or two parts"
  | Lent lent ->
      let returned, commit = lent_to run ~apply span call lent callback in
      Effect.perform (Close_scope { device; call; commit });
      parts ~status:Exact.zero ~word:Exact.zero returned

(* A device's operation, its answer the schedule's. *)
let call_device run ~apply span (call : Device_kind.call) arg : Value.t =
  let { called; _ } : Device_kind.call = call in
  match run.running with
  | Build_time | Program_entry -> stop_at span (Unsupported Device_outside_app)
  | App_process _ -> (
      let operands =
        if Device_kind.is_call call && called.arguments = [] then [ arg ]
        else Iarray.to_list (record_of span arg)
      in
      match operands with
      | [] -> not_a span "a device and the arguments of an operation"
      | device :: operands -> (
          let device = device_place span device in
          match (called.form, scalar_arguments span called.arguments operands) with
          | Call, (arguments, []) -> (
              match Effect.perform (Call_device { device; call; arguments }) with
              | [ answer ] -> Integer answer
              | answers -> tuple (integers answers))
          | (Take | Take_prefix | Fill), (arguments, [ callback ]) ->
              call_in_scope run ~apply span device call arguments callback
          | (Call | Take | Take_prefix | Fill), _ -> not_a span "the operands of an operation"))

let instant_after run span microseconds =
  match run.running with
  | App_process _ -> number (Effect.perform (Make_instant { microseconds }))
  | Build_time | Program_entry -> stop_at span (Unsupported Clock_outside_app)

let sleep_past run span instant =
  match run.running with
  | App_process _ ->
      Effect.perform (Sleep_past { instant = Logical_time.of_word instant });
      tuple []
  | Build_time | Program_entry -> stop_at span (Unsupported Clock_outside_app)

let register run span ~repeats arg : Value.t =
  ignore (process_of run span : Message_codec.t * Types.t option);
  match Iarray.to_list (record_fields span arg) with
  | [ mailbox; microseconds; message ] ->
      ignore (own_address_of span mailbox : Value.address);
      let microseconds = integer_of span microseconds in
      number (Effect.perform (Register { microseconds; repeats; message }))
  | _ -> not_a span "a triple"

let watch run span arg : Value.t =
  ignore (process_of run span : Message_codec.t * Types.t option);
  match Iarray.to_list (record_fields span arg) with
  | [ device; mailbox; message ] ->
      ignore (own_address_of span mailbox : Value.address);
      number (Effect.perform (Watch { device = device_place span device; message }))
  | _ -> not_a span "a triple"

let token_of span value =
  match Exact.to_small_int (integer_of span value) with
  | Some token -> token
  | None -> not_a span "a token"

let cancel run span token =
  ignore (process_of run span : Message_codec.t * Types.t option);
  Effect.perform (Cancel (token_of span token))

(* The parts of the record stand in label order. *)
let expect run span mailbox =
  ignore (process_of run span : Message_codec.t * Types.t option);
  ignore (own_address_of span mailbox : Value.address);
  let token, address = Effect.perform Expect in
  tuple [ Process (Reply_target address); number token ]

let reply run span arg =
  ignore (process_of run span : Message_codec.t * Types.t option);
  let target, message = operands span arg in
  match process_name_of span target with
  | Reply_target target ->
      outcome_value run (reply_error_constructor span) (Effect.perform (Reply { target; message }))
  | Class _ | Address _ | Mailbox _ | Device _ -> not_a span "a reply address"

let whereis run span service =
  ignore (process_of run span : Message_codec.t * Types.t option);
  match destination_of span service with
  | To_process _ -> not_a span "a service"
  | To_service { class_name } ->
      let found = Effect.perform (Look_up { class_name }) in
      option_value run (Option.map (fun address : Value.t -> Process (Address address)) found)

(* A named primitive's value.  [apply f x] applies a function value, for
   the primitives that take a function, [Vector.tabulate],
   [Vector.tabulateIn] and [Array.tabulate]; a primitive
   over elements takes a step per element ([checked_length]). *)
let named_result run ~apply span (named : Primitive.named) arg : Value.t =
  match named with
  | Quotient at ->
      let a, b = integer_pair span arg in
      integer_result span (Integer_arithmetic.quotient at a b)
  | Remainder at ->
      let a, b = integer_pair span arg in
      integer_result span (Integer_arithmetic.remainder at a b)
  | Bitwise { operation; at } ->
      let a, b = integer_pair span arg in
      Integer (Integer_arithmetic.bitwise at operation a b)
  | Complement at ->
      Integer (Integer_arithmetic.complement at (integer_of span arg))
  | Shift { shift; at } ->
      let a, count = integer_pair span arg in
      Integer (Integer_arithmetic.shift at shift a count)
  | Convert { into; misfit; from = _ } ->
      conversion run span into misfit (integer_of span arg)
  | Char_to_u8 ->
      Integer (Exact.of_int (Source_text.ordinal (char_of span arg)))
  | U8_to_char -> (
      match
        Option.bind
          (Exact.to_small_int (integer_of span arg))
          Source_text.of_ordinal
      with
      | Some c -> Char c
      | None -> Internal_error.at span "Eval: a u8 outside 0 to 255")
  | Bounds_fault -> stop_at span (Fault Bounds)
  | Overflow_fault -> stop_at span (Fault Overflow)
  | Unreachable_fault -> stop_at span (Fault Unreachable)
  | Object_too_large_fault -> stop_at span (Fault Object_too_large)
  | Deref -> ((cell_of span arg).contents :> Value.t)
  | Assign ->
      let target, value = operands span arg in
      let cell = cell_of span target in
      cell.contents <- stored span Ref_contents value;
      unit
  | Array_make ->
      let length, initial = operands span arg in
      let length = checked_length run span length in
      Array
        { slots = Array.make length (stored span Array_slot initial); home = Global }
  | Array_new_in -> region_array run span arg
  | Array_try_new_in ->
      (* The evaluator has no resource limits, so the checked form always
         finds room. *)
      option_value run (Some (region_array run span arg))
  | Array_from_list ->
      charge run span (list_length span arg);
      let elements = list_elements span arg in
      Array
        {
          slots = Array.of_list (List.map (stored span Array_slot) elements);
          home = Global;
        }
  | Array_tabulate ->
      let length, f = operands span arg in
      let length = checked_length run span length in
      let element i =
        stored span Array_slot (apply f (Value.Integer (Exact.of_int i)))
      in
      Array { slots = Array.init length element; home = Global }
  | Array_sub ->
      let array, index = operands span arg in
      let slots = slots_of span array in
      (slots.(checked_index span ~length:(Array.length slots) index) :> Value.t)
  | Array_update -> (
      match Iarray.to_list (record_fields span arg) with
      | [ array; index; value ] ->
          let slots = slots_of span array in
          let at = checked_index span ~length:(Array.length slots) index in
          slots.(at) <- stored span Array_slot value;
          unit
      | _ -> not_a span "a triple")
  | Array_length -> Integer (Exact.of_int (Array.length (slots_of span arg)))
  | Array_zeroed | Array_zeroed_in | Freeze | Bytes_reserve | Bytes_reserve_in | Bytes_copy
  | Bytes_put_u8 | Bytes_put_char | Bytes_put_last _ | Bytes_seal | Bytes_seal_in ->
      Internal_error.at span "Eval: a body-only primitive past primitive_result"
  | Process_send | Service_send ->
      let destination, message = operands span arg in
      send run span (destination_of span destination) message
  | Process_receive { form = Waiting; origin } -> receive run span Global ~origin arg
  | Process_receive { form = Into_region; origin } ->
      let region, mailbox = operands span arg in
      receive run span (Local (region_of span region)) ~origin mailbox
  | Process_receive { form = Until_instant; origin } ->
      let mailbox, instant = operands span arg in
      let deadline = Some (Logical_time.of_word (integer_of span instant)) in
      option_value run (receive_by run span Global ~origin ~deadline ~closes:None mailbox)
  | Process_receive { form = Closing_target; origin } -> (
      match Iarray.to_list (record_fields span arg) with
      | [ mailbox; token; instant ] ->
          let deadline = Some (Logical_time.of_word (integer_of span instant)) in
          let closes = Some (token_of span token) in
          option_value run (receive_by run span Global ~origin ~deadline ~closes mailbox)
      | _ -> not_a span "a triple")
  | Time_due -> instant_after run span (integer_of span arg)
  | Process_sleep -> sleep_past run span (integer_of span arg)
  | Device_operation call -> call_device run ~apply span call arg
  | Process_watch -> watch run span arg
  | Process_send_after -> register run span ~repeats:false arg
  | Process_send_every -> register run span ~repeats:true arg
  | Process_cancel | Reply_cancel ->
      cancel run span arg;
      unit
  | Reply_expect -> expect run span arg
  | Reply_send -> reply run span arg
  | Process_self -> Process (Address (own_address_of span arg))
  | Service_whereis -> whereis run span arg
  | Bytes_limit -> Integer (Exact.of_int (Core_ir.string_bits_max / 8))
  | Bytes_concat -> concatenated_bytes run span Global arg
  | Bytes_concat_in ->
      let region, list = operands span arg in
      concatenated_bytes run span (Local (region_of span region)) list
  | Bytes_from_list ->
      let byte value = Int64.to_int (Exact.low_bits (integer_of span value)) in
      bytes_of_list run span ~byte arg
  | Bytes_from_chars ->
      bytes_of_list run span ~byte:(fun c -> Source_text.ordinal (char_of span c)) arg
  | Bytes_concat_with ->
      let between, list = operands span arg in
      let parts = List.map (fun part -> fst (bit_string_of span part)) (list_elements span list) in
      charge run span (List.length parts);
      let between = fst (bit_string_of span between) in
      let parts =
        List.concat (List.mapi (fun i part -> if i = 0 then [ part ] else [ between; part ]) parts)
      in
      Bit_string { bits = joined_bytes run span parts; home = Global }
  | Bytes_from_words -> (
      match Iarray.to_list (record_fields span arg) with
      | count :: words ->
          let text = Buffer.create 24 in
          List.iter
            (fun word -> Buffer.add_int64_be text (Exact.low_bits (integer_of span word)))
            words;
          let size = Buffer.length text in
          let count = checked_index span ~length:(size + 1) count in
          if count = 0 then stop_at span (Fault Bounds);
          Bit_string
            { bits = Bit_string.of_bytes (Buffer.sub text (size - count) count); home = Global }
      | [] -> not_a span "a tuple")
  | Bytes_copy_heap -> Bit_string { bits = copied_bytes run span arg; home = Global }
  | Bytes_copy_in ->
      let region, value = operands span arg in
      Bit_string { bits = copied_bytes run span value; home = Local (region_of span region) }
  | Vector_from_list -> vector_of_list run span Global arg
  | Vector_from_list_in -> (
      match Iarray.to_list (record_fields span arg) with
      | [ region; list ] -> vector_of_list run span (Local (region_of span region)) list
      | [] | [ _ ] | _ :: _ :: _ :: _ -> not_a span "a pair")
  | Vector_tabulate ->
      let length, f = operands span arg in
      tabulated_vector run ~apply span Global length f
  | Vector_tabulate_in -> (
      match Iarray.to_list (record_fields span arg) with
      | [ region; length; f ] ->
          tabulated_vector run ~apply span (Local (region_of span region)) length f
      | [] | [ _ ] | [ _; _ ] | _ :: _ :: _ :: _ :: _ -> not_a span "a triple")
  | Vector_concat -> concatenated_vectors run span arg
  | Vector_sub ->
      let vector, index = operands span arg in
      let elements = elements_of span vector in
      (Iarray.get elements
         (checked_index span ~length:(Iarray.length elements) index)
        :> Value.t)
  | Vector_length ->
      Integer (Exact.of_int (Iarray.length (elements_of span arg)))
  | String_to_bytes ->
      let bits, home = string_of span arg in
      Bit_string { bits; home }
  | String_of_bytes ->
      let bits, home = bit_string_of span arg in
      String { bits; home }
  | Strings_to_bytes ->
      charge run span (list_length span arg);
      let bytes text : Value.t =
        let bits, home = string_of span text in
        Bit_string { bits; home }
      in
      list_value run (List.map bytes (list_elements span arg))
  | String_same_place -> bool false
  | Bytes_length ->
      Integer (Exact.of_int (byte_length (fst (bit_string_of span arg))))
  | Bits_length -> Integer (Exact.of_int (Bit_string.length (fst (bit_string_of span arg))))
  | Bytes_read into -> Integer (read_bits span arg ~unit:8 ~count:(Types.integer_form into).bits)
  | Bits_read into -> Integer (read_bits span arg ~unit:1 ~count:(Types.integer_form into).bits)
  | Bits_sub -> bool (not (Exact.equal (read_bits span arg ~unit:1 ~count:1) Exact.zero))
  | Bytes_slice -> slice_bits span arg ~unit:8
  | Bits_slice -> slice_bits span arg ~unit:1
  | Bytes_to_bits -> arg
  | String_append ->
      let a, b = operands span arg in
      let parts = [ fst (string_of span a); fst (string_of span b) ] in
      String { bits = joined_bytes run span parts; home = Global }
  | Float_equal format ->
      let a, b = operands span arg in
      bool
        (Float_arithmetic.equal format (float_of span a) (float_of span b))
  | Float_to_bits format ->
      let pattern = float_at span format arg in
      Integer (Exact.of_unsigned_int64 (Float_pattern.bits pattern))
  | Float_of_bits format ->
      Float
        (Float_pattern.of_bits format (Exact.low_bits (integer_of span arg)))
  | Float_convert { from; into } ->
      Float (Float_arithmetic.convert ~from ~into (float_of span arg))
  | Integer_to_float { into; from = _ } ->
      Float (Float_rounding.of_integer into (integer_of span arg))
  | Float_to_integer { from; into; rounding } -> (
      (* A NaN, an infinity and a value that does not fit all
         fault with [Overflow]. *)
      match Float_rounding.to_integer rounding (float_at span from arg) with
      | Some n when Integer_arithmetic.fits into n -> Integer n
      | Some _ | None -> stop_at span (Fault Overflow))

let primitive_result run ~apply span (primitive : Primitive.t) arg =
  (match at_build_time primitive with
  | State operation when at_build run ->
      stop_at span (Unsupported (State_at_build_time operation))
  | No_value ->
      Internal_error.at span
        "Eval: a body-only primitive applied; the evaluator computes a \
         primitive itself and runs no body"
  | Runs | State _ -> ());
  match primitive with
  | Overloaded overload -> overload_result run span overload arg
  | Named named -> named_result run ~apply span named arg
  | Service _ -> not_a span "a function"

(* Patterns: [matches pat value scope] is [scope] with the binders of [pat]
   bound, when [value] matches it. *)

(* A literal pattern matches the value its literal denotes. *)
let literal_matches (pat : Typed_tree.pat) (literal : Typed_tree.literal) value =
  let span = pat.span in
  match literal with
  | Integer_value { value = n; at = _ } -> Exact.equal n (integer_of span value)
  | Char_value c -> Source_text.compare_character c (char_of span value) = 0
  | String_value text -> (
      let bits, _ = string_of span value in
      (* A text of another length is told apart unread, so the work is the
         literal's, whatever the value's length. *)
      Bit_string.length bits = 8 * Source_text.length text
      &&
      match Bit_string.to_text bits with
      | Some held -> Source_text.compare text held = 0
      | None -> Internal_error.at span "Eval: a string value that is not UTF-8")
  | Float_value _ -> not_a span "a literal"

(* A literal pattern counts its own step and, for a string, one more for
   each byte the comparison may read. *)
let literal_work (literal : Typed_tree.literal) =
  match literal with
  | String_value s -> Source_text.length s
  | Integer_value _ | Float_value _ | Char_value _ -> 0

(* Each pattern node matched counts a step. *)
let rec matches run (pat : Typed_tree.pat) (value : Value.t) scope =
  charge run pat.span 1;
  match pat.desc with
  | Pat_wildcard -> Some scope
  | Pat_bind var -> Some (Binder_map.add var value scope)
  | Pat_as { var; pat = inner } ->
      matches run inner value (Binder_map.add var value scope)
  | Pat_literal literal ->
      charge run pat.span (literal_work literal);
      if literal_matches pat literal value then Some scope else None
  | Pat_con { con; arg } -> constructor_matches run pat con arg value scope
  | Pat_tuple pats ->
      components_match run pat.span pats (record_fields pat.span value) 0 scope
  | Pat_record fields ->
      fields_match run pat.span fields (record_fields pat.span value) scope
  | Pat_list pats -> list_matches run pat.span pats value scope
  | Pat_bits pattern ->
      charge run pat.span (List.length pattern.fields);
      let bits, home = bit_string_of pat.span value in
      Bit_match.matches scope pattern ~home bits

and constructor_matches run pat con arg value scope =
  match (value : Value.t) with
  | Constructed { con = found; arg = found_arg; _ } ->
      if Constructor.equal con found then
        argument_matches run pat arg found_arg scope
      else None
  (* [ref p] matches what the cell holds now; [ref] is its type's one
     constructor, so the pattern is irrefutable but for [p]. *)
  | Ref cell when Constructor.equal con Constructor.ref_cell ->
      argument_matches run pat arg (Some (cell.contents :> Value.t)) scope
  | Integer _ | Float _ | Char _ | String _ | Record _
  | Ref _ | Array _ | Vector _ | Function _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a pat.span "constructed"

and argument_matches run pat arg found scope =
  match (arg, found) with
  | None, None -> Some scope
  | Some arg_pat, Some value -> matches run arg_pat value scope
  | None, Some _ | Some _, None ->
      Internal_error.at pat.span "Eval: a constructor with another argument"

(* A tuple pattern's components from [position] on. *)
and components_match run span pats fields position scope =
  match pats with
  | [] -> Some scope
  | pat :: rest ->
      Option.bind (matches run pat (field span fields position) scope)
        (fun scope ->
          components_match run span rest fields (position + 1) scope)

and fields_match run span
    (pats : (Typed_tree.position, Typed_tree.pat) Typed_tree.field list) fields
    scope =
  match pats with
  | [] -> Some scope
  | { label = position; value = pat } :: rest ->
      Option.bind
        (matches run pat (field span fields position) scope)
        (fields_match run span rest fields)

and list_matches run span pats value scope =
  match (pats, list_cell span value) with
  | [], Nil_cell -> Some scope
  | pat :: rest, Cons_cell { head; tail } ->
      Option.bind (matches run pat head scope) (fun scope ->
          list_matches run span rest tail scope)
  | [], Cons_cell _ | _ :: _, Nil_cell -> None

let rec params_match run span (params : Typed_tree.pat list) arguments scope =
  match (params, arguments) with
  | [], [] -> Some scope
  | pat :: params_rest, argument :: arguments_rest ->
      Option.bind (matches run pat argument scope) (fun scope ->
          params_match run span params_rest arguments_rest scope)
  | [], _ :: _ | _ :: _, [] ->
      Internal_error.at span "Eval: a clause with another number of parameters"

let lookup span var scope =
  match Binder_map.find_opt var scope with
  | Some value -> value
  | None -> Internal_error.at span "Eval: a variable bound nowhere"

let find_function span name (group : Typed_tree.function_binding list) =
  match
    List.find_opt
      (fun (f : Typed_tree.function_binding) -> Value_var.equal f.var name)
      group
  with
  | Some binding -> binding
  | None -> Internal_error.at span "Eval: a function missing from its group"

(* How many curried arguments a function of a group takes: its clauses'
   parameters, the same in every clause. *)
let arity span (binding : Typed_tree.function_binding) =
  match binding.clauses with
  | clause :: _ -> List.length clause.desc.params
  | [] -> Internal_error.at span "Eval: a function without a clause"

(* A [fun] group's functions bound in the scope around it; each, when
   applied, binds the group again, which makes them recursive.  It counts
   one step for each function it binds.  Each function's origin is what
   the members it reaches name. *)
let group_scope run span (group : Typed_tree.function_binding list) env =
  charge run span (List.length group);
  List.fold_left
    (fun scope (f : Typed_tree.function_binding) ->
      Binder_map.add
        f.var
        (Value.Function
           { func = Recursive { group; env; name = f.var; supplied = [] };
             stamp = stamp run;
             origin =
               closure_origin
                 run
                 Value.Global
                 (Member { group; name = f.var })
                 env })
        scope)
    env
    group

(* The walk: SML's dynamic semantics, one function per construct.  Each
   expression evaluated counts one step. *)

(* The arms of a parse form, with the binders each gives its body. *)
type arms = {
  used : Value_var.t option;
  on_done : Typed_tree.exp;
  need : Value_var.t option;
  on_need : Typed_tree.exp;
  reason : Value_var.t option;
  offset : Value_var.t option;
  on_bad : Typed_tree.exp;
}

let rec evaluate run depth env (exp : Typed_tree.exp) : Value.t =
  if depth > max_depth then stop_at exp.span Too_deep;
  charge run exp.span 1;
  match exp.desc with
  | Literal literal -> literal_value literal
  | Var var -> lookup exp.span var env
  | Con con -> constructor_value run con
  | Operation (Service { class_name }) -> Process (Class { class_name })
  | Operation ((Overloaded _ | Named _) as primitive) ->
      Function
        { func = Primitive_function primitive;
          stamp = stamp run;
          origin = Global }
  | Tuple exps -> tuple (evaluated run depth env exps)
  | Select { label = position; record } ->
      let fields =
        record_fields exp.span (evaluate run (depth + 1) env record)
      in
      field exp.span fields position
  | Record fields -> record_value run depth env fields
  | Sequence exps -> sequence run depth env exps
  | List exps -> list_value run (evaluated run depth env exps)
  | Let { decs; body } ->
      evaluate run depth (declarations run depth env decs) body
  | Apply { func; arg } -> application run depth env exp.span func arg
  | Andalso { left; right } -> conjunction run depth env left right
  | Orelse { left; right } -> disjunction run depth env left right
  | If { condition; consequent; alternative } ->
      conditional run depth env condition consequent alternative
  | While { condition; body } -> loop run depth env condition body
  | Case { subject; rules; written = _ } ->
      let value = evaluate run (depth + 1) env subject in
      choose_rule run depth env exp.span rules value
  | Fn rules -> closure run env Value.Global rules
  | Region_block { region; body; limit } ->
      region_block run depth env exp.span region limit body
  | At { exp = built; region } ->
      placed_object run depth env exp.span built region
  | Build { destination; segments } ->
      build run depth env exp.span destination segments
  | Parse
      { subject; layout; used; on_done; need; on_need; reason; offset; on_bad }
    ->
      let subject, home =
        bit_string_of subject.span (evaluate run (depth + 1) env subject)
      in
      let arms = { used; on_done; need; on_need; reason; offset; on_bad } in
      parse_form run depth env subject ~home layout arms

(* A closure of [fn rules] over [env], placed at [placed]. *)
and closure run env placed rules : Value.t =
  Function
    { func = Closure { rules; env };
      stamp = stamp run;
      origin = closure_origin run placed (Rules rules) env }

(* [region name limit n in body end]: [n] evaluated where the block
   stands, then a region of its own for this entry, bound to [name] in
   [body], and ended when [body] gives its value, which may reach no
   region that has ended, this one included.  The evaluator runs without
   resource limits, so the limit is evaluated for its effects and faults
   and its value bounds nothing here.  The body is not in tail position:
   the block must still be left. *)
and region_block run depth env span name limit body =
  if at_build run then stop_at span (Unsupported Regions);
  ignore (evaluate run (depth + 1) env limit : Value.t);
  within_region run span (Block name) (fun region ->
      evaluate run (depth + 1) (Binder_map.add name (Value.Region region) env) body)

(* [built at name]: the object [built] makes, placed in the region [name]
   names.  Typing admits only a [fn] or a constructor applied there, [ref]
   included; the argument is evaluated as it would be without [at], and
   only the object [built] makes itself is placed. *)
and placed_object run depth env span (built : Typed_tree.exp) name =
  let placed : Value.origin =
    match lookup span name env with
    | Region region -> Local region
    | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
    | Ref _ | Array _ | Vector _ | Function _ | Process _ | Writer _ | Bit_string _ ->
        not_a span "a region"
  in
  charge run built.span 1;
  match built.desc with
  | Fn rules -> closure run env placed rules
  | Apply { func = { desc = Con con; span = con_span; _ }; arg } ->
      charge run con_span 1;
      construct run built.span placed con (evaluate run (depth + 1) env arg)
  | Literal _ | Var _ | Con _ | Operation _ | Tuple _ | Select _ | Record _
  | Apply _
  | Sequence _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _
  | Case _ | Region_block _ | At _ | Build _ | Parse _ ->
      Internal_error.at built.span "Eval: `at` on an expression that builds no object"

(* A build: its destination, then its segments by Bit_build's three
   phases, each operand evaluated in turn; a fault stops at the segment
   that failed, or at the build for the value as a whole.  The value is
   placed where the destination says.  Writing the value is bulk work, one
   step for each byte, taken before the value is made. *)
and build run depth env span destination segments =
  let evaluate_and_write reserve =
    charge run span (List.length segments);
    Bit_build.build
      ~operand:(fun exp -> evaluate run (depth + 1) env exp)
      ~scope:env
      ~whole_bytes:(Build_form.whole_bytes destination)
      ~reserve:(fun length ->
        let room = reserve length in
        if Result.is_ok room then charge run span ((length + 7) / 8);
        room)
      segments
  in
  let placed (home : Value.origin) =
    match evaluate_and_write (fun _length -> Ok ()) with
    | Built bits -> Value.Bit_string { bits; home }
    | Refused () -> Internal_error.at span "Eval: a value refused without a writer"
    | Faulted failure -> failed_build span failure
  in
  match (destination : _ Build_form.destination) with
  | Bytes_in region | Bits_in region ->
      placed (Local (region_of region.span (evaluate run (depth + 1) env region)))
  | Bytes_heap -> placed Global
  | Writer writer -> (
      let writer = writer_of writer.span (evaluate run (depth + 1) env writer) in
      match
        evaluate_and_write (fun length ->
            Writer.room writer ~bytes:(length / 8))
      with
      | Built bits ->
          Writer.append writer bits;
          constructed run Constructor.ok (Some unit)
      | Refused refusal ->
          constructed run Constructor.err
            (Some (constructed run (build_error_constructor span refusal) None))
      | Faulted failure -> failed_build span failure)

(* [parse subject with <<layout>> of Done used => ... | Need k => ... |
   Bad (reason, offset) => ...]: the subject evaluated once, its layout
   read by Bit_match, and the arm of the outcome taken in tail position,
   with its binders; the layout's binders are in scope in [Done] only. *)
and parse_form run depth env subject ~home (layout : Typed_tree.pat) arms =
  let pattern =
    match layout.desc with
    | Pat_bits pattern -> pattern
    | Pat_wildcard | Pat_literal _ | Pat_bind _ | Pat_con _ | Pat_tuple _
    | Pat_record _ | Pat_list _ | Pat_as _ ->
        Internal_error.at layout.span "Eval: a parse layout"
  in
  charge run layout.span (List.length pattern.fields);
  let bind var value env =
    Option.fold var ~none:env ~some:(fun var -> Binder_map.add var value env)
  in
  let integer n = Value.Integer (Exact.of_int n) in
  match Bit_match.parse env pattern ~home subject with
  | Done { used; scope } ->
      evaluate run depth (bind arms.used (integer used) scope) arms.on_done
  | Need k ->
      evaluate run depth (bind arms.need (integer k) env) arms.on_need
  | Bad { reason; offset } ->
      let reason = constructor_value run (Constructor.of_parse_reason reason) in
      let env =
        bind arms.reason reason (bind arms.offset (integer offset) env)
      in
      evaluate run depth env arms.on_bad

and constructor_value run (con : Constructor.t) : Value.t =
  if con.has_argument then
    Function
      { func = Constructor_function con; stamp = stamp run; origin = Global }
  else Constructed { con; arg = None; stamp = stamp run; origin = Global }

(* Each expression, left to right, by a loop. *)
and evaluated run depth env exps =
  let rec gather (exps : Typed_tree.exp list) values =
    match exps with
    | [] -> List.rev values
    | exp :: rest -> gather rest (evaluate run (depth + 1) env exp :: values)
  in
  gather exps []

(* The fields in source order, which is the order of evaluation, each
   placed at its position.  A record expression has every field of its
   type, so the positions are [0] to [n - 1], each once (Decide). *)
and record_value run depth env fields =
  let slots = Array.make (List.length fields) unit in
  List.iter
    (fun ({ label = position; value = exp } :
           (Typed_tree.position, Typed_tree.exp) Typed_tree.field) ->
      slots.(position) <- evaluate run (depth + 1) env exp)
    fields;
  Record (Iarray.of_array slots)

and sequence run depth env exps =
  match exps with
  | [] -> Internal_error.unlocated "Eval: an empty sequence"
  | [ last ] -> evaluate run depth env last
  | exp :: rest ->
      let _ : Value.t = evaluate run (depth + 1) env exp in
      sequence run depth env rest

(* SML evaluates the function before its argument. *)
and application run depth env span func arg =
  let func_value = evaluate run (depth + 1) env func in
  let arg_value = evaluate run (depth + 1) env arg in
  match func_value with
  | Function { func; _ } -> apply_function run depth span func arg_value
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a function"

and conjunction run depth env left right =
  if truth left.span (evaluate run (depth + 1) env left) then
    evaluate run depth env right
  else bool false

and disjunction run depth env left right =
  if truth left.span (evaluate run (depth + 1) env left) then bool true
  else evaluate run depth env right

and conditional run depth env condition consequent alternative =
  if truth condition.span (evaluate run (depth + 1) env condition) then
    evaluate run depth env consequent
  else evaluate run depth env alternative

and loop run depth env condition body =
  if truth condition.span (evaluate run (depth + 1) env condition) then begin
    let _ : Value.t = evaluate run (depth + 1) env body in
    loop run depth env condition body
  end
  else unit

and apply_function run depth span (func : Value.func) arg =
  match func with
  | Closure { rules; env } -> choose_rule run depth env span rules arg
  | Recursive { group; env; name; supplied } ->
      apply_recursive run depth span ~group ~env ~name ~supplied arg
  | Constructor_function con -> construct run span Value.Global con arg
  | Primitive_function primitive ->
      (* A function a primitive applies (Vector.tabulate's) waits for its
         result, so it is evaluated one deeper. *)
      let apply (func : Value.t) arg =
        match func with
        | Function { func; _ } -> apply_function run (depth + 1) span func arg
        | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
        | Ref _ | Array _ | Vector _ | Process _ | Region _ | Writer _ | Bit_string _ ->
            not_a span "a function"
      in
      primitive_result run ~apply span primitive arg

(* [ref v] creates a new cell, which build-time evaluation refuses; every other
   constructor builds a value.  Either is placed at [placed].  What a cell
   holds reaches no region ([stored]), so it adds nothing to the cell's
   origin. *)
and construct run span placed con arg : Value.t =
  if Constructor.equal con Constructor.ref_cell then begin
    if at_build run then
      stop_at span (Unsupported (State_at_build_time "creating a ref"));
    Ref { contents = stored span Ref_contents arg; placed }
  end
  else
    Constructed
      { con;
        arg = Some arg;
        stamp = stamp run;
        origin = object_origin run placed [ arg ] }

(* A curried function collects its arguments, one step for each held and
   for each function of its group it looks through; with the last, its
   clauses are matched against all of them, in its group bound again. *)
and apply_recursive run depth span ~group ~env ~name ~supplied arg =
  charge run span (List.length supplied + List.length group);
  let binding = find_function span name group in
  let arity = arity span binding in
  charge run span arity;
  let arguments = supplied @ [ arg ] in
  if List.length arguments < arity then
    Function
      { func = Recursive { group; env; name; supplied = arguments };
        stamp = stamp run;
        origin =
          object_origin
            run
            (closure_origin run Value.Global (Member { group; name }) env)
            arguments }
  else
    choose_clause
      run
      depth
      (group_scope run span group env)
      span
      binding.clauses
      arguments

(* The first rule whose pattern matches, and then whose guard holds, wins:
   a guard runs only once its pattern has matched. *)
and choose_rule run depth env span (rules : Typed_tree.rule list) value =
  match rules with
  | [] -> Internal_error.at span "Eval: a value no rule matches"
  | rule :: rest -> (
      match matches run rule.pat value env with
      | Some scope when guard_holds run depth scope rule.guard ->
          evaluate run depth scope rule.body
      | Some _ | None -> choose_rule run depth env span rest value)

and guard_holds run depth scope (guard : Typed_tree.exp option) =
  match guard with
  | None -> true
  | Some guard -> truth guard.span (evaluate run (depth + 1) scope guard)

and choose_clause run depth env span clauses arguments =
  match clauses with
  | [] -> Internal_error.at span "Eval: arguments no clause matches"
  | (clause : Typed_tree.clause Ast.node) :: rest -> (
      match params_match run clause.span clause.desc.params arguments env with
      | Some scope when guard_holds run depth scope clause.desc.clause_guard ->
          evaluate run depth scope clause.desc.clause_body
      | Some _ | None -> choose_clause run depth env span rest arguments)

and declarations run depth env decs =
  List.fold_left (declaration run depth) env decs

(* Each declaration counts one step, and a [fun] group one for each of
   its functions. *)
and declaration run depth env (dec : Typed_tree.dec) =
  charge run dec.span 1;
  match dec.desc with
  | Val bindings -> value_bindings run depth env bindings
  | Fun { functions; _ } -> group_scope run dec.span functions env
  | Datatype _ -> env
  | Local { hidden; visible } ->
      declarations run depth (declarations run depth env hidden) visible

(* [val p1 = e1 and p2 = e2]: each definition in the scope before the
   declaration, left to right, its pattern bound in the scope after. *)
and value_bindings run depth env bindings =
  List.fold_left (bind_value run depth env) env bindings

and bind_value run depth env scope (binding : Typed_tree.val_binding) =
  let value = evaluate run (depth + 1) env binding.definition in
  match matches run binding.pattern value scope with
  | Some bound -> bound
  | None ->
      Internal_error.at binding.pattern.span "Eval: a val pattern that fails"

(* The entry. *)

(* What the top-level declarations bound: the scope they leave, which
   holds every binder of the top level and nothing else (a [let]'s
   binders and a function's parameters live in scopes of their own),
   hidden parts of [local]s included, in the map's order. *)
let bound scope =
  List.map
    (fun (var, value) : binding -> { var; value })
    (Binder_map.bindings scope)

let rec top_level run env decs : outcome =
  match decs with
  | [] ->
      { bindings = bound env;
        stopped = None;
        steps = steps run;
        stamps_drawn = run.stamps.next_stamp;
        entry = None }
  | (dec : Typed_tree.dec) :: rest -> (
      match declaration run 0 env dec with
      | exception Stop_at { stop; at } ->
          { bindings = bound env;
            stopped = Some { stop; at; declaration = dec.span };
            steps = steps run;
            stamps_drawn = run.stamps.next_stamp;
            entry = None }
      | scope -> top_level run scope rest)

let function_of span (value : Value.t) =
  match value with
  | Function { func; _ } -> func
  | Integer _ | Float _ | Char _ | String _ | Record _ | Constructed _
  | Ref _ | Array _ | Vector _ | Process _ | Region _ | Writer _ | Bit_string _ ->
      not_a span "a function"

(* [entry ()], or the entry applied to the writer that the caller lends for
   as long as it runs, as the program runs it, on its own budget of [step_bound]
   steps, stopping at the binder's span when what it names is not a
   function. *)
let run_entry stamps step_bound writer ({ var; value } : binding) =
  let span = Value_var.span var in
  let run = start Program_entry stamps step_bound in
  let argument : Value.t =
    match writer with
    | None -> unit
    | Some writer ->
        Writer
          { writer; home = Local { scope = Block var; entered = stamp run; ended = false } }
  in
  match apply_function run 0 span (function_of span value) argument with
  | result -> Ok result
  | exception Stop_at { stop; at } ->
      Error ({ stop; at; declaration = span } : stopped)

let program ?(step_bound = step_bound) ?entry ?writer typed =
  let stamps = { next_stamp = first_drawn_stamp } in
  let outcome =
    top_level (start Build_time stamps step_bound) Binder_map.empty typed
  in
  match (entry, outcome.stopped) with
  | None, _ | Some _, Some _ -> outcome
  | Some var, None -> (
      match
        List.find_opt
          (fun (binding : binding) -> Value_var.equal binding.var var)
          outcome.bindings
      with
      | Some binding ->
          { outcome with entry = Some (run_entry stamps step_bound writer binding) }
      | None ->
          invalid_arg
            ("Eval.program: the entry " ^ Value_var.name var
           ^ " is not a top-level binder"))

let abandoned rest =
  match Effect.Deep.discontinue rest Abandoned with
  | (_ : Eval_types.process) ->
      Internal_error.unlocated "Eval: an abandoned process that goes on"
  | exception Abandoned -> ()

(* What a process does next: [body ()] up to the first effect it performs, its
   end or its stop. *)
let progress body : Eval_types.process =
  Effect.Deep.match_with body ()
    { retc = Fun.id;
      exnc = raise;
      effc =
        (fun (type answer) (performed : answer Effect.t) ->
          match performed with
          | Send { destination; message } ->
              Some
                (fun (rest : (answer, Eval_types.process) Effect.Deep.continuation) ->
                  Eval_types.Sends
                    { destination;
                      message;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Receive { deadline; closes } ->
              Some
                (fun rest ->
                  Eval_types.Receives
                    { deadline;
                      closes;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Make_instant { microseconds } ->
              Some
                (fun rest ->
                  Eval_types.Makes_instant
                    { microseconds;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Sleep_past { instant } ->
              Some
                (fun rest ->
                  Eval_types.Sleeps_past
                    { instant;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Call_device { device; call; arguments } ->
              Some
                (fun rest ->
                  Eval_types.Calls_device
                    { device;
                      call;
                      arguments;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Open_scope { device; call; arguments } ->
              Some
                (fun rest ->
                  Eval_types.Opens_scope
                    { device;
                      call;
                      arguments;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Close_scope { device; call; commit } ->
              Some
                (fun rest ->
                  Eval_types.Closes_scope
                    { device;
                      call;
                      commit;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Register { microseconds; repeats; message } ->
              Some
                (fun rest ->
                  Eval_types.Registers
                    { microseconds;
                      repeats;
                      message;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Watch { device; message } ->
              Some
                (fun rest ->
                  Eval_types.Watches
                    { device;
                      message;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Expect ->
              Some
                (fun rest ->
                  Eval_types.Expects
                    { resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Reply { target; message } ->
              Some
                (fun rest ->
                  Eval_types.Replies
                    { target;
                      message;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Cancel token ->
              Some
                (fun rest ->
                  Eval_types.Cancels
                    { token;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | Look_up { class_name } ->
              Some
                (fun rest ->
                  Eval_types.Looks_up
                    { class_name;
                      resume = Effect.Deep.continue rest;
                      abandon = (fun () -> abandoned rest) })
          | _ -> None) }

type start = {
  app : int;
  codec : Message_codec.t;
  entry : Value_var.t;
  address : Value.address;
  devices : int option;
  messages : Types.t option;
}

let process (outcome : outcome) ~step_bound { app; codec; entry; address; devices; messages } =
  let span = Value_var.span entry in
  let run =
    start (App_process { app; codec; messages }) { next_stamp = outcome.stamps_drawn } step_bound
  in
  let arg =
    match messages with
    | Some _ ->
        let argument =
          match devices with
          | None -> unit
          | Some count ->
              tuple (List.init count (fun place : Value.t -> Process (Device place)))
        in
        tuple [ argument; Process (Mailbox address) ]
    | None -> unit
  in
  match
    List.find_opt
      (fun (bound : binding) -> Value_var.equal bound.var entry)
      outcome.bindings
  with
  | None -> not_a span "a top-level binder of the program"
  | Some { value; _ } ->
      let func = function_of span value in
      progress (fun () : Eval_types.process ->
          match apply_function run 0 span func arg with
          | _ -> Returned
          | exception Stop_at { stop; at } -> Stopped { stop; at; declaration = span })

(* Text. *)

(* What the diagnostic tells a program to write instead of creating state in a
   top-level value. *)
let state_replacement =
  " (create the state in the process that uses it; for a table, a vector \
   built by Vector.tabulate or Vector.fromList)"

(* Only the creation of a ref or an array stops build-time evaluation in
   practice: no ref or array exists there for another operation to
   reach, and its operand is evaluated, and refused, first. *)
let describe_unsupported (unsupported : unsupported) =
  match unsupported with
  | State_at_build_time operation ->
      operation ^ ", which build-time evaluation may not run"
      ^ state_replacement
  | Regions ->
      "a region block, which build-time evaluation may not run (open the \
       region in the process that uses it)"
  | Device_outside_app -> "an operation of a device outside an app"
  | Clock_outside_app ->
      "a reading of the clock outside the processes of an app, where the clock has no value"

(* What lends or holds the storage of a region, and when it ended. *)
let describe_scope : Value.scope -> string * string = function
  | Block name ->
      ( Printf.sprintf "region %s (the block at %s)" (Value_var.name name)
          (Span.describe (Value_var.span name)),
        "the block ended" )
  | Lent_by { operation } ->
      ("the memory that " ^ operation ^ " lends", "its callback returned")

let describe_stop ({ stop; at; declaration } : stopped) =
  let why =
    match stop with
    | Fault fault -> "fault " ^ Core_print.fault_name fault
    | Unsupported unsupported ->
        "unsupported: " ^ describe_unsupported unsupported
    | Too_deep ->
        Printf.sprintf "more than %d evaluations open at once" max_depth
    | Region_ended scope ->
        let region, ended = describe_scope scope in
        Printf.sprintf "a value of %s used after %s" region ended
    | Region_stored { region; into } ->
        Printf.sprintf
          "a value of %s stored into %s, which may hold only values that reach \
           no region"
          (fst (describe_scope region))
          (match into with
          | Ref_contents -> "a ref"
          | Array_slot -> "an array"
          | Vector_element -> "a vector")
    | Step_bound bound ->
        Printf.sprintf
          "more than %d steps, the build-time step bound of all top-level \
           values together (do less work at build time, or compute the \
           value in the process)"
          bound
  in
  Printf.sprintf
    "%s at %s, in the declaration at %s"
    why
    (Span.describe at)
    (Span.describe declaration)
