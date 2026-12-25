(* Random core programs run against their effect summaries.

   A program here is direct functions and closure codes over numbers and
   function values, some of them constants, which it passes, captures, returns,
   chooses between and keeps in refs that functions share.  A small machine runs it, bounded, and
   notes which functions were running when a sleep ran and which code each
   value held as it was called.  The summaries must then hold: a function that
   waited has a witness, whose every call its caller can make, and a value
   held only codes that [Function_values.held] gives.  And a function with a
   witness waits by the coarsest rule too, that a call through a value enters
   every code of its type, so the finer summaries refuse nothing more.

   Every program comes from its number, so a failure names what to run. *)

module Func_set = Set.Make (struct
  type t = Core_name.func

  let compare = Core_name.compare_func
end)

module Var_map = Map.Make (struct
  type t = Core_name.var

  let compare = Core_name.compare_var
end)

let u32 : Core_type.leaf = Integer U32

let function_leaf parameters results : Core_type.leaf =
  Function (Core_type.unmarked_function ~parameters ~results)

let first = function_leaf [ u32 ] [ u32 ]  (* a function of a number *)
let second = function_leaf [ first ] [ u32 ]  (* one of a function *)
let maker = function_leaf [ first ] [ first ]  (* one that gives a function *)
let shared : Core_type.leaf = Ref [ first ]
let one = Core_ir.Constant (Integer { integer = U32; value = Exact.of_int 1 })
let instant = Core_ir.Constant (Integer { integer = U64; value = Exact.of_int 1 })

(* Making a program *)

type made = {
  random : Random.State.t;
  names : Core_name.supply;
  authority : Core_name.authority;
  mutable line : int;  (** a span of its own for each binding *)
  sleeps : int;  (** one of so many of the statements that can sleep does *)
}

(* What a body may name: the functions with their types, and its variables. *)
type signature = {
  func : Core_name.func;
  takes : Core_type.leaf list;
  captures : Core_type.leaf list;
  gives : Core_type.leaf;
}

type program_functions = {
  directs : signature list;
  codes : signature list;
  constants : Core_ir.constant_object list;  (** closures that capture nothing *)
}

let pick made list = List.nth list (Random.State.int made.random (List.length list))
let below made n = Random.State.int made.random n

let span made =
  made.line <- made.line + 1;
  { Span.file = Source_text.path "random"; start = { line = made.line; column = 1 };
    stop = { line = made.line; column = 2 } }

let var made leaf = Core_name.var made.names "x" leaf (span made)

let bind made defined computation : Core_ir.binding = { defined; computation; span = span made }

(* An operand of [leaf] from [scope], and the bindings that make one where
   the scope has none: a closure whose captures are found in the same way. *)
let rec operand made functions scope (leaf : Core_type.leaf) =
  let fits = List.filter (fun var -> Core_type.equal (Core_name.var_type var) leaf) scope in
  let constant ({ object_type; _ } : Core_ir.constant_object) = Core_type.equal object_type leaf in
  match List.find_opt constant functions.constants with
  | Some { object_id; object_type; _ } when below made 6 = 0 ->
      ([], Core_ir.Constant (Object { object_id; object_type }))
  | Some _ | None -> variable_operand made functions scope leaf fits

and variable_operand made functions scope leaf fits =
  match leaf with
  | Integer _ -> ([], one)
  | Function _ when fits = [] || below made 3 = 0 -> closure made functions scope leaf
  | Function _ | Ref _ -> ([], Core_ir.Var (pick made fits))
  | Float _ | Bool | Char | Datatype _ | Array _ | Vector _ | Owner | Writer -> assert false

and closure made functions scope leaf =
  let builds code = Core_type.equal (function_leaf code.takes [ code.gives ]) leaf in
  let candidates = List.filter builds functions.codes in
  (* The first code of each type captures the shared ref alone, which every
     scope has, so this ends. *)
  let code = if below made 2 = 0 then List.hd candidates else pick made candidates in
  let before, captures = operands made functions scope code.captures in
  let value = var made leaf in
  ( before
    @ [ bind made [ value ]
          (Core_ir.fn made.authority ~code:code.func ~placement:(Core_ir.heap made.authority) ~captures) ],
    Core_ir.Var value )

and operands made functions scope leaves =
  let each = List.map (operand made functions scope) leaves in
  (List.concat_map fst each, List.map snd each)

