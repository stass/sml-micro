(* Function_values: where the function values of a core program come from and
   which a function may call (see the interface).

   One walk over the bindings makes a node for each value and a link from it
   to each value it can be.  Then what a call through a value passes is given
   to the parameters of each code that the value can hold.  Then the called values are settled from
   the calls through values, against the links: where a parameter is called,
   so is each argument given to it.  Only a captured value needs two facts:
   the closure that holds it is called, and its code calls the parameter it
   arrives in.

   Entry points: [read], [route], [held]. *)

type call = { callee : Core_name.func; span : Span.t }

module Func_map = Map.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

module Func_set = Set.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

module Type_table = Hashtbl.Make (struct
  type t = Core_type.leaf

  let equal = Core_type.equal
  let hash = Core_type.hash
end)

module Int_map = Map.Make (Int)

(* Which value it is. *)
type kind =
  | Defined_in of Core_name.func  (** a variable of the body, or a constant used there *)
  | Parameter
  | Argument  (** what the calls through a value pass at one position *)
  | Anything  (** what a value of unknown origin of the type can be *)

type value = {
  number : int;
  kind : kind;
  function_type : Core_type.function_type;
  mutable links : link list;  (** the latest first *)
  mutable codes : Core_name.func list;
      (** the code of the [Fn] that builds it; for [Anything], every code of
          the type, the latest first *)
  mutable captures : capture list;  (** of that [Fn] *)
  mutable arguments : value Int_map.t;
      (** what the calls through it pass, by position, where a call passes a value *)
  mutable called_at : Span.t option;  (** its first call in the function that has it *)
}

(* A value that [from] stands for, and how it comes there. *)
and link = { from : value; way : way }

and way =
  | Same  (** another name of it *)
  | Passed of call  (** the argument of this call *)
  | Passed_to_value of Span.t  (** the argument of a call through a value *)
  | Entered of Core_name.func
      (** the argument of a value that can hold this code, as the code has it *)
  | Captured_in of value  (** what this closure captures *)

(* What a closure captures: [captured] arrives in [parameter] of its code. *)
and capture = { parameter : value; captured : value }

type source = Code of Core_name.func | Anything_of of value | Value of value
type parameters = { own : value list; captured : value list }

(* Why the function that has a value calls it. *)
type reason =
  | Calls_it of Span.t
  | Calls_through of { value : value; way : way }  (** [value] has a link to it, and is called *)
  | Calls_captured of { closure : value; parameter : value }

type t = {
  values : value list;
  variables : value Var_map.t;
  function_parameters : parameters Func_map.t;
  named_calls : (Core_name.func * call) list;
  lent_to : (Device_kind.call * value) list;
  reasons : reason Shortest_derivation.settled option array;
  steps : int;
}

let number value = value.number

let defined_in value =
  match value.kind with
  | Defined_in func -> Some func
  | Parameter | Argument | Anything -> None

let sources value =
  List.rev_map (fun code -> Code code) value.codes
  @ List.rev_map
      (fun { from; way = _ } ->
        match from.kind with
        | Anything -> Anything_of from
        | Defined_in _ | Parameter | Argument -> Value from)
      value.links

(* The walk *)

(* A function as its callers see it: each parameter, where it is a value. *)
type entrance = { own_places : value option list; captured_places : value option list }

type cx = {
  checked : Core_check.t;
  mutable made : value list;  (** the latest first *)
  mutable count : int;  (** of [made] *)
  mutable linked : int;  (** the links made *)
  mutable by_variable : value Var_map.t;
  of_type : value Type_table.t;  (** the [Anything] of each type *)
  mutable entrances : entrance Func_map.t;
  mutable to_pass : (value * int * value) list Int_map.t;
      (** the arguments no code has yet, each after the value it is passed to
          and its position, by the order of that value's type *)
  mutable calls : (Core_name.func * call) list;
      (** those that name the function they enter, with their caller, the latest first *)
  mutable lent : (Device_kind.call * value) list;  (** the latest first *)
}

let link cx value from way =
  cx.linked <- cx.linked + 1;
  value.links <- { from; way } :: value.links

let new_value cx kind function_type =
  let value =
    { number = cx.count; kind; function_type; links = []; codes = []; captures = [];
      arguments = Int_map.empty; called_at = None }
  in
  cx.count <- cx.count + 1;
  cx.made <- value :: cx.made;
  value

let as_function (leaf : Core_type.leaf) =
  match leaf with
  | Function function_type -> Some function_type
  | Integer _ | Float _ | Bool | Char | Datatype _ | Ref _ | Array _ | Vector _ | Owner | Writer -> None

let anything cx function_type =
  let leaf = Core_type.Function function_type in
  match Type_table.find_opt cx.of_type leaf with
  | Some value -> value
  | None ->
      let value = new_value cx Anything function_type in
      Type_table.replace cx.of_type leaf value;
      value

(* The value of [var], a variable of the body of [func]: of unknown origin
   until its definition gives it a source. *)
let of_var cx func var =
  match (as_function (Core_name.var_type var), Var_map.find_opt var cx.by_variable) with
  | None, _ -> None
  | Some _, Some value -> Some value
  | Some function_type, None ->
      let value = new_value cx (Defined_in func) function_type in
      link cx value (anything cx function_type) Same;
      cx.by_variable <- Var_map.add var value cx.by_variable;
      Some value

let of_operand cx func (operand : Core_ir.operand) =
  match operand with
  | Var var -> of_var cx func var
  | Constant (Object { object_id = _; object_type }) ->
      let made function_type =
        let value = new_value cx (Defined_in func) function_type in
        (match Core_check.known_closure cx.checked operand with
        | Some code -> value.codes <- [ code ]
        | None -> link cx value (anything cx function_type) Same);
        value
      in
      Option.map made (as_function object_type)
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) -> None

