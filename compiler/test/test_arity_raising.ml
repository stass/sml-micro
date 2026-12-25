(* Tests of Arity_raising through lowering.  The counting test: in [f],
   which applies curried functions fully, the calls through a function
   value, with the pass on and under its off switch [Keep_arity]; in each
   clone, the closures it builds and the calls through a value it makes,
   a recursive one included; and each curried function with its [fn]
   still there, still building its closure, for the uses as values that
   [v] makes.  Each program is one Core_check accepts before and after the
   pass. *)

let parse_exn text =
  match Parse.program ~path:"test.sml" text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let checked_exn program =
  match Core_check.check program with
  | Ok _ -> program
  | Error failure ->
      Alcotest.fail (Core_check.invariant_name failure.invariant ^ ": " ^ failure.what)

(* The layout of the core program of [text] after the Basis, entered at
   [main], and that program raised under [switch]. *)
let raised_with_layout switch text =
  let closed =
    match Basis_fixture.closed (parse_exn text) with
    | Ok closed -> closed
    | Error error -> Alcotest.fail (Type_error.describe error)
  in
  let checked =
    match Match_check.closed closed with
    | Ok checked -> checked
    | Error errors ->
        Alcotest.fail (String.concat "\n" (List.map Match_check.describe errors))
  in
  let written =
    match Write_back.program checked with
    | Ok written -> written
    | Error stopped -> Alcotest.fail (Eval.describe_stop stopped)
  in
  let names, authority = Core_name.program_names () in
  match Mono.program names written [ { qualifiers = []; name = "main" } ] with
  | Error error -> Alcotest.fail (Mono.describe_error error)
  | Ok mono -> (
      let expansion = Combinator_expansion.of_checked checked in
      match Lower.program authority expansion mono with
      | Error error -> Alcotest.fail (Lower.describe_error error)
      | Ok program ->
          let layout = Mono.layout mono in
          (match Arity_raising.program switch names layout (checked_exn program) with
          | Ok raised -> (layout, Core_check.program raised)
          | Error failure ->
              Alcotest.fail
                (Core_check.invariant_name failure.invariant ^ ": " ^ failure.what)))

(* The core program of [text] raised under [switch]. *)
let raised switch text = snd (raised_with_layout switch text)

(* Every computation of [block], those of its nested blocks included. *)
let computations (block : Core_ir.block) =
  List.map (fun (binding : Core_ir.binding) -> binding.computation) (Core_tree.bindings block)

(* The closures [func] builds and its calls through a function value. *)
let counts (func : Core_ir.func) =
  List.fold_left
    (fun (closures, value_calls) (computation : Core_ir.computation) ->
      match computation with
      | Fn _ -> (closures + 1, value_calls)
      | Call_value _ -> (closures, value_calls + 1)
      | Operation _ | Integer_operation _ | Convert _ | Fault _ | Call _
      | Call_with_environment _ | Construct _ | New_ref _ | Read_ref _ | Write_ref _
      | New_array _ | New_zeroed_array _ | Freeze _ | Read_element _ | Write_element _
      | Length _
      | Load_window _ | Reverse_bytes _ | Check_field _ | Build _ | Build_step _ | Message_step _ | Match _ | Decide _ | Region_block _ | Scoped_call _ ->
          (closures, value_calls))
    (0, 0) (computations func.body)

let function_named (program : Core_ir.program) name =
  match
    List.find_opt
      (fun (func : Core_ir.func) -> Core_name.func_name func.name = name)
      program.functions
  with
  | Some func -> func
  | None -> Alcotest.fail ("no function " ^ name)

(* [f] applies each curried function fully: one of two arguments, one of
   three, a top-level [val] of nested [fn]s and a recursive one; [v] uses
   [add] as a value, partially applied and kept. *)
let program =
  {|fun add (a : int) = fn (b : int) => a + b
fun add3 (a : int) = fn (b : int) => fn (c : int) => a + b + c
val pick = fn (a : int) => fn (b : int) => a * b
fun sum (n : int) = fn (acc : int) => if n = 0 then acc else sum (n - 1) (acc + n)
fun f (k : int) = add k 1 + add3 k 2 3 + pick k 4 + sum k 0
fun v (k : int) = let val h = add k in h 1 + h 2 end
fun main () = f 3 + v 4
|}