(* One statement of a body: its bindings, and the variables they add. *)
let rec statement made functions scope depth =
  let call_value leaf argument result =
    let before, callee = operand made functions scope leaf in
    let before', arguments = operands made functions scope [ argument ] in
    let defined = var made result in
    ( before @ before'
      @ [ bind made [ defined ]
            (Core_ir.call_value made.authority ~callee ~applied:Function_value ~region:None ~arguments) ],
      [ defined ] )
  in
  match below made 16 with
  | 0 when below made made.sleeps = 0 -> ([ bind made [] (Core_ir.sleep made.authority ~instant) ], [])
  | 0 | 1 | 2 | 3 -> call_value first u32 u32
  | 4 | 5 -> call_value second first u32
  | 6 -> call_value maker first first
  | 7 | 8 | 9 | 10 ->
      let callee = pick made functions.directs in
      let before, arguments = operands made functions scope (callee.takes @ callee.captures) in
      let defined = var made callee.gives in
      ( before
        @ [ bind made [ defined ]
              (Core_ir.call made.authority ~callee:callee.func ~region:None ~arguments ~contract:None) ],
        [ defined ] )
  | 11 ->
      let before, value = operand made functions scope first in
      let _, ref = operand made functions scope shared in
      (before @ [ bind made [] (Core_ir.Write_ref { ref; leaf = 0; value }) ], [])
  | 12 ->
      let _, ref = operand made functions scope shared in
      let defined = var made first in
      ([ bind made [ defined ] (Core_ir.Read_ref { ref; leaf = 0 }) ], [ defined ])
  | 13 ->
      (* The closure's code entered by name, with the closure for its captures. *)
      let code = pick made functions.codes in
      let before, captures = operands made functions scope code.captures in
      let environment = var made (function_leaf code.takes [ code.gives ]) in
      let before', arguments = operands made functions scope code.takes in
      let defined = var made code.gives in
      ( before
        @ [ bind made [ environment ]
              (Core_ir.fn made.authority ~code:code.func ~placement:(Core_ir.heap made.authority)
                ~captures) ]
        @ before'
        @ [ bind made [ defined ]
              (Core_ir.call_with_environment made.authority ~callee:code.func ~region:None
                ~environment:(Var environment) ~arguments) ],
        [ defined ] )
  | _ when depth = 0 -> ([], [])
  | 14 ->
      let region = Core_name.region made.authority made.names (Block "r") (span made) in
      let body = block made functions scope (depth - 1) [ first ] in
      let defined = var made first in
      ( [ bind made [ defined ]
            (Core_ir.region_block made.authority ~region ~limit:(Stated (Exact.of_int 64)) ~body) ],
        [ defined ] )
  | _ ->
      (* Chosen by a number, the first rule naming the function it is given. *)
      let before, given = operand made functions scope first in
      let named = var made first and defined = var made first in
      let guard scope : Core_ir.guard option =
        if below made 2 = 0 then None
        else
          let ran = block made functions scope (depth - 1) [ u32 ] in
          Some { test = { ran with result = [ Constant (Bool (below made 2 = 0)) ] }; gives = [] }
      in
      let rule number pattern guard scope : Core_ir.rule =
        { patterns = [ number; pattern ]; guard;
          body = block made functions scope (depth - 1) [ first ] }
      in
      let zero = Core_ir.Pat_constant (Integer { integer = U32; value = Exact.of_int (below made 2) }) in
      let rules =
        [ rule zero (Pat_bind { var = named; pattern = Pat_wildcard })
            (guard (named :: scope)) (named :: scope);
          rule Pat_wildcard Pat_wildcard None scope ]
      in
      ( before
        @ [ bind made [ defined ] (Core_ir.Match { subjects = [ one; given ]; rules }) ],
        [ defined ] )

and block made functions scope depth results : Core_ir.block =
  let rec more count scope =
    if count = 0 then ([], scope)
    else
      let bindings, added = statement made functions scope depth in
      let rest, scope = more (count - 1) (added @ scope) in
      (bindings @ rest, scope)
  in
  let bindings, scope = more (below made 4) scope in
  let last, result = operands made functions scope results in
  { bindings = bindings @ last; result }

let func made functions { func; takes; captures; gives } =
  let own = List.map (var made) takes and captured = List.map (var made) captures in
  Core_ir.func made.authority ~region:None ~name:func ~parameters:(own @ captured)
    ~captured:
      (List.map (fun _ : Core_ir.capture -> { variable = "x"; leaves = 1; known = None }) captures)
    ~results:[ gives ]
    ~marks:(Core_type.unmarked ~parameters:takes ~results:[ gives ])
    ~annotations:[]
    ~body:(block made functions (own @ captured) 2 [ gives ])

(* The code of a constant closure of a function of [takes]: it may sleep, and
   calls what it is given where that is a function. *)
let constant_code made name (takes : Core_type.leaf) =
  let taken = var made takes and gives = var made u32 in
  let sleeps =
    if below made made.sleeps = 0 then [ bind made [] (Core_ir.sleep made.authority ~instant) ] else []
  and calls =
    if Core_type.equal takes u32 then []
    else
      [ bind made [ gives ]
          (Core_ir.call_value made.authority ~callee:(Var taken) ~applied:Function_value ~region:None
            ~arguments:[ one ]) ]
  in
  Core_ir.func made.authority ~region:None ~name ~parameters:[ taken ] ~captured:[] ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:[ takes ] ~results:[ u32 ])
    ~annotations:[]
    ~body:{ bindings = sleeps @ calls; result = [ one ] }