let entrance cx callee =
  match Func_map.find_opt callee cx.entrances with
  | Some entrance -> entrance
  | None -> Internal_error.unlocated "function values met a function the program does not declare"

(* How deep a function type takes functions: 0 where it takes none. *)
let rec order (function_type : Core_type.function_type) =
  List.fold_left
    (fun deepest leaf ->
      Option.fold (as_function leaf) ~none:deepest ~some:(fun taken -> max deepest (1 + order taken)))
    0 function_type.parameters

(* What the calls through [value] pass at [position], of [function_type]. *)
let argument cx value position function_type =
  match Int_map.find_opt position value.arguments with
  | Some argument -> argument
  | None ->
      let argument = new_value cx Argument function_type in
      value.arguments <- Int_map.add position argument value.arguments;
      cx.to_pass <-
        Int_map.update (order value.function_type)
          (fun others -> Some ((value, position, argument) :: Option.value others ~default:[]))
          cx.to_pass;
      argument

(* [var], defined in [func], is what one of [operands] is on each path. *)
let same_as cx func operands var =
  let link_to value operand =
    Option.iter (fun from -> link cx value from Same) (of_operand cx func operand)
  in
  Option.iter
    (fun value ->
      value.links <- [];
      List.iter (link_to value) operands)
    (of_var cx func var)

(* The variables that [pattern] names the whole of [subject] with; what it
   takes out of an object has an unknown origin. *)
let rec named_by cx func subject (pattern : Core_ir.pattern) =
  match pattern with
  | Pat_bind { var; pattern } ->
      same_as cx func [ subject ] var;
      named_by cx func subject pattern
  | Pat_wildcard | Pat_constant _ | Pat_constructor _ | Pat_length _ | Pat_bits _ -> ()

let pass cx func places arguments way =
  let pass_one place argument =
    match (place, of_operand cx func argument) with
    | Some parameter, Some value -> link cx parameter value way
    | None, _ | _, None -> ()
  in
  List.iter2 pass_one places arguments

(* The value [callee], which [func] calls at [span]. *)
let calls_value cx func span callee =
  match of_operand cx func callee with
  | None -> Internal_error.at span "function values met a call through a value that is no function"
  | Some value ->
      if Option.is_none value.called_at then value.called_at <- Some span;
      value

let call_through_value cx func span callee arguments =
  let value = calls_value cx func span callee in
  List.iteri
    (fun position operand ->
      Option.iter
        (fun passed ->
          link cx (argument cx value position passed.function_type) passed (Passed_to_value span))
        (of_operand cx func operand))
    arguments

let closure cx func code captures var =
  let build value =
    let capture place operand =
      match (place, of_operand cx func operand) with
      | Some parameter, Some captured ->
          link cx parameter captured (Captured_in value);
          Some { parameter; captured }
      | None, _ | _, None -> None
    in
    value.links <- [];
    value.codes <- [ code ];
    value.captures <-
      List.filter_map Fun.id (List.map2 capture (entrance cx code).captured_places captures)
  in
  Option.iter build (of_var cx func var)

let names cx func call = cx.calls <- (func, call) :: cx.calls

