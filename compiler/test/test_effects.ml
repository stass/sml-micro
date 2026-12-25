(* Tests of Effect_summary: hand-built core programs whose effects and
   witnesses are worked out by hand (an operation of a function's own, a
   chain of calls and the shorter of two, self and mutual recursion with
   and without an allocation, a closure built but not called, on the heap
   and in a region, calls through a function value reaching the closure
   codes of its type alone, two chains as short, arrays, calls passing an
   environment); counting tests of the steps that calls and values take; the
   annotations checked against them, with the text of a violation, and
   one on an absent function refused; and small source programs, for the
   constructors whose values the layout builds as objects and the ones it
   does not, a function called from one place, which SSA construction
   builds into its caller, and a curried function fully applied, whose
   closure its caller is held to whatever arity raising later makes of
   the call, beside a function no entry reaches, which is not checked, and an
   annotated function judged by the functions it is given. *)

let at line =
  { Span.file = Source_text.path "test.sml";
    start = { line; column = 1 };
    stop = { line; column = 2 } }

let names, authority = Core_name.program_names ()
let u32 : Core_type.leaf = Integer U32
let one n = Core_ir.Constant (Integer { integer = U32; value = Exact.of_int n })
let fresh name leaf = Core_name.var names name leaf (at 1)

(* The type of a function value of one [u32] to one [u32]. *)
let value_type : Core_type.leaf =
  Function (Core_type.unmarked_function ~parameters:[ u32 ] ~results:[ u32 ])

let bind line defined computation : Core_ir.binding = { defined; computation; span = at line }

(* A new ref holding [operand], placed at [placement], at [line]. *)
let new_ref line placement operand =
  bind line [ fresh "cell" (Ref [ u32 ]) ] (Core_ir.new_ref authority
    ~placement ~contents:[ operand ])

(* A call of [callee] passing [argument], at [line], whose result is
   dropped. *)
let call line callee argument =
  bind line [ fresh "r" u32 ] (Core_ir.call authority
    ~callee ~region:None ~arguments:[ argument ] ~contract:None)

let call_value line callee argument =
  bind line [ fresh "r" u32 ]
    (Core_ir.call_value authority
      ~callee ~applied:Function_value ~region:None ~arguments:[ argument ])

(* A closure of [code], of type [leaf], built at [placement] at [line]. *)
let closure ?(leaf = value_type) line code placement =
  let value = fresh "closure" leaf in
  (value, bind line [ value ] (Core_ir.fn authority
    ~code ~placement ~captures:[]))

(* A region opened at [line] around [inner region]. *)
let in_region line inner =
  let region = Core_name.region authority names (Block "r") (at line) in
  bind line [] (Core_ir.region_block authority
    ~region ~limit:(Stated (Exact.of_int 64))
    ~body:{ bindings = inner region; result = [] })

(* A ref placed in a region opened around it. *)
let region_ref line = in_region line (fun region -> [ new_ref line (Core_ir.in_region authority region) (one 1) ])

(* A function of one parameter leaf of [parameter] type and one [u32]
   result: [bindings], then the result [1]. *)
let func ?(parameter = u32) name bindings : Core_ir.func =
  let p = fresh "p" parameter in
  Core_ir.func authority ~region:None
    ~name
    ~parameters:[ p ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:[ parameter ] ~results:[ u32 ])
    ~annotations:[]
    ~body:({ bindings = bindings p; result = [ one 1 ] })

(* A function that ignores its parameter. *)
let plain ?parameter name bindings = func ?parameter name (fun _ -> bindings)

let validated functions =
  let program : Core_ir.program = { datatypes = []; functions; entries = []; objects = [] } in
  match Core_check.check program with
  | Ok checked -> checked
  | Error failure ->
      Alcotest.failf "refused (%s: %s):\n%s"
        (Core_check.invariant_name failure.invariant)
        failure.what (Core_print.program program)

let summary functions =
  match Layout.program [] with
  | Ok layout -> Effect_summary.program layout (validated functions)
  | Error _ -> Alcotest.fail "no layout"

(* A witness as the names of the functions its calls enter, then the
   operation and its line, or "none". *)
let witness_text summary func kind =
  match Effect_summary.witness summary func kind with
  | None -> "none"
  | Some { calls; then_in = _; operation; placed_by = _; span } ->
      let entered = List.map (fun (call : Effect_summary.call) -> Core_name.func_name call.callee) calls in
      Printf.sprintf "%s%s at %d"
        (String.concat "" (List.map (fun name -> name ^ " -> ") entered))
        operation span.start.line