let curried = [ "add"; "add3"; "pick"; "sum" ]

let counted () =
  let on = raised Raise program and off = raised Keep_arity program in
  Alcotest.(check (pair int int)) "f, raised" (0, 0) (counts (function_named on "f"));
  Alcotest.(check (pair int int)) "f, kept" (0, 5) (counts (function_named off "f"));
  Alcotest.(check (pair int int)) "v, raised" (0, 2) (counts (function_named on "v"));
  (* The clones: of [add]'s, [add3]'s inner, [pick]'s and [sum]'s [fn];
     [add3]'s outer [fn] is applied only on the way to its inner one. *)
  let clones = List.filteri (fun i _ -> i >= List.length off.functions) on.functions in
  Alcotest.(check int) "clones" 4 (List.length clones);
  Alcotest.(check int) "functions before the clones" (List.length off.functions)
    (List.length on.functions - List.length clones);
  List.iter
    (fun (clone : Core_ir.func) ->
      Alcotest.(check (pair int int))
        ("clone of " ^ Core_name.func_name clone.name)
        (0, 0) (counts clone))
    clones;
  List.iter
    (fun name ->
      Alcotest.(check (pair int int)) (name ^ ", still a closure") (1, 0)
        (counts (function_named on name)))
    curried

(* [wide]'s [fn] captures a tuple of twelve words beside its own argument,
   which a closure holds but a call cannot pass.  A clone called from two
   places would be a call over the limits, so it is not made and each
   full application stays two calls.  A clone tail-called from one place
   is built in place in its caller and makes no call, so it is made. *)
let over_the_limits_kept () =
  let text calls =
    {|fun wide (t : int * int * int * int * int * int * int * int * int * int * int * int) =
  fn (b : int) => #1 t + #12 t + b
fun f (k : int) = |}
    ^ calls ^ {|
fun main () = f 3
|}
  in
  let twice =
    text
      "wide (k, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12) 1 + wide (k, 2, 3, 4, 5, \
       6, 7, 8, 9, 10, 11, 12) 2"
  and once = text "wide (k, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12) 1" in
  let on = raised Raise twice and off = raised Keep_arity twice in
  Alcotest.(check (pair int int)) "f" (0, 2) (counts (function_named on "f"));
  Alcotest.(check int) "no clone" (List.length off.functions) (List.length on.functions);
  let layout, on = raised_with_layout Raise once and off = raised Keep_arity once in
  Alcotest.(check (pair int int)) "f, in place" (0, 0) (counts (function_named on "f"));
  Alcotest.(check int)
    "cloned in place" (List.length off.functions + 1) (List.length on.functions);
  match Core_check.check on with
  | Error failure -> Alcotest.fail failure.what
  | Ok checked ->
      Alcotest.(check int) "within the limits" 0
        (List.length (Call_limits.over_limits layout checked))

(* The constant object a block of no binding results in, as its number
   and type. *)
let object_result (block : Core_ir.block) =
  match (block.bindings, block.result) with
  | [], [ Constant constant ] -> (
      match constant with
      | Object { object_id; object_type } -> Some (object_id, object_type)
      | Integer _ | Float _ | Bool _ | Char _ | Constructed _ -> None)
  | [], ([] | [ Var _ ] | _ :: _ :: _) | _ :: _, _ -> None

(* The wrapper case: [f]'s [fn] captures nothing, and the pass leaves it
   so.  Seeded to build in its place the wrapper [fn y => f' (x, y)], a
   closure that captures [x], the program is refused, since the [fn]'s
   code lists no capture.  The parameter is an [int] where the case is
   about a [local bytes], which waits on locality marks in the source. *)
let wrapper_seeded_refused () =
  let program =
    raised Raise
      "fun f (x : int) = fn (y : int) => y + 1\n\
       fun main () = f 1 2 + (let val g = f 3 in g 4 end)\n"
  in
  (* [f 1 2] is raised all the same: a direct call, no call through a
     value. *)
  Alcotest.(check (pair int int)) "main" (0, 0)
    (counts (function_named program "main"));
  let f = function_named program "f" in
  (* A [fn] that captures nothing is the program's constant closure of its
     code, so [f]'s body builds nothing and results in that constant. *)
  let closure_code object_id =
    List.find_map
      (fun (o : Core_ir.constant_object) ->
        match o.contents with
        | Closure code when Int.equal o.object_id object_id -> Some code
        | Closure _ | Elements _ | Construction _ | Singleton _ | Byte_string _ ->
            None)
      program.objects
  in
  match (object_result f.body, f.parameters) with
  | Some (object_id, object_type), [ x ] -> (
      match closure_code object_id with
      | None -> Alcotest.fail "f's result is not a constant closure"
      | Some code -> (
          let seeded_names, authority = Core_name.program_names () in
          let built =
            Core_name.var seeded_names "seeded" object_type
              (Core_name.func_span code)
          in
          let wrapper : Core_ir.binding =
            {
              defined = [ built ];
              computation = Core_ir.fn authority
                ~code ~placement:(Core_ir.heap authority) ~captures:[ Var x ];
              span = Core_name.func_span code;
            }
          in
          let seeded =
            Core_ir.with_body authority f { bindings = [ wrapper ]; result = [ Var built ] }
          in
          let functions =
            List.map
              (fun (func : Core_ir.func) ->
                if Core_name.same_func func.name f.name then seeded else func)
              program.functions
          in
          match Core_check.check { program with functions } with
          | Ok _ -> Alcotest.fail "the seeded wrapper was accepted"
          | Error failure ->
              Alcotest.(check string)
                "refused for the captures it passes" "exact leaves"
                (Core_check.invariant_name failure.invariant)))
  | (Some _ | None), _ ->
      Alcotest.fail
        "f is not a function of one parameter whose body is a constant closure"

(* A callee over the limits of a call, built in place in [f]'s [fn] since
   that is its one caller: cloning the [fn] would give [g] a second caller,
   and make it a call no verdict judged.  So the [fn] is not cloned. *)
let callee_over_the_limits_kept () =
  let text =
    {|fun g (t : int * int * int * int * int * int * int * int * int * int * int * int * int) =
  #1 t + #13 t
fun f (a : int) = fn (b : int) => g (a, b, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13) + 1
fun main () = f 1 2
|}
  in
  let on = raised Raise text and off = raised Keep_arity text in
  Alcotest.(check (pair int int)) "main" (0, 1) (counts (function_named on "main"));
  Alcotest.(check int) "no clone" (List.length off.functions) (List.length on.functions)

(* [wide], of 13 argument words, is entered only by the tail calls of the
   two paths of the [fn] in [choose], so it is built in place there.  A
   clone of that [fn] would make a second entry to both paths, so [wide]
   would become a call of its own that no verdict judged: the [fn] is not
   cloned, and the program raised keeps the verdict on the limits of a
   call.  The paths reconverge at [wide] directly, or one function deeper.
   The clone of [add]'s [fn], which reaches no function over the limits,
   is made all the same, and with [wide] of 12 words both clones are. *)
let shared_descendant_over_the_limits_kept () =
  let wide words =
    Printf.sprintf "fun wide (%s) = a + m\n"
      (String.concat ", "
         (List.filteri (fun index _ -> index < words)
            [ "a"; "b"; "c"; "d"; "e"; "f"; "g"; "h"; "i"; "j"; "k"; "m"; "n" ]))
  in
  let tuple words last =
    String.concat ", "
      ("n" :: List.init (words - 2) (fun index -> string_of_int (index + 2)) @ [ last ])
  in
  let direct words =
    wide words
    ^ Printf.sprintf
        "fun left n = wide (%s)\nfun right n = wide (%s)\n\
         fun choose flag = fn n => if flag then left n else right n\n\
         fun add a = fn b => a + b\n\
         fun main () = choose true 1 + add 1 2\n"
        (tuple words "13") (tuple words "14")
  and deeper words =
    wide words
    ^ Printf.sprintf
        "fun left2 n = wide (%s)\nfun right2 n = wide (%s)\n\
         fun left n = left2 (n + 1)\nfun right n = right2 (n + 2)\n\
         fun choose flag = fn n => if flag then left n else right n\n\
         fun add a = fn b => a + b\n\
         fun main () = choose true 1 + add 1 2\n"
        (tuple words "13") (tuple words "14")
  in
  List.iter
    (fun (name, program) ->
      let layout, on = raised_with_layout Raise (program 13) in
      let off = raised Keep_arity (program 13) in
      (match Core_check.check on with
      | Error failure -> Alcotest.fail failure.what
      | Ok checked -> (
          match Call_limits.check layout checked with
          | Ok () -> ()
          | Error error -> Alcotest.fail (name ^ ": " ^ Call_limits.describe_error error)));
      Alcotest.(check int)
        (name ^ ": the clone of add's fn alone")
        (List.length off.functions + 1)
        (List.length on.functions);
      let within = raised Raise (program 12) and off = raised Keep_arity (program 12) in
      Alcotest.(check int)
        (name ^ ": cloned within the limits")
        (List.length off.functions + 2)
        (List.length within.functions))
    [ ("direct", direct); ("deeper", deeper) ]

(* A signature hides types, not the number of arguments a function is
   declared with: through [M :> S], [f] applies [add] fully in one call
   and [v] applies it partially, the closure built on its side, exactly
   as without the signature.  [pick] is declared with one argument and
   specified with two, so [g] calls it with one and the function it
   returns through its value: the signature adds no argument. *)
let through_a_signature () =
  let program seal =
    {|structure M |} ^ seal
    ^ {| = struct
fun add (a : int) = fn (b : int) => a + b
fun pick (a : int) = if a > 0 then (fn (b : int) => a) else (fn (b : int) => b)
end
fun f (k : int) = M.add k 1
fun g (k : int) = M.pick k 4
fun v (k : int) = let val h = M.add k in h 1 + h 2 end
fun main () = f 3 + g 4 + v 5
|}
  in
  let sealed =
    raised Raise
      (program ":> sig val add : int -> int -> int val pick : int -> int -> int end")
  and plain = raised Raise (program "") in
  List.iter
    (fun (name, expected) ->
      Alcotest.(check (pair int int)) (name ^ ", sealed") expected
        (counts (function_named sealed name));
      Alcotest.(check (pair int int)) (name ^ ", without the signature") expected
        (counts (function_named plain name)))
    [ ("f", (0, 0)); ("g", (0, 1)); ("v", (0, 2)) ]

(* The validations of one build of [program], whose arity is raised in one
   attempt: the lowered program, the attempt, which is the raised program's
   only one, that program without the functions nothing reaches any more, and
   the program its matches compiled; none skipped, none run twice.  Under
   [Keep_arity] the pass validates its input in the attempt's place, and
   every function is still reached, so none is dropped.  The known-closure
   rewrite between lowering and the pass reads the validated program and
   validates nothing itself.  Calls are kept, since the pass that copies
   them validates what it makes. *)
let validations_counted () =
  let validations arity =
    let before = Core_check.checks_run () in
    match
      Driver.program
        { Driver.chosen with arity; calls = Keep_calls; first_tests = Test_in_callee }
        ~path:"p.sml" program
    with
    | Ok _ -> Core_check.checks_run () - before
    | Error (Refused texts) -> Alcotest.fail (String.concat "\n" texts)
    | Error (Internal text) -> Alcotest.fail text
  in
  Alcotest.(check int) "raised" 4 (validations Raise);
  Alcotest.(check int) "kept" 3 (validations Keep_arity)

let () =
  Alcotest.run "arity_raising"
    [
      ( "full applications",
        [
          Alcotest.test_case "counted" `Quick counted;
          Alcotest.test_case "over the limits kept" `Quick over_the_limits_kept;
          Alcotest.test_case "callee over the limits kept" `Quick
            callee_over_the_limits_kept;
          Alcotest.test_case "shared descendant over the limits kept" `Quick
            shared_descendant_over_the_limits_kept;
          Alcotest.test_case "through a signature" `Quick through_a_signature;
          Alcotest.test_case "wrapper seeded refused" `Quick wrapper_seeded_refused;
          Alcotest.test_case "validations counted" `Quick validations_counted;
        ] );
    ]