let program number =
  let names, authority = Core_name.program_names () in
  let made = { random = Random.State.make [| number |]; names; authority; line = 0;
      (* Where few functions wait, a route the summaries miss has no other beside it. *)
      sleeps = 1 + (number mod 8) } in
  let some leaves = List.init (below made 3) (fun _ -> pick made leaves) in
  let signature name takes captures gives =
    { func = Core_name.func names name (span made); takes; captures; gives }
  in
  let code name takes gives index =
    signature (Printf.sprintf "%s%d" name index) takes
      (shared :: (if index = 0 then [] else some [ first; first; second; maker ]))
      gives
  in
  let several make = List.init (1 + below made 3) make in
  let codes =
    several (code "f" [ u32 ] u32) @ several (code "g" [ first ] u32) @ several (code "m" [ first ] first)
  in
  let directs =
    List.init
      (2 + below made 3)
      (fun index ->
        signature (Printf.sprintf "d%d" index)
          (shared :: some [ first; first; second; maker; u32 ])
          [] (pick made [ u32; first ]))
  in
  let constant object_id takes =
    let name = Core_name.func names (Printf.sprintf "k%d" object_id) (span made) in
    let constant : Core_ir.constant_object =
      { object_id; object_type = function_leaf [ takes ] [ u32 ]; contents = Closure name;
        span = span made }
    in
    (constant, constant_code made name takes)
  in
  let constants, constant_codes = List.split [ constant 0 u32; constant 1 first ] in
  let functions = { directs; codes; constants } in
  (* The entry makes the ref that every function is handed. *)
  let entry = Core_name.func names "main" (span made) in
  let kept = var made first and cell = var made shared in
  let idle = Core_name.func names "idle" (span made) in
  let idle_func =
    Core_ir.func authority ~region:None ~name:idle ~parameters:[ var made u32 ] ~captured:[]
      ~results:[ u32 ] ~marks:(Core_type.unmarked ~parameters:[ u32 ] ~results:[ u32 ])
      ~annotations:[] ~body:{ bindings = []; result = [ one ] }
  in
  let body = block made functions [ kept; cell ] 2 [ u32 ] in
  let start =
    [ bind made [ kept ] (Core_ir.fn authority ~code:idle ~placement:(Core_ir.heap authority) ~captures:[]);
      bind made [ cell ]
        (Core_ir.new_ref authority ~placement:(Core_ir.heap authority) ~contents:[ Var kept ]) ]
  in
  let entry_func =
    Core_ir.func authority ~region:None ~name:entry ~parameters:[] ~captured:[] ~results:[ u32 ]
      ~marks:(Core_type.unmarked ~parameters:[] ~results:[ u32 ])
      ~annotations:[]
      ~body:{ body with bindings = start @ body.bindings }
  in
  let functions =
    (entry_func :: idle_func :: List.map (func made functions) directs)
    @ List.map (func made functions) codes @ constant_codes
  in
  let program : Core_ir.program = { datatypes = []; functions; entries = [ entry ]; objects = constants } in
  match Core_check.check program with
  | Ok checked -> checked
  | Error failure ->
      Alcotest.failf "program %d is not valid: %s: %s" number
        (Core_check.invariant_name failure.invariant) failure.what

(* Running one *)

type held =
  | Number
  | Closure of Core_ir.func * held list
  | Cell of held ref

exception Out_of_steps

let closure = function
  | Closure (func, captured) -> (func, captured)
  | Number | Cell _ -> Alcotest.fail "a call of no closure"

let cell = function Cell cell -> cell | Number | Closure _ -> Alcotest.fail "no ref"