let expect summary func ~heap ~region =
  let name = Core_name.func_name func in
  Alcotest.(check string) (name ^ " on the heap") heap
    (witness_text summary func Heap_allocation);
  Alcotest.(check string) (name ^ " in a region") region
    (witness_text summary func Region_allocation)

let named name = Core_name.func names name (at 1)

(* c allocates; b calls c; a calls b, then c; d calls b. *)
let a = named "a"
let b = named "b"
let c = named "c"
let d = named "d"

let chain () =
  [
    plain a [ call 10 b (one 1); call 11 c (one 1) ];
    plain b [ call 20 c (one 1) ];
    plain c [ new_ref 30 (Core_ir.heap authority) (one 1) ];
    plain d [ call 40 b (one 1) ];
  ]

let shortest_chain () =
  let summary = summary (chain ()) in
  expect summary c ~heap:"a ref at 30" ~region:"none";
  expect summary b ~heap:"c -> a ref at 30" ~region:"none";
  expect summary a ~heap:"c -> a ref at 30" ~region:"none";
  expect summary d ~heap:"b -> c -> a ref at 30" ~region:"none"

let recursion () =
  let loop = named "loop" and grow = named "grow" in
  let summary =
    summary
      [
        plain loop [ call 49 loop (one 1) ];
        plain grow [ new_ref 50 (Core_ir.heap authority) (one 1); call 51 grow (one 1) ];
      ]
  in
  expect summary loop ~heap:"none" ~region:"none";
  expect summary grow ~heap:"a ref at 50" ~region:"none"

let mutual_recursion () =
  let even = named "even" and odd = named "odd" and leaf = named "leaf" in
  let ping = named "ping" and pong = named "pong" in
  let summary =
    summary
      [
        plain even [ call 59 odd (one 1) ];
        plain odd [ call 60 leaf (one 1); call 62 even (one 1) ];
        plain leaf [ region_ref 61 ];
        plain ping [ call 70 pong (one 1) ];
        plain pong [ call 71 ping (one 1) ];
      ]
  in
  expect summary even ~heap:"none" ~region:"odd -> leaf -> a ref at 61";
  expect summary odd ~heap:"none" ~region:"leaf -> a ref at 61";
  expect summary ping ~heap:"none" ~region:"none";
  expect summary pong ~heap:"none" ~region:"none"

(* Building a closure allocates it, at its placement, and does not run its
   code. *)
let closures () =
  let body = named "body" and builds = named "builds" and placed = named "placed" in
  let _, on_heap = closure 80 body (Core_ir.heap authority) in
  let summary =
    summary
      [
        plain body [ new_ref 82 (Core_ir.heap authority) (one 1) ];
        plain builds [ on_heap ];
        plain placed [ in_region 81 (fun region -> [ snd (closure 81 body (Core_ir.in_region authority region)) ]) ];
      ]
  in
  expect summary builds ~heap:"a closure of body at 80" ~region:"none";
  expect summary placed ~heap:"none" ~region:"a closure of body at 81"

(* A call through a function value may enter every closure code of the
   value's type and no other: [heavy] and [pure] are closure code of its
   type; [other] (which allocates in a region) is closure code of another
   type, and [lone] (which allocates in a region too) is of the value's
   type but only ever called directly. *)
let calls_through_values () =
  let heavy = named "heavy" and pure = named "pure" and other = named "other" in
  let lone = named "lone" and makes = named "makes" in
  let apply = named "apply" and builds_and_calls = named "builds_and_calls" in
  let other_type : Core_type.leaf =
    Function (Core_type.unmarked_function ~parameters:[ Bool ] ~results:[ u32 ])
  in
  let built, build = closure 92 pure (Core_ir.heap authority) in
  let summary =
    summary
      [
        plain pure [];
        plain heavy [ new_ref 90 (Core_ir.heap authority) (one 1) ];
        plain ~parameter:Bool other [ region_ref 91 ];
        plain lone [ region_ref 96 ];
        plain makes
          [
            snd (closure 97 heavy (Core_ir.heap authority));
            snd (closure ~leaf:other_type 97 other (Core_ir.heap authority));
            call 97 lone (one 1);
          ];
        func ~parameter:value_type apply (fun f -> [ call_value 93 (Var f) (one 1) ]);
        plain builds_and_calls [ build; call_value 95 (Var built) (one 1) ];
      ]
  in
  expect summary apply ~heap:"heavy -> a ref at 90" ~region:"none";
  (* its own closure comes first: the shortest witness *)
  expect summary builds_and_calls ~heap:"a closure of pure at 92" ~region:"none"