let binding cx func ({ defined; computation; span } : Core_ir.binding) =
  match computation with
  | Fn { code; captures; placement = _ } -> List.iter (closure cx func code captures) defined
  | Call { callee; arguments; region = _; contract = _ } ->
      let { own_places; captured_places } = entrance cx callee in
      pass cx func (own_places @ captured_places) arguments (Passed { callee; span });
      names cx func { callee; span }
  | Call_with_environment { callee; environment; arguments; region = _ } ->
      ignore (calls_value cx func span environment : value);
      pass cx func (entrance cx callee).own_places arguments (Passed { callee; span });
      names cx func { callee; span }
  | Call_value { callee; arguments; applied = _; region = _ } ->
      call_through_value cx func span callee arguments
  | Scoped_call { operation; callback; device = _; need = _; arguments = _ } ->
      cx.lent <- (operation, calls_value cx func span callback) :: cx.lent
  | Match { subjects; rules } ->
      let result position (rule : Core_ir.rule) = List.nth rule.body.result position in
      List.iter
        (fun (rule : Core_ir.rule) -> List.iter2 (named_by cx func) subjects rule.patterns)
        rules;
      List.iteri (fun position -> same_as cx func (List.map (result position) rules)) defined
  | Region_block { body; region = _; limit = _ } ->
      List.iter2 (fun operand -> same_as cx func [ operand ]) body.result defined
  (* None of these calls a function value, and what one defines has an
     unknown origin. *)
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Construct _ | New_ref _ | Read_ref _
  | Write_ref _ | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
  | Length _ | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _
  | Message_step _ | Decide _ ->
      ()

(* The parameters of [func], and its code among those of its type. *)
let enter cx (func : Core_ir.func) =
  let place var =
    let made function_type =
      let value = new_value cx Parameter function_type in
      cx.by_variable <- Var_map.add var value cx.by_variable;
      value
    in
    Option.map made (as_function (Core_name.var_type var))
  in
  (match Core_check.split_by_capture func (List.map place func.parameters) with
  | None -> Internal_error.unlocated "function values met a function with too few parameters"
  | Some (own_places, captured) ->
      let entrance = { own_places; captured_places = List.concat captured } in
      cx.entrances <- Func_map.add func.name entrance cx.entrances);
  match Core_check.role cx.checked func.name with
  | Direct -> ()
  | Closure ->
      Option.iter
        (fun function_type ->
          let any = anything cx function_type in
          any.codes <- func.name :: any.codes)
        (as_function (Core_check.closure_type cx.checked func))

(* An entry gets all its parameters from outside the program.  A function that
   nothing calls gets its own there too; what it captures, if anything, is
   what the program says of it, and it never runs. *)
let given_from_outside cx (program : Core_ir.program) called (func : Core_ir.func) =
  let { own_places; captured_places } = entrance cx func.name in
  let outside =
    match Core_check.role cx.checked func.name with
    | Closure -> []
    | Direct ->
        if List.exists (Core_name.same_func func.name) program.entries then own_places @ captured_places
        else if Func_set.mem func.name called then []
        else own_places
  in
  List.iter (Option.iter (fun value -> link cx value (anything cx value.function_type) Same)) outside

(* Gives [passed], what the calls through [value] pass at [position], to that
   parameter of the codes [value] can hold: of its own, and through each value
   it can be. *)
let pass_on cx (value, position, (passed : value)) =
  List.iter
    (fun { from; way = _ } ->
      link cx (argument cx from position passed.function_type) passed Same)
    value.links;
  List.iter
    (fun code ->
      Option.iter
        (fun parameter -> link cx parameter passed (Entered code))
        (Option.join (List.nth_opt (entrance cx code).own_places position)))
    value.codes

(* Passes on every argument.  One is of a lower order than the value it is
   passed to, so from the highest order down, each value has all its links
   when its arguments are passed on. *)
let rec pass_arguments cx =
  match Int_map.max_binding_opt cx.to_pass with
  | None -> ()
  | Some (order, arguments) ->
      cx.to_pass <- Int_map.remove order cx.to_pass;
      List.iter (pass_on cx) arguments;
      pass_arguments cx

(* The values that a function calls *)