(* The code of the constant closure [constant] of [program]. *)
let constant_closure (program : Core_ir.program) (constant : Core_ir.constant) =
  match constant with
  | Object { object_id; object_type = _ } -> (
      match (List.nth program.objects object_id).contents with
      | Closure code -> Some code
      | Elements _ | Construction _ | Singleton _ | Byte_string _ -> None)
  | Integer _ | Float _ | Bool _ | Char _ | Constructed _ -> None

type noted = {
  mutable waited : Func_set.t;
  mutable entered : (Core_name.var * Core_name.func) list;
  mutable left : int;
}

let run checked =
  let program = Core_check.program checked in
  let noted = { waited = Func_set.empty; entered = []; left = 400 } in
  let declared name = List.find (fun (f : Core_ir.func) -> Core_name.same_func f.name name) program.functions in
  let value scope (operand : Core_ir.operand) =
    match operand with
    | Var var -> Var_map.find var scope
    | Constant constant ->
        Option.fold (constant_closure program constant) ~none:Number ~some:(fun code ->
            Closure (declared code, []))
  in
  let bound scope vars values = List.fold_left2 (fun scope var value -> Var_map.add var value scope) scope vars values in
  let rec enter running (func : Core_ir.func) arguments =
    if noted.left = 0 then raise Out_of_steps;
    noted.left <- noted.left - 1;
    block (func.name :: running) (bound Var_map.empty func.parameters arguments) func.body
  and block running scope ({ bindings; result } : Core_ir.block) =
    let scope = List.fold_left (binding running) scope bindings in
    List.map (value scope) result
  and binding running scope { defined; computation; span = _ } =
    let values = List.map (value scope) in
    let results =
      match computation with
      | Fn { code; captures; _ } -> [ Closure (declared code, values captures) ]
      | Call { callee; arguments; _ } -> enter running (declared callee) (values arguments)
      | Call_with_environment { environment = callee; arguments; _ } | Call_value { callee; arguments; _ } ->
          let func, captured = closure (value scope callee) in
          (match callee with
          | Var var -> noted.entered <- (var, func.name) :: noted.entered
          | Constant _ -> ());
          enter running func (values arguments @ captured)
      | New_ref { contents; _ } -> [ Cell (ref (List.hd (values contents))) ]
      | Read_ref { ref; _ } -> [ !(cell (value scope ref)) ]
      | Write_ref { ref; value = written; _ } ->
          cell (value scope ref) := value scope written;
          []
      | Message_step _ ->
          noted.waited <- List.fold_left (Fun.flip Func_set.add) noted.waited running;
          []
      | Region_block { body; _ } -> block running scope body
      | Match { subjects; rules } ->
          let named scope (pattern : Core_ir.pattern) subject =
            match pattern with
            | Pat_bind { var; _ } -> Var_map.add var (value scope subject) scope
            | Pat_wildcard | Pat_constant _ | Pat_constructor _ | Pat_length _ | Pat_bits _ -> scope
          in
          let taken (rule : Core_ir.rule) =
            match List.hd rule.patterns with
            | Pat_constant constant -> Core_tree.same_operand (Constant constant) (List.hd subjects)
            | Pat_bind _ | Pat_wildcard | Pat_constructor _ | Pat_length _ | Pat_bits _ -> true
          and passes scope ({ test; gives = _ } : Core_ir.guard) =
            ignore (block running scope test : held list);
            Core_tree.same_operand (List.hd test.result) (Constant (Bool true))
          in
          let rec first_of (rules : Core_ir.rule list) =
            match rules with
            | [] -> Alcotest.fail "no rule matches"
            | rule :: rest ->
                let scope = List.fold_left2 named scope rule.patterns subjects in
                if taken rule && Option.fold rule.guard ~none:true ~some:(passes scope) then
                  block running scope rule.body
                else first_of rest
          in
          first_of rules
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Scoped_call _ | Construct _
      | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Decide _ ->
          Alcotest.fail "the programs hold no such computation"
    in
    bound scope defined results
  in
  (try ignore (enter [] (declared (List.hd program.entries)) []) with Out_of_steps -> ());
  noted

(* What a computation does that decides which functions wait. *)
type act = Waits | Names of Core_name.func | Through of Core_ir.operand | Neither

let act (computation : Core_ir.computation) =
  match computation with
  | Message_step _ -> Waits
  | Call { callee; _ } | Call_with_environment { callee; _ } -> Names callee
  | Call_value { callee; _ } -> Through callee
  | Fn _ | New_ref _ | Read_ref _ | Write_ref _ | Region_block _ | Match _
  | Operation _ | Integer_operation _ | Convert _ | Fault _ | Scoped_call _ | Construct _
  | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _ | Length _
  | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Decide _ ->
      Neither