(* An entry gets its parameters from outside the program, a captured one as
   its own, so what it calls can be any code of the type. *)
let entry_parameters () =
  let judged ~captured =
    let heavy = named "heavy" and main = named "main" in
    let f = fresh "f" value_type in
    let entry =
      Core_ir.func authority ~region:None ~name:main ~parameters:[ f ]
        ~captured:(if captured then [ { variable = "f"; leaves = 1; known = None } ] else [])
        ~results:[ u32 ]
        ~marks:(Core_type.unmarked ~parameters:(if captured then [] else [ value_type ]) ~results:[ u32 ])
        ~annotations:[]
        ~body:
          { bindings =
              [ snd (closure 140 heavy (Core_ir.heap authority)); call_value 141 (Var f) (one 1) ];
            result = [ one 1 ] }
    in
    let program : Core_ir.program =
      { datatypes = []; functions = [ entry; plain heavy [ region_ref 142 ] ]; entries = [ main ];
        objects = [] }
    in
    match (Core_check.check program, Layout.program []) with
    | Ok checked, Ok layout ->
        expect (Effect_summary.program layout checked) main ~heap:"a closure of heavy at 140"
          ~region:"heavy -> a ref at 142"
    | Error failure, _ -> Alcotest.failf "refused: %s" failure.what
    | Ok _, Error _ -> Alcotest.fail "no layout"
  in
  judged ~captured:false;
  judged ~captured:true

(* Of two chains as short from [top] to [heavy], one through a parameter
   (in [through]) and one passing an environment (in [direct]), the witness is
   the same whichever function the program declares first. *)
let ties () =
  let program ~through_first =
    let heavy = named "heavy" in
    let through = named "through" and direct = named "direct" and top = named "top" in
    let environment, build = closure 121 heavy (Core_ir.heap authority) in
    let through_func =
      func ~parameter:value_type through (fun f -> [ call_value 122 (Var f) (one 1) ])
    and direct_func =
      func ~parameter:value_type direct (fun _ ->
          [
            build;
            bind 123 [ fresh "r" u32 ]
              (Core_ir.call_with_environment authority
                ~callee:heavy ~region:None ~environment:(Var environment)
                ~arguments:[ one 1 ]);
          ])
    in
    let callers = if through_first then [ through_func; direct_func ] else [ direct_func; through_func ] in
    let summary =
      summary
        ((plain heavy [ region_ref 120 ] :: callers)
        @ [ func ~parameter:value_type top (fun f -> [ call 124 direct (Var f); call 125 through (Var f) ]) ])
    in
    (summary, top)
  in
  let summary, top = program ~through_first:true in
  expect summary top ~heap:"direct -> a closure of heavy at 121"
    ~region:"through -> heavy -> a ref at 120";
  let summary, top = program ~through_first:false in
  expect summary top ~heap:"direct -> a closure of heavy at 121"
    ~region:"through -> heavy -> a ref at 120"

(* Counting tests: the steps the summaries take grow with the calls plus the
   codes, never with their product, and with the calls that pass a function
   value on, never with those times the values. *)

let steps functions = Effect_summary.steps (summary functions)

(* [calls] calls through values of one type with [codes] closure codes of it,
   which one function builds; every code allocates, so each is reached. *)
let value_calls ~calls ~codes =
  let code_names = List.init codes (fun i -> named (Printf.sprintf "code%d" i)) in
  let code name = plain name [ new_ref 130 (Core_ir.heap authority) (one 1) ] in
  let builds =
    plain (named "builds")
      (List.map (fun name -> snd (closure 131 name (Core_ir.heap authority))) code_names)
  and applies i =
    func ~parameter:value_type (named (Printf.sprintf "applies%d" i)) (fun f ->
        [ call_value 132 (Var f) (one 1) ])
  in
  List.map code code_names @ (builds :: List.init calls applies)

(* [chain] functions that each pass their parameter to the next, the last of
   which calls it, and [callers] that each give the first a closure of their
   own. *)