let called_values values count : reason Shortest_derivation.settled option array * int =
  let by_number = Array.of_list values in
  let derived value cost reason : reason Shortest_derivation.derived =
    { fact = value.number; cost; reason }
  in
  let given =
    List.filter_map
      (fun value -> Option.map (fun span -> derived value 0 (Calls_it span)) value.called_at)
      values
  in
  let consequences ~settled number cost =
    let value = by_number.(number) in
    let cost_of other =
      Option.map (fun (s : _ Shortest_derivation.settled) -> s.cost) (settled other.number)
    in
    (* The closure's code is entered by one call, then calls the parameter. *)
    let captured_value ~closure ~parameter captured closure_cost parameter_cost =
      derived captured (closure_cost + 1 + parameter_cost) (Calls_captured { closure; parameter })
    in
    let through { from; way } =
      let reason = Calls_through { value; way } in
      match way with
      | Same | Passed_to_value _ -> Some (derived from cost reason)
      | Passed _ | Entered _ -> Some (derived from (cost + 1) reason)
      | Captured_in closure ->
          Option.map
            (fun closure_cost -> captured_value ~closure ~parameter:value from closure_cost cost)
            (cost_of closure)
    in
    let of_capture { parameter; captured } =
      Option.map (captured_value ~closure:value ~parameter captured cost) (cost_of parameter)
    in
    List.filter_map through (List.rev value.links) @ List.filter_map of_capture value.captures
  in
  Shortest_derivation.settle ~facts:count ~given ~consequences

let read checked =
  let program = Core_check.program checked in
  let cx =
    { checked; made = []; count = 0; linked = 0; by_variable = Var_map.empty; of_type = Type_table.create 64;
      entrances = Func_map.empty; to_pass = Int_map.empty; calls = []; lent = [] }
  in
  List.iter (enter cx) program.functions;
  List.iter
    (fun (func : Core_ir.func) ->
      List.iter (binding cx func.name) (Core_tree.bindings func.body))
    program.functions;
  let called = Func_set.of_list (List.map (fun (_, { callee; _ }) -> callee) cx.calls) in
  List.iter (given_from_outside cx program called) program.functions;
  pass_arguments cx;
  let values = List.rev cx.made in
  let reasons, derivations = called_values values cx.count in
  let parameters { own_places; captured_places } =
    { own = List.filter_map Fun.id own_places; captured = List.filter_map Fun.id captured_places }
  in
  { values; variables = cx.by_variable; function_parameters = Func_map.map parameters cx.entrances;
    
    named_calls = List.rev cx.calls; lent_to = List.rev cx.lent; reasons;
    steps = cx.count + cx.linked + derivations }

let values t = t.values
let of_variable t var = Var_map.find_opt var t.variables
let named_calls t = t.named_calls
let lent_to t = t.lent_to
let steps t = t.steps

let parameters t func =
  Option.value (Func_map.find_opt func t.function_parameters) ~default:{ own = []; captured = [] }

let called t value =
  Option.map (fun (s : _ Shortest_derivation.settled) -> s.cost) t.reasons.(value.number)

let reason t value =
  match t.reasons.(value.number) with
  | Some { reason; cost = _ } -> reason
  | None -> Internal_error.unlocated "function values met no call of a value"

(* The code that calls [argument], what the calls through a value pass, and the
   parameter it has it in. *)
let rec parameter_of t argument =
  match reason t argument with
  | Calls_through { value; way = Entered code } -> (code, value)
  | Calls_through { value; way = Same } -> parameter_of t value
  | Calls_through { value = _; way = Passed _ | Passed_to_value _ | Captured_in _ }
  | Calls_it _ | Calls_captured _ ->
      Internal_error.unlocated "function values met an argument that no code calls"

let no_call () = Internal_error.unlocated "function values met an argument where a value is called"

let rec entered_at t value =
  match reason t value with
  | Calls_it span -> span
  | Calls_through { value; way = Same | Passed _ } -> entered_at t value
  | Calls_through { value = argument; way = Passed_to_value _ } ->
      entered_at t (snd (parameter_of t argument))
  | Calls_through { value = _; way = Entered _ | Captured_in _ } -> no_call ()
  | Calls_captured { closure = _; parameter } -> entered_at t parameter

let rec route t value () =
  match reason t value with
  | Calls_it _ -> Seq.Nil
  | Calls_through { value; way = Same } -> route t value ()
  | Calls_through { value; way = Passed call } -> Seq.Cons (call, route t value)
  | Calls_through { value = argument; way = Passed_to_value span } ->
      let callee, parameter = parameter_of t argument in
      Seq.Cons ({ callee; span }, route t parameter)
  | Calls_through { value = _; way = Entered _ | Captured_in _ } -> no_call ()
  | Calls_captured { closure; parameter } -> (
      match closure.codes with
      | [ callee ] ->
          (* Read only once the calls before it are, as finding the place walks
             the closure's reasons again. *)
          let enters () = Seq.Cons ({ callee; span = entered_at t closure }, route t parameter) in
          Seq.append (route t closure) enters ()
      | [] | _ :: _ :: _ -> Internal_error.unlocated "function values met a closure of no one code")

let held t values =
  let met = Array.make (List.length t.values) false and codes = ref Func_map.empty in
  let rec visit value =
    if not met.(value.number) then (
      met.(value.number) <- true;
      List.iter (fun code -> codes := Func_map.add code () !codes) value.codes;
      List.iter (fun { from; way = _ } -> visit from) value.links)
  in
  List.iter visit values;
  List.map fst (Func_map.bindings !codes)