let callee_type (operand : Core_ir.operand) =
  match operand with
  | Var var -> Core_name.var_type var
  | Constant (Object { object_type; _ }) -> object_type
  | Constant (Integer _ | Float _ | Bool _ | Char _ | Constructed _) ->
      Alcotest.fail "a call of a number"

(* The functions that wait by the coarsest rule. *)
let coarsest checked =
  let functions = (Core_check.program checked).functions in
  let codes leaf =
    List.filter
      (fun (func : Core_ir.func) ->
        match Core_check.role checked func.name with
        | Direct -> false
        | Closure -> Core_type.equal (Core_check.closure_type checked func) leaf)
      functions
  in
  let waits waiting (func : Core_ir.func) =
    let does ({ computation; _ } : Core_ir.binding) =
      match act computation with
      | Waits -> true
      | Names callee -> Func_set.mem callee waiting
      | Through callee ->
          List.exists
            (fun (code : Core_ir.func) -> Func_set.mem code.name waiting)
            (codes (callee_type callee))
      | Neither -> false
    in
    List.exists does (Core_tree.bindings func.body)
  in
  let rec settle waiting =
    let more =
      List.fold_left
        (fun set (func : Core_ir.func) -> if waits set func then Func_set.add func.name set else set)
        waiting functions
    in
    if Func_set.equal more waiting then waiting else settle more
  in
  settle Func_set.empty

let same_span (a : Span.t) (b : Span.t) = a.start.line = b.start.line

let layout =
  match Layout.program [] with Ok layout -> layout | Error _ -> assert false

type tally = { mutable waits : int; mutable finer : int; mutable through : int }

let check tally number =
  let checked = program number in
  let summary = Effect_summary.program layout checked in
  let values = Function_values.read checked in
  let noted = run checked in
  let coarsest = coarsest checked in
  let fail text =
    Alcotest.failf "program %d: %s\n%s" number text (Core_print.program (Core_check.program checked))
  in
  let held var = List.exists (Core_name.same_func var) in
  let codes_of var =
    Function_values.held values (Option.to_list (Function_values.of_variable values var))
  in
  List.iter
    (fun (var, code) ->
      if not (held code (codes_of var)) then
        fail (Core_name.var_text var ^ " held " ^ Core_name.func_name code))
    (List.sort_uniq
       (fun (a, c) (b, d) ->
         match Core_name.compare_var a b with 0 -> Core_name.compare_func c d | order -> order)
       noted.entered);
  let hop caller ({ callee; span } : Effect_summary.call) =
    let enters (binding : Core_ir.binding) =
      same_span binding.span span
      &&
      match act binding.computation with
      | Names named -> Core_name.same_func named callee
      | Through (Var var) -> held callee (codes_of var)
      | Through (Constant constant) ->
          held callee (Option.to_list (constant_closure (Core_check.program checked) constant))
      | Waits | Neither -> false
    and { body; _ } : Core_ir.func =
      List.find
        (fun (func : Core_ir.func) -> Core_name.same_func func.name caller)
        (Core_check.program checked).functions
    in
    if not (List.exists enters (Core_tree.bindings body)) then
      fail (Core_name.func_name caller ^ " cannot enter " ^ Core_name.func_name callee);
    callee
  in
  List.iter
    (fun (func : Core_ir.func) ->
      let name = Core_name.func_name func.name in
      match Effect_summary.witness summary func.name Waiting with
      | None ->
          if Func_set.mem func.name noted.waited then fail (name ^ " waited");
          if Func_set.mem func.name coarsest then tally.finer <- tally.finer + 1
      | Some witness ->
          tally.waits <- tally.waits + 1;
          if not (Func_set.mem func.name coarsest) then fail (name ^ " waits by the summary alone");
          if List.length witness.calls > 2 then tally.through <- tally.through + 1;
          ignore (List.fold_left hop func.name witness.calls))
    (Core_check.program checked).functions

let () =
  let programs = 12000 in
  let random () =
    let tally = { waits = 0; finer = 0; through = 0 } in
    for number = 1 to programs do check tally number done;
    (* The programs do what the check is about. *)
    Printf.printf "%d functions wait, %d by a chain of three calls or more; %d only by the coarsest rule\n"
      tally.waits tally.through tally.finer;
    List.iter
      (fun (what, count) -> if count < 1000 then Alcotest.failf "only %d %s" count what)
      [ ("functions that wait", tally.waits); ("long chains", tally.through);
        ("functions judged finer", tally.finer) ]
  in
  Alcotest.run "effects of random programs"
    [ ("summaries", [ Alcotest.test_case "hold in every run" `Quick random ]) ]
