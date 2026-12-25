(* Tests of Known_closures on small hand-built core programs: which
   captures it marks known, whether a call through such a capture becomes
   a direct call of its code, and that Core_check accepts what it gives.

   Every program has closure code [pick] (and [other]), each [fun n => n],
   an entry [main] making closures of them and calling direct code that
   holds one closure as its capture [c], of one leaf, and calls through
   it. *)

let at = { Span.file = Source_text.path "test.sml";
           start = { line = 1; column = 1 };
           stop = { line = 1; column = 2 } }

let names, authority = Core_name.program_names ()

let u32 : Core_type.leaf = Integer U32

let one : Core_ir.operand =
  Constant (Integer { integer = U32; value = Exact.of_int 1 })

(* The type of a closure of [pick] or [other]. *)
let closure : Core_type.leaf =
  Function (Core_type.unmarked_function ~parameters:[ u32 ] ~results:[ u32 ])

let var name leaf = Core_name.var names name leaf at

let func name = Core_name.func names name at

let bind defined computation : Core_ir.binding =
  { defined; computation; span = at }

(* [fun n => n], closure code. *)
let code name : Core_ir.func =
  let n = var "n" u32 in
  Core_ir.func authority ~region:None
    ~name
    ~parameters:[ n ]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:Core_type.{ parameter_marks = [ Plain ]; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:({ bindings = []; result = [ Var n ] })

(* A function [name] of own parameters [own] and one capture [c], a
   closure: its body is [bindings c], then a call through [c], written as
   [applied] (a known name unless said), whose result it gives. *)
let holder ?(applied = Core_ir.Known_name) name ~own bindings : Core_ir.func =
  let c = var "c" closure and r = var "r" u32 in
  Core_ir.func authority ~region:None
    ~name
    ~parameters:(own @ [ c ])
    ~captured:[ { variable = "c"; leaves = 1; known = None } ]
    ~results:[ u32 ]
    ~marks:(Core_type.unmarked ~parameters:own ~results:[ u32 ])
    ~annotations:[]
    ~body:
      ({
        bindings =
          bindings c
          @ [ bind [ r ] (Core_ir.call_value authority
            ~region:None ~callee:(Var c) ~applied ~arguments:[ one ]) ];
        result = [ Var r ];
      })

(* A binding calling [callee] with [arguments], its result unused. *)
let call callee arguments =
  bind [ var "s" u32 ] (Core_ir.call authority
    ~callee ~region:None ~arguments ~contract:None)

(* The entry: a closure of each of [codes], then [calls closures]. *)
let main name codes calls : Core_ir.func =
  let closures = List.map (fun _ -> var "k" closure) codes in
  Core_ir.func authority ~region:None
    ~name
    ~parameters:[]
    ~captured:[]
    ~results:[ u32 ]
    ~marks:Core_type.{ parameter_marks = []; result_marks = [ Plain ] }
    ~annotations:[]
    ~body:
      ({
        bindings =
          List.map2
            (fun closure code -> bind [ closure ] (Core_ir.fn authority
              ~code ~placement:(Core_ir.heap authority) ~captures:[]))
            closures codes
          @ calls closures;
        result = [ one ];
      })

let validated_exn program =
  match Core_check.check program with
  | Ok validated -> validated
  | Error failure ->
      Alcotest.failf "refused: %s: %s"
        (Core_check.invariant_name failure.invariant)
        failure.what

(* [program] as the driver takes it: marked by Known_closures as lowering
   ends, validated, then the calls [calls] names (those of a known name
   unless said) made direct from the validated identities, validated
   again. *)
let derived ?(calls = Known_closures.Known_names) (program : Core_ir.program) =
  let lowered = validated_exn (Known_closures.program program) in
  Core_check.program
    (validated_exn (Known_closures.direct_calls calls lowered))

let declaration (program : Core_ir.program) name =
  List.find
    (fun (func : Core_ir.func) -> Core_name.same_func func.name name)
    program.functions

(* What [name]'s captures are known to hold, and how its last binding, the
   call through its capture, calls. *)
let marks program name =
  let func = declaration program name in
  let known =
    List.map
      (fun (capture : Core_ir.capture) ->
        Option.fold ~none:"unknown" ~some:Core_name.func_text capture.known)
      func.captured
  in
  let last = List.nth func.body.bindings (List.length func.body.bindings - 1) in
  let call =
    match last.computation with
    | Call_with_environment { callee; region = _; environment = _; arguments = _ } ->
        "direct call of " ^ Core_name.func_text callee
    | Call_value _ -> "call through a value"
    | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _ | Fn _
    | Construct _ | New_ref _ | Read_ref _ | Write_ref _ | New_array _
    | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
    | Length _
    | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
        "another computation"
  in
  known @ [ call ]

let expect_marks program name expected =
  Alcotest.(check (list string))
    (Core_name.func_text name) expected (marks program name)

let program ?(entries = []) functions : Core_ir.program =
  { datatypes = []; functions; entries; objects = [] }

let pick = func "pick"

let other = func "other"

let direct_of_pick = "direct call of " ^ Core_name.func_text pick

(* Every site gives [user] a closure of [pick]: known, the call direct. *)
let one_code () =
  let main_name = func "main" and user = func "user" in
  let p =
    derived
      (program ~entries:[ main_name ]
         [
           main main_name [ pick ] (fun ks ->
               List.map (fun k -> call user [ Var k ]) ks);
           holder user ~own:[] (fun _ -> []);
           code pick;
         ])
  in
  expect_marks p user [ Core_name.func_text pick; direct_of_pick ]

(* A call through a known closure that the source wrote as a function
   value, an alias bound inside a function: the capture is known, and
   the call is made direct only once every call is. *)
let function_value () =
  let main_name = func "main" and user = func "user" in
  let built calls =
    derived ~calls
      (program ~entries:[ main_name ]
         [
           main main_name [ pick ] (fun ks ->
               List.map (fun k -> call user [ Var k ]) ks);
           holder ~applied:Function_value user ~own:[] (fun _ -> []);
           code pick;
         ])
  in
  expect_marks (built Known_names) user
    [ Core_name.func_text pick; "call through a value" ];
  expect_marks (built All) user [ Core_name.func_text pick; direct_of_pick ]

(* The one site gives [user] the constant closure of [pick]: known, and
   the call direct. *)
let constant_closure () =
  let main_name = func "main" and user = func "user" in
  let p =
    derived ~calls:All
      {
        (program ~entries:[ main_name ]
           [
             main main_name [] (fun _ ->
                 [ call user [ Constant (Object { object_id = 0; object_type = closure }) ] ]);
             holder ~applied:Function_value user ~own:[] (fun _ -> []);
             code pick;
           ])
        with
        objects = [ { object_id = 0; object_type = closure; contents = Closure pick; span = at } ];
      }
  in
  expect_marks p user [ Core_name.func_text pick; direct_of_pick ]

(* Two sites give [user] closures of two codes: not known. *)
let two_codes () =
  let main_name = func "main" and user = func "user" in
  let p =
    derived
      (program ~entries:[ main_name ]
         [
           main main_name [ pick; other ] (fun ks ->
               List.map (fun k -> call user [ Var k ]) ks);
           holder user ~own:[] (fun _ -> []);
           code pick;
           code other;
         ])
  in
  expect_marks p user [ "unknown"; "call through a value" ]

(* [dead] is never called and passes its own capture on to [user]: no
   value reaches [dead]'s capture, so it is not known, and neither is
   [user]'s, which [dead] gives a value Core_check does not know. *)
let unreached_capture () =
  let main_name = func "main" and user = func "user" and dead = func "dead" in
  let p =
    derived
      (program ~entries:[ main_name ]
         [
           main main_name [ pick ] (fun ks ->
               List.map (fun k -> call user [ Var k ]) ks);
           holder user ~own:[] (fun _ -> []);
           holder dead ~own:[] (fun c -> [ call user [ Var c ] ]);
           code pick;
         ])
  in
  expect_marks p user [ "unknown"; "call through a value" ];
  expect_marks p dead [ "unknown"; "call through a value" ]

(* [loop] passes its own capture on to itself: the only other site gives
   a closure of [pick], so it stays known. *)
let self_passing_capture () =
  let main_name = func "main" and loop = func "loop" in
  let n = var "n" u32 in
  let p =
    derived
      (program ~entries:[ main_name ]
         [
           main main_name [ pick ] (fun ks ->
               List.map (fun k -> call loop [ one; Var k ]) ks);
           holder loop ~own:[ n ] (fun c -> [ call loop [ Var n; Var c ] ]);
           code pick;
         ])
  in
  expect_marks p loop [ Core_name.func_text pick; direct_of_pick ]

(* An entry's arguments come from outside: its capture is not known
   though every call in the program gives it a closure of [pick]. *)
let entry_capture () =
  let main_name = func "main" and user = func "user" in
  let p =
    derived
      (program ~entries:[ main_name; user ]
         [
           main main_name [ pick ] (fun ks ->
               List.map (fun k -> call user [ Var k ]) ks);
           holder user ~own:[] (fun _ -> []);
           code pick;
         ])
  in
  expect_marks p user [ "unknown"; "call through a value" ]

(* The rewrite after validation reads the identities the validated program
   carries and solves nothing again: [user]'s capture, which the fixpoint
   would find known, was left unmarked here, as a valid program may leave
   it, so the call through it stays a call through a value; with the mark
   the fixpoint gives, it becomes direct. *)
let reads_validated_marks () =
  let main_name = func "main" and user = func "user" in
  let source =
    program ~entries:[ main_name ]
      [
        main main_name [ pick ] (fun ks ->
            List.map (fun k -> call user [ Var k ]) ks);
        holder ~applied:Function_value user ~own:[] (fun _ -> []);
        code pick;
      ]
  in
  let rewritten validated =
    Core_check.program
      (validated_exn (Known_closures.direct_calls All validated))
  in
  expect_marks (rewritten (validated_exn source)) user
    [ "unknown"; "call through a value" ];
  expect_marks
    (rewritten (validated_exn (Known_closures.program source)))
    user
    [ Core_name.func_text pick; direct_of_pick ]

let () =
  Alcotest.run "known_closures"
    [
      ( "captures",
        [
          Alcotest.test_case "one code reaching it: known" `Quick one_code;
          Alcotest.test_case "a call through a function value: direct only for all" `Quick
            function_value;
          Alcotest.test_case "a constant closure reaching it: known" `Quick constant_closure;
          Alcotest.test_case "two codes: not known" `Quick two_codes;
          Alcotest.test_case "unreached: not known, nor what it reaches"
            `Quick unreached_capture;
          Alcotest.test_case "passed on to itself: known" `Quick
            self_passing_capture;
          Alcotest.test_case "of an entry: not known" `Quick entry_capture;
          Alcotest.test_case "the rewrite reads the validated marks" `Quick
            reads_validated_marks;
        ] );
    ]