let passed_on ~chain ~callers =
  let names = Array.init chain (fun i -> named (Printf.sprintf "pass%d" i)) in
  let passes i =
    func ~parameter:value_type names.(i) (fun f ->
        if i + 1 < chain then [ call 133 names.(i + 1) (Var f) ] else [ call_value 134 (Var f) (one 1) ])
  and caller i =
    let code = named (Printf.sprintf "given%d" i) in
    let value, build = closure 135 code (Core_ir.heap authority) in
    [ plain code [ region_ref 136 ];
      plain (named (Printf.sprintf "caller%d" i)) [ build; call 137 names.(0) (Var value) ] ]
  in
  List.init chain passes @ List.concat (List.init callers caller)

let step_counts () =
  let linear name program =
    let at first second = steps (program first second) in
    let base = at 10 10 in
    let first = at 110 10 - base and second = at 10 110 - base in
    Alcotest.(check int) (name ^ ": the sum of the two") (base + (3 * first) + (2 * second)) (at 310 210);
    (first / 100, second / 100)
  in
  let figures = Alcotest.(pair int int) in
  Alcotest.(check figures) "for each call through a value, and each code" (6, 7)
    (linear "calls and codes" (fun calls codes -> value_calls ~calls ~codes));
  Alcotest.(check figures) "for each call that passes a value on, and each that gives one" (5, 16)
    (linear "a chain and its callers" (fun chain callers -> passed_on ~chain ~callers))

(* [functions] with each function [annotated] names carrying its
   annotations, each written at its line. *)
let annotating annotated (functions : Core_ir.func list) =
  List.map
    (fun (func : Core_ir.func) ->
      match List.assoc_opt (Core_name.func_name func.name) annotated with
      | None -> func
      | Some written ->
          Core_ir.func authority ~name:func.name ~region:func.region ~parameters:func.parameters
            ~captured:func.captured ~results:func.results ~marks:func.marks
            ~annotations:
              (List.map
                 (fun (annotation, line) -> { Core_ir.annotation; span = at line })
                 written)
            ~body:func.body)
    functions

let checked layout program = List.map Effect_summary.describe (Effect_summary.check layout program)

(* The violations of the annotations [annotated] puts on [functions]. *)
let violations annotated functions =
  match Layout.program [] with
  | Ok layout -> checked layout (validated (annotating annotated functions))
  | Error _ -> Alcotest.fail "no layout"

(* What a refusal of [@noheap] ends with. *)
let instead = "; allocate it in a region, as in `(x :: xs) at r`, or leave @noheap off the function"

(* What a refusal of [@noalloc] ends with. *)
let nowhere =
  "; a region does not help, as @noalloc forbids allocation there too: allocate nothing in the \
   function, or leave @noalloc off it"

let annotations () =
  let both = named "both" and regional = named "regional" in
  let functions =
    chain () @ [ plain regional [ region_ref 100 ]; plain both [ new_ref 101 (Core_ir.heap authority) (one 1); region_ref 102 ] ]
  in
  let check name expected annotated = Alcotest.(check (list string)) name expected (violations annotated functions) in
  check "@noheap through a chain"
    [ "d is annotated @noheap, but d -> b -> c -> a ref allocates on the heap at test.sml:30:1" ^ instead ]
    [ ("d", [ (Annotation.Noheap, 1) ]) ];
  check "@noheap allows a region" [] [ ("regional", [ (Annotation.Noheap, 2) ]) ];
  check "@noalloc forbids a region"
    [ "regional is annotated @noalloc, but regional -> a ref allocates in a region at test.sml:100:1" ^ nowhere ]
    [ ("regional", [ (Annotation.Noalloc, 3) ]) ];
  check "@noalloc: both kinds, in order"
    [
      "both is annotated @noalloc, but both -> a ref allocates on the heap at test.sml:101:1" ^ nowhere;
      "both is annotated @noalloc, but both -> a ref allocates in a region at test.sml:102:1" ^ nowhere;
    ]
    [ ("both", [ (Annotation.Noalloc, 4) ]) ];
  check "@nosuspend: no computation waits" [] [ ("both", [ (Annotation.Nosuspend, 5) ]) ];
  check "in the order of the functions, each kind once"
    [
      "b is annotated @noalloc, but b -> c -> a ref allocates on the heap at test.sml:30:1" ^ nowhere;
      "c is annotated @noheap, but c -> a ref allocates on the heap at test.sml:30:1" ^ instead;
    ]
    [ ("c", [ (Annotation.Noheap, 6) ]); ("regional", [ (Annotation.Noheap, 7) ]);
      ("b", [ (Annotation.Noalloc, 8); (Annotation.Noheap, 9) ]) ]

(* Arrays at each placement, and a direct call that passes a closure as
   the environment: building the closure is the caller's heap allocation,
   and the call enters [body], which allocates in a region. *)
let arrays_and_environments () =
  let heap_array = named "heap_array" and placed_array = named "placed_array" in
  let zeroed = named "zeroed" and body = named "body" in
  let with_environment = named "with_environment" in
  let length = Core_ir.Constant (Integer { integer = I32; value = Exact.of_int 4 }) in
  let new_array line placement =
    bind line [ fresh "array" (Array [ u32 ]) ] (Core_ir.new_array authority
      ~placement ~length ~initial:[ one 1 ])
  in
  let environment, build = closure 112 body (Core_ir.heap authority) in
  let summary =
    summary
      [
        plain heap_array [ new_array 110 (Core_ir.placed (Core_ir.heap authority)) ];
        plain placed_array [ in_region 111 (fun region -> [ new_array 111 (Core_ir.placed (Core_ir.in_region authority region)) ]) ];
        plain zeroed
          [
            bind 113 [ fresh "array" (Array [ u32 ]) ]
              (Core_ir.new_zeroed_array authority
                ~placement:(Core_ir.heap authority) ~length ~element:[ u32 ]);
          ];
        plain body [ region_ref 115 ];
        plain with_environment
          [
            build;
            bind 116 [ fresh "r" u32 ]
              (Core_ir.call_with_environment authority
                ~callee:body ~region:None ~environment:(Var environment)
                ~arguments:[ one 1 ]);
          ];
      ]
  in
  expect summary heap_array ~heap:"an array at 110" ~region:"none";
  expect summary placed_array ~heap:"none" ~region:"an array at 111";
  expect summary zeroed ~heap:"an array at 113" ~region:"none";
  expect summary with_environment ~heap:"a closure of body at 112" ~region:"body -> a ref at 115"

(* Source programs *)

let typed text =
  match Parse.program ~path:"test.sml" text with
  | Error error -> Alcotest.fail (Parse.describe error)
  | Ok parsed -> (
      match Ssa_pipeline.typed parsed with
      | Error message -> Alcotest.fail message
      | Ok closed -> closed)

(* The program the effect check reads, which the locality rules accepted,
   and its summary. *)
let accepted closed =
  match Ssa_pipeline.accepted closed with
  | Ok (layout, accepted) -> (accepted, Effect_summary.program layout accepted)
  | Error message -> Alcotest.fail message

(* The one function of [functions] named [name]. *)
let one_named functions name_of name print =
  match List.filter (fun func -> Core_name.func_name (name_of func) = name) functions with
  | [ func ] -> name_of func
  | found -> Alcotest.failf "%d functions %s:\n%s" (List.length found) name (print ())

let function_named checked name =
  let program = Core_check.program checked in
  one_named program.functions
    (fun (func : Core_ir.func) -> func.name)
    name
    (fun () -> Core_print.program program)

(* [Node] is built as an object; [Leaf], a boxed datatype's null, and a
   tuple, spread into leaves, are not. *)
let constructors () =
  let accepted, summary =
    accepted
      (typed
         "datatype tree = Leaf | Node of tree * int\n\
          fun node (t, n) = Node (t, n)\n\
          fun leaf (n : int) = if n > 0 then Leaf else Leaf\n\
          fun pair (n : int) = (n, n + 1)\n\
          fun build n = size (node (leaf n, #1 (pair n))) + size (node (Leaf, n))\n\
          and size t = case t of Leaf => 0 | Node (_, n) => n\n\
          fun main () = build 3 + build 4 + size (leaf 5) + #2 (pair 6)\n")
  in
  let expect name heap = expect summary (function_named accepted name) ~heap ~region:"none" in
  expect "node" "the constructor Node at 2";
  expect "leaf" "none";
  expect "pair" "none";
  expect "size" "none";
  expect "build" "node -> the constructor Node at 2";
  expect "main" "build -> node -> the constructor Node at 2"

(* [decode] and [rx] are each called from one place, so SSA construction
   builds them into their callers' blocks; the summaries, taken before,
   still check them and name them in a path. *)
let built_in_place () =
  let closed =
    typed
      "datatype list = Nil | Cons of int * list\n\
       fun double xs = case xs of Nil => Nil | Cons (x, r) => Cons (x * 2, double r)\n\
       fun decode xs = double xs\n\
       @noheap fun rx xs = case decode xs of Nil => 0 | Cons (x, _) => x\n\
       fun main () = rx (Cons (1, Nil))\n"
  in
  (match Ssa_pipeline.compiled Ssa_build.Jump_to_entry closed with
  | Error message -> Alcotest.fail message
  | Ok (_, _, checked) ->
      let ssa_names =
        List.map
          (fun (func : Ssa_ir.func) -> Core_name.func_name func.name)
          (Ssa_check.program checked).functions
      in
      Alcotest.(check (list string)) "construction builds rx and decode in place" []
        (List.filter (fun name -> name = "rx" || name = "decode") ssa_names));
  match Ssa_pipeline.accepted closed with
  | Error message -> Alcotest.fail message
  | Ok (layout, accepted) ->
      Alcotest.(check (list string)) "rx's violation names decode"
        [
          "rx is annotated @noheap, but rx -> decode -> double -> the constructor Cons allocates on \
           the heap at test.sml:2:56" ^ instead;
        ]
        (checked layout accepted)

(* [main]'s full application of the curried [add] calls [add] and applies
   the closure its [fn] builds, so [main] is held to that closure, whatever
   arity raising later makes of the call.  [unused] would break its
   annotation, but no entry reaches it, so it has no instance and is not
   checked. *)
let curried_application () =
  let text =
    "fun add (a : int) = fn (b : int) => a + b\n\
     @noheap fun main () = add 1 2\n\
     @noheap fun unused (n : int) = fn (m : int) => n + m\n"
  in
  let layout, accepted =
    match Ssa_pipeline.accepted (typed text) with
    | Ok pair -> pair
    | Error message -> Alcotest.fail message
  in
  match checked layout accepted with
  | [ text ] ->
      let prefix = "main is annotated @noheap, but main -> add -> a closure of " in
      Alcotest.(check string) "main's closure" prefix (String.sub text 0 (String.length prefix))
  | texts -> Alcotest.failf "violations: %s" (String.concat "; " texts)

(* [each] calls [once], which calls its parameter, at every number: the
   annotation holds for what the program gives them, whatever another function
   of the parameter's type does. *)
let given_functions () =
  let program given =
    Printf.sprintf
      "fun once (f, n : int) : int = f n\n\
       @noalloc fun each (f, n) = if n = 0 then 0 else once (f, n) + each (f, n - 1)\n\
       fun next n = n + 1\n\
       datatype list = Nil | Cons of int * list\n\
       fun boxed n = case Cons (n, Nil) of Cons (m, _) => m | Nil => 0\n\
       fun main () = each (%s, 3) + once (boxed, 1)\n"
      given
  in
  let judged given =
    match Ssa_pipeline.accepted (typed (program given)) with
    | Error message -> Alcotest.fail message
    | Ok (layout, accepted) -> checked layout accepted
  in
  Alcotest.(check (list string)) "given what allocates nothing" [] (judged "next");
  Alcotest.(check (list string)) "given what allocates"
    [ "each is annotated @noalloc, but each -> once -> boxed -> boxed -> the constructor Cons \
       allocates on the heap at test.sml:5:20" ^ nowhere ]
    (judged "boxed")

let () =
  Alcotest.run "effects"
    [
      ( "propagation",
        [
          Alcotest.test_case "the shortest chain" `Quick shortest_chain;
          Alcotest.test_case "recursion" `Quick recursion;
          Alcotest.test_case "mutual recursion" `Quick mutual_recursion;
          Alcotest.test_case "closures" `Quick closures;
          Alcotest.test_case "calls through values" `Quick calls_through_values;
          Alcotest.test_case "the parameters of an entry" `Quick entry_parameters;
          Alcotest.test_case "chains as short" `Quick ties;
          Alcotest.test_case "steps of calls and values" `Quick step_counts;
          Alcotest.test_case "arrays and environments" `Quick arrays_and_environments;
        ] );
      ( "annotations",
        [
          Alcotest.test_case "violations" `Quick annotations;
        ] );
      ( "source",
        [
          Alcotest.test_case "constructors" `Quick constructors;
          Alcotest.test_case "a function built in place" `Quick built_in_place;
          Alcotest.test_case "a curried function fully applied" `Quick curried_application;
          Alcotest.test_case "a function given functions" `Quick given_functions;
        ] );
    ]
