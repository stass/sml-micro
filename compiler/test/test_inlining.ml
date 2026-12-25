(* Tests of Inlining: what it copies and what it leaves, on the core program
   after arity raising, and through the driver the listing's account and the
   builds of a program that is refused only with its copies.  How the
   functions of the output are built is read from One_continuation, the
   derivation construction reads: a call of a function built in place is no
   CALL. *)

let raised ?(basis = false) text =
  let program =
    match Parse.program ~path:"test.sml" text with
    | Ok program -> program
    | Error error -> Alcotest.fail (Parse.describe error)
  in
  match Result.bind (Ssa_pipeline.typed ~basis program) Ssa_pipeline.raised with
  | Ok raised -> raised
  | Error why -> Alcotest.fail why

type copied = { input : Core_ir.program; output : Core_check.t; report : Inlining.report }

let copied ?(figures = Inlining.chosen_figures) ?basis text =
  let names, layout, input = raised ?basis text in
  let output, report = Inlining.program (Copy_calls figures) names layout input in
  { input = Core_check.program input; output; report }

let everything : Inlining.figures = { small = 10_000; spread = 10_000; loops = 10_000; heads = 10_000 }

let functions t = (Core_check.program t.output).functions

let named t name =
  List.filter (fun (func : Core_ir.func) -> Core_name.func_name func.name = name) (functions t)

(* The names of the functions of [t]'s output that calls enter, in order. *)
let own t =
  let continuations = One_continuation.derive t.output in
  List.filter_map
    (fun (func : Core_ir.func) ->
      match One_continuation.verdict continuations func.name with
      | Own -> Some (Core_name.func_name func.name)
      | In_place | Unreached -> None)
    (functions t)

let callees t =
  List.map
    (fun (callee : Inlining.callee) ->
      (Core_name.func_name callee.name, (callee.sites, callee.copied)))
    t.report.callees

let count_of t name = List.length (named t name)
let check_own t what expected = Alcotest.(check (list string)) what expected (own t)

let check_callees t what expected =
  Alcotest.(check (list (pair string (pair int bool)))) what expected (callees t)

let small_callee_has_no_call () =
  let text = "fun inc (x : int) = x + 1\nfun main () = inc (inc 3)\n" in
  let t = copied text in
  Alcotest.(check int) "copies" 2 t.report.copies;
  check_callees t "callee" [ ("inc", (2, true)) ];
  check_own t "nothing left to call" [ "main" ];
  Alcotest.(check int) "the callee gone, its copies there" 2 (count_of t "inc");
  let names, layout, input = raised text in
  let kept, report = Inlining.program Keep_calls names layout input in
  Alcotest.(check bool) "the off switch gives its input" true (kept == input);
  Alcotest.(check int) "and copies nothing" 0 report.copies

(* [spin]'s loop holds fourteen words, over the limits of a call, so it must
   be built in place in each copy. *)
let callee_copied_with_its_loop () =
  let loop_variables = List.init 14 (fun i -> Printf.sprintf "v%d" i) in
  let text =
    Printf.sprintf
      {|fun loop (n : int, %s) = if n = 0 then %s else loop (n - 1, %s)
fun spin (n : int) = loop (n, %s) + 1
fun main () = spin 2 + spin 3
|}
      (String.concat ", " (List.map (fun v -> v ^ " : int") loop_variables))
      (String.concat " + " loop_variables)
      (String.concat ", " (List.tl loop_variables @ [ "n" ]))
      (String.concat ", " (List.map (fun _ -> "n") loop_variables))
  in
  let t = copied ~figures:everything text in
  check_own t "two loops, each in its copy" [ "main" ];
  Alcotest.(check int) "loops" 2 (count_of t "loop");
  Alcotest.(check int) "copies" 4 t.report.copies

let copies_inside_copies () =
  let t =
    copied ~figures:everything
      {|fun g (x : int) = x * 3
fun f (x : int) = g x + g (x + 1)
fun main () = f 1 + f 2
|}
  in
  check_own t "nothing left to call" [ "main" ];
  Alcotest.(check (pair int int)) "each f holds its own two of g" (2, 4)
    (count_of t "f", count_of t "g");
  Alcotest.(check int) "with the two of the f that is gone" 8 t.report.copies

(* The nodes of [program], counted here by the core IR's walks. *)
let nodes (program : Core_ir.program) =
  List.fold_left
    (fun sum (func : Core_ir.func) ->
      sum + 1
      + List.length (Core_tree.bindings func.body)
      + List.length (Core_tree.uses func.body))
    0 program.functions

(* Each function calls the next twice, so copies of all of them double at
   each link. *)
let growth_is_bounded () =
  let links = 14 in
  let link i = Printf.sprintf "fun f%d (x : int) = f%d (f%d x)\n" i (i - 1) (i - 1) in
  let text =
    "fun f0 (x : int) = x\n"
    ^ String.concat "" (List.init links (fun i -> link (i + 1)))
    ^ Printf.sprintf "fun main () = f%d 1\n" links
  in
  let figures = Inlining.chosen_figures in
  let t = copied text in
  let sites = (2 * links) + 1 in
  let bound = nodes t.input + (sites * (figures.small + figures.spread)) in
  let got = nodes (Core_check.program t.output) in
  if got > bound then Alcotest.failf "%d nodes, over the bound of %d" got bound;
  Alcotest.(check bool) "the first links are copied" true (List.mem ("f0", (2, true)) (callees t));
  Alcotest.(check bool) "a later one is not" true
    (List.exists (fun (_, (_, copied)) -> not copied) (callees t))

(* Two loops of one function, and the call it makes of itself is no site. *)
let loop_is_copied () =
  let sum = "fun sum (n : int, a : int) = if n = 0 then a else sum (n - 1, a + n)\n" in
  let text = sum ^ "fun main () = sum (3, 0) + sum (4, 0)\n" in
  let t = copied text in
  check_callees t "two calls from elsewhere" [ ("sum", (2, true)) ];
  check_own t "each loop in its copy" [ "main" ];
  let t = copied ~figures:{ Inlining.chosen_figures with small = 0; loops = 0 } text in
  check_callees t "a limit of its own" [ ("sum", (2, false)) ];
  let t = copied "fun main () : int = main ()\n" in
  check_callees t "a loop that nothing else calls" [];
  let t =
    copied ~figures:everything
      "fun f (n : int, a : int) = case n of 0 => a | m if f (m - 1, a) = 9 => 1 | m => f (m - 1, a + m)\n\
       fun main () = f (3, 0) + f (4, 0)\n"
  in
  Alcotest.(check int) "a loop that a guard of its own calls" 1 (count_of t "f")

let recursion_is_not_copied () =
  let t =
    copied ~figures:everything
      {|fun direct (n : int) = if n = 0 then 0 else 1 + direct (n - 1)
fun even (n : int) = if n = 0 then true else odd (n - 1)
and odd (n : int) = if n = 0 then false else even (n - 1)
fun apply (f : int -> int, n : int) = if n = 0 then 0 else f (n - 1) + apply (f, n - 2)
fun closed (n : int) = 1 + apply (fn m => closed m, n)
fun captured (n : int, k : int) = 1 + apply (fn m => k + captured (m, k), n)
fun main () =
  direct 1 + direct 2 + closed 1 + closed 2 + captured (1, 2) + captured (2, 1)
  + (if (if even 1 then even 2 else false) then 1 else 0)
|}
  in
  List.iter
    (fun name ->
      Alcotest.(check int) name 1 (count_of t name);
      Alcotest.(check bool) (name ^ " is no callee") false (List.mem_assoc name (callees t)))
    [ "direct"; "even"; "odd"; "closed"; "captured" ]

(* The figures copy [small] and keep the calls of [pick], whose guard is
   then read in [pick] itself. *)
let guards_are_left_alone () =
  let t =
    copied ~figures:{ Inlining.chosen_figures with small = 8; spread = 16 }
      {|fun small (x : int) = x < 9
fun pick (n : int) = case n of 0 => 1 | m if small m => 2 | _ => if small (n + 1) then 3 else 4
fun main () = pick 3 + pick 20 + pick 7
|}
  in
  check_callees t "the call in the guard is no site" [ ("small", (1, true)); ("pick", (3, false)) ];
  check_own t "the original stays for the guard" [ "main"; "pick"; "small" ]

(* [t] with its matches compiled and the pass run again. *)
let in_guards ?(figures = Inlining.chosen_figures) text =
  let names, layout, input = raised text in
  let copied = fst (Inlining.program (Copy_calls figures) names layout input) in
  match Match_compile.program names Heuristic Shared ~limit:Match_compile.max_work copied with
  | Error error -> Alcotest.fail (Match_compile.describe_error error)
  | Ok decided -> (
      match Core_check.check decided with
      | Error failure -> Alcotest.fail failure.what
      | Ok decided ->
          let output, report = Inlining.program (Copy_calls figures) names layout decided in
          { input = decided |> Core_check.program; output; report })

(* A guard stands once on each path that tries its rule, and each such call
   is a site: [small] is copied for all of them or for none. *)
let guards_in_place () =
  let once = "fun f (m : int) = case m of 0 => 1 | m if small m => 2 | _ => 3\n" in
  let thrice =
    "fun f (m : int) = case (m, m * 7) of (1, 1) => 1 | (m, _) if small m => 2 | (_, 2) => 3 | _ => 4\n"
  in
  let small = "fun small (x : int) = x < 9\n" and main = "fun main () = f 3\n" in
  let t = in_guards (small ^ once ^ main) in
  check_callees t "a guard on one path" [ ("small", (1, true)) ];
  check_own t "it is built in the guard" [ "main" ];
  let t = in_guards (small ^ thrice ^ main) in
  check_callees t "a guard on three paths" [ ("small", (3, true)) ];
  check_own t "each path has its copy" [ "main" ];
  let t = in_guards ~figures:{ everything with small = 0; spread = 0 } (small ^ thrice ^ main) in
  check_callees t "past the figures" [ ("small", (3, false)) ];
  check_own t "the paths share the function" [ "main"; "small" ]

let regions () =
  let t =
    copied ~figures:everything
      {|datatype list = Nil | Cons of int * list
fun mk (r : region, n : int) = Cons (n, Nil) at r
fun head Nil = 0 | head (Cons (n, _)) = n
fun opens (n : int) = region a limit 64 in head (mk (a, n)) + head (mk (a, n + 1)) end
fun main () = opens 1 + opens 2
|}
  in
  Alcotest.(check int) "a function that takes a region is not copied" 1 (count_of t "mk");
  Alcotest.(check int) "one that opens a region is" 2 (count_of t "opens");
  check_own t "calls that stay" [ "main"; "mk" ]

(* Arity raising leaves [pick], whose closure's code calls [mid], and [main]
   calls a clone of that code: of the two callers of [mid] one runs. *)
let functions_that_never_run () =
  let t =
    copied
      {|fun mid (x : int) = (x + 1) * (x + 2) * (x + 3) * (x + 4) * (x + 5) * (x + 6)
fun pick (x : int) = fn (y : int) => mid (x + y)
fun inc (x : int) = x + 1
fun main () = pick 1 2 + inc 3 + inc 4
|}
  in
  check_callees t "a call in a function that never runs is no site" [ ("inc", (2, true)) ];
  Alcotest.(check int) "nor kept" 0 (count_of t "pick");
  check_own t "mid has one caller" [ "main" ]

(* A call of a function named [name], by what it passes. *)
let passed t name =
  List.concat_map
    (fun (func : Core_ir.func) ->
      List.filter_map
        (fun (binding : Core_ir.binding) ->
          match binding.computation with
          | Call { callee; region = _; arguments; contract = _ }
            when Core_name.func_name callee = name ->
              Some arguments
          | _ -> None)
        (Core_tree.bindings func.body) [@warning "-4"])
    t

let computations program =
  List.concat_map
    (fun (func : Core_ir.func) ->
      if Core_name.func_name func.name = "main" then Core_tree.bindings func.body else [])
    program

(* The arguments write, so one computed twice or in another place shows. *)
let arguments_stay () =
  let t =
    copied ~basis:true
      {|fun take (x : int, y : int) = x - y
fun main () =
  let val r = ref 1 in take ((r := !r + 1; !r), (r := !r * 5; !r)) - take (!r, 4) end
|}
  in
  Alcotest.(check bool) "each call passes what it passed" true
    (List.equal
       (List.equal Core_tree.same_operand)
       (passed t.input.functions "take")
       (passed (functions t) "take"));
  Alcotest.(check int) "and nothing else is computed there"
    (List.length (computations t.input.functions))
    (List.length (computations (functions t)));
  Alcotest.(check int) "both copied" 2 t.report.copies

(* Three copies of [f], which binds names in patterns and in [let]s. *)
let names_are_the_copy's_own () =
  let t =
    copied ~figures:everything
      {|datatype t = One of int | Two of int * int
fun f (One a) = let val b = a * a in b + a end | f (Two (a, b)) = let val c = a - b in c * c end
fun main () = f (One 3) + f (Two (1, 2)) + f (One 4)
|}
  in
  Alcotest.(check int) "copies" 3 (count_of t "f");
  let rec bound found (pattern : Core_ir.pattern) =
    match pattern with
    | Pat_wildcard | Pat_constant _ | Pat_length _ | Pat_bits _ -> found
    | Pat_constructor { constructor = _; payload } -> List.fold_left bound found payload
    | Pat_bind { var; pattern } -> bound (var :: found) pattern
  in
  let by_binding (binding : Core_ir.binding) =
    match[@warning "-4"] binding.computation with
    | Match { subjects = _; rules } ->
        List.fold_left
          (fun found (rule : Core_ir.rule) -> List.fold_left bound found rule.patterns)
          binding.defined rules
    | _ -> binding.defined
  in
  let defined =
    List.concat_map
      (fun (func : Core_ir.func) ->
        func.parameters @ List.concat_map by_binding (Core_tree.bindings func.body))
      (functions t)
  in
  Alcotest.(check int) "no variable is defined twice" (List.length defined)
    (List.length (List.sort_uniq Core_name.compare_var defined))

let components () =
  Alcotest.(check (list (list int))) "callee first" [ [ 3 ]; [ 1; 2 ]; [ 0 ]; [ 4 ] ]
    (List.map (List.sort Int.compare)
       (Components.of_successors [| [ 1 ]; [ 2; 3 ]; [ 1 ]; []; [ 0 ] |]))

(* The builds of a program *)

(* Every ref stays an object, so what a program reads from one is a number that
   no build knows. *)
let compiled calls text =
  Driver.program
    { Driver.chosen with calls; first_tests = Test_in_callee; refs = Keep_refs }
    ~path:"test.sml" text

let refusal_text : Driver.refusal -> string = function
  | Refused texts -> "refused: " ^ String.concat "; " texts
  | Internal text -> "internal: " ^ text

let accepted = function Ok t -> t | Error refusal -> Alcotest.fail (refusal_text refusal)
let image t = accepted (Driver.image t)

let mentions part text =
  let length = String.length part in
  let rec from i =
    i + length <= String.length text && (String.sub text i length = part || from (i + 1))
  in
  from 0

let kept_for = "the program as written built, every call kept, since this was refused: "

let sum first count = String.concat " + " (List.init count (fun i -> Printf.sprintf "%s%d" first i))

let bound first of_ count =
  String.concat " "
    (List.init count (fun i -> Printf.sprintf "val %s%d = %s + %d" first i of_ (i + 1)))

(* [host] holds [held] values over two calls of [f], which holds sixty of
   its own: with copies of [f], both in one frame.  The number both start
   from is read, so the build does not know it. *)
let two_frames held =
  Printf.sprintf
    {|fun f (x : int) = let %s in x * (%s) end
fun host (k : int) = let %s in f k + f (k + 1) + %s end
fun main () = let val r = ref 1 in host (!r) + host (!r + 1) end
|}
    (bound "b" "x" 60) (sum "b" 60) (bound "a" "k" held) (sum "a" held)

(* A chain of steps that four arms of a switch read is copied to each of
   them, which puts a branch out of reach; the build that leaves all work in
   its place is the one that fits. *)
let refused_only_with_work_moved () =
  let steps = 400 in
  let step i =
    Printf.sprintf "val a%d = U32.xorb (a%d * 0w%d + y, x + 0w%d)" (i + 1) i ((2 * i) + 3)
      (70000 + i)
  in
  let text =
    Printf.sprintf
      {|fun f (x : u32, y : u32, n : int) = let val a0 = U32.xorb (x, y) %s in
  case n of 0 => a%d + 0w1 | 1 => a%d + 0w2 | 2 => a%d * 0w3 | 3 => a%d * 0w5 | _ => 0w1 end
fun main () =
  let fun go (i, t) = if i = 0 then t else go (i - 1, t + f (t, 0w3, i))
  in U32.toInt (go (5, 0w1)) end
|}
      (String.concat " " (List.init steps step))
      steps steps steps steps
  in
  ignore (accepted (compiled Keep_calls text))

let refused_only_with_copies () =
  let text = two_frames 230 in
  let on = accepted (compiled (Copy_calls everything) text) in
  let off = accepted (compiled Keep_calls text) in
  Alcotest.(check bool) "the image of the off switch" true (image on = image off);
  Alcotest.(check bool) "the listing says so" true
    (mentions kept_for (accepted (Driver.listing on)));
  let fits = accepted (compiled (Copy_calls everything) (two_frames 20)) in
  let listing = accepted (Driver.listing fits) in
  Alcotest.(check bool) "a program that fits has its copies" false (mentions kept_for listing);
  Alcotest.(check bool) "and the listing counts them" true
    (mentions "callee f" listing && mentions ", 2 sites, copied\n" listing);
  Alcotest.(check bool) "the off switch lists nothing" false
    (mentions "\ninlining\n" (accepted (Driver.listing off)))

(* A guard's callee too large for the frame of the function that matches is
   called there, as the program without copies calls it. *)
let large_in_a_guard () =
  let text =
    Printf.sprintf
      {|fun f (x : int) = let %s in x * (%s) > 0 end
fun host (k : int) = let %s in (case k of 0 => 1 | m if f (m * 7) => 2 | _ => 3) + %s end
fun main () = let val r = ref 1 in host (!r) end
|}
      (bound "b" "x" 120) (sum "b" 120) (bound "a" "k" 200) (sum "a" 200)
  in
  let on = accepted (compiled (Copy_calls everything) text) in
  let off = accepted (compiled Keep_calls text) in
  Alcotest.(check bool) "the image of the off switch" true (image on = image off)

(* What the listing gives for each division: its place in the source, which
   a stop at it names. *)
let divisions listing =
  String.split_on_char '\n' listing
  |> List.filter_map (fun line ->
         match String.index_opt line ';' with
         | Some at when mentions " DIV" line ->
             Some (String.trim (String.sub line (at + 1) (String.length line - at - 1)))
         | Some _ | None -> None)

let places_in_copies () =
  let text =
    "fun part (x : int, y : int) =\n  x div y\nfun main () = let val r = ref 6 in part (!r, 3) + part (!r, 0) end\n"
  in
  let listed calls = divisions (accepted (Driver.listing (accepted (compiled calls text)))) in
  match (listed Keep_calls, listed (Copy_calls Inlining.chosen_figures)) with
  | [ place ], places ->
      Alcotest.(check bool) "in the callee" true (mentions "test.sml:2:" place);
      Alcotest.(check (list string)) "each copy's division is entered at its own call"
        [ place ^ " inlined at test.sml:3:36 in main"; place ^ " inlined at test.sml:3:51 in main" ]
        places
  | places, _ -> Alcotest.failf "%d divisions with the call kept" (List.length places)

(* What the placement report says of each allocation in a region. *)
let region_placements listing =
  String.split_on_char '\n' listing
  |> List.filter_map (fun line ->
         if mentions ": named by the program" line then
           Some (String.sub line 8 (String.length line - 8))
         else None)

let regions_of_copies () =
  let text =
    {|datatype list = Nil | Cons of int * list
fun held (n : int) =
  region r limit 64 in case Cons (n, Nil) at r of Nil => 0 | Cons (x, _) => x + 1 end
fun main () = held 1 + held 2
|}
  in
  let listed calls =
    region_placements (accepted (Driver.listing (accepted (compiled calls text))))
  in
  match (listed Keep_calls, listed (Copy_calls everything)) with
  | [ place ], places ->
      Alcotest.(check (list string)) "each copy places in its region"
        [ place ^ " inlined at test.sml:4:15 in main"; place ^ " inlined at test.sml:4:24 in main" ]
        places
  | places, _ -> Alcotest.failf "%d placements with the call kept" (List.length places)

(* With no build accepted, the refusal is the off switch's. *)
let refused_either_way () =
  let text = two_frames 300 in
  match (compiled (Copy_calls everything) text, compiled Keep_calls text) with
  | Error on, Error off ->
      Alcotest.(check string) "one refusal" (refusal_text off) (refusal_text on)
  | Ok _, _ | _, Ok _ -> Alcotest.fail "a frame of 300 slots was built"

(* The manifest's stack holds the entry's frame only with its calls kept. *)
let stack_of_the_manifest () =
  let text =
    Printf.sprintf "fun f (x : int) = let %s in x * (%s) end\n\
       fun main () = let val r = ref 1 in f (!r) + f (!r + 1) end\n"
      (bound "b" "x" 60) (sum "b" 60)
  in
  let app calls =
    let manifest : Manifest.t =
      { Manifest.max_message_bytes = 64; devices = App_fixture.no_devices; app = App_fixture.no_table; classes = [ {
        name = "app";
        entry = { qualifiers = []; name = "main" };
        start = 1;
        slots = 1;
        memory = Normal;
        stack_bytes = Some 128;
        heap_space_bytes = Some 1024;
        scratch_bytes = 0; mailbox_bytes = None; registrations = None; restart = None; table = App_fixture.no_table;
      } ] }
    in
    Driver.app { Driver.chosen with calls; first_tests = Test_in_callee; refs = Keep_refs } ~kinds:(Kinds.release ())
      ~manifest ~path:"test.sml" text
  in
  let on = accepted (app (Copy_calls everything)) and off = accepted (app Keep_calls) in
  Alcotest.(check bool) "the image of the off switch" true (image on = image off);
  Alcotest.(check bool) "the listing says so" true
    (mentions kept_for (accepted (Driver.listing on)))

(* The first test of a function, made at the call *)

let everywhere = Inlining.Test_at_call everything

(* The program [text] with its first tests made at the calls, or [None]
   where the pass takes no function of it. *)
let tested_at_calls ?(switch = everywhere) ?basis text =
  let names, layout, input = raised ?basis text in
  Option.map
    (fun output ->
      { input = Core_check.program input; output; report = { callees = []; copies = 0; in_guards = 0 } })
    (Inlining.with_first_tests switch names layout input)

let split ?switch text =
  match tested_at_calls ?switch text with
  | Some t -> t
  | None -> Alcotest.fail "no function was split"

let check_whole ?basis what text =
  Alcotest.(check bool) what true (Option.is_none (tested_at_calls ?basis text))

let doubling = "fun f (n : int) = if n = 0 then 1 else f (n - 1) + f (n - 1)\nfun main () = f 3\n"

(* Three calls, three heads; the one arm that calls is the function left. *)
let head_at_each_call () =
  let t = split doubling in
  Alcotest.(check int) "an arm and three heads" 4 (count_of t "f");
  check_own t "only the arm is entered" [ "main"; "f" ];
  Alcotest.(check bool) "the off switch splits nothing" true
    (Option.is_none (tested_at_calls ~switch:Test_in_callee doubling))

let each_calling_arm_is_a_function () =
  let t =
    split
      "fun ack (0, n : int) = n + 1 | ack (m, 0) = ack (m - 1, 1)\n\
      \  | ack (m, n) = ack (m - 1, ack (m, n - 1))\nfun main () = ack (2, 3)\n"
  in
  check_own t "two arms" [ "main"; "ack"; "ack" ]

(* The arm reads the variables its pattern binds, and no parameter. *)
let arm_takes_what_it_reads () =
  let t =
    split
      "datatype t = Leaf | Node of t * int * t\n\
       fun sum (unused : int, Leaf) = 0 | sum (unused, Node (l, v, r)) = sum (v, l) + v + sum (v, r)\n\
       fun main () = sum (1, Node (Leaf, 1, Leaf))\n"
  in
  match List.map (fun (f : Core_ir.func) -> List.length f.parameters) (named t "sum") with
  | arm :: _ -> Alcotest.(check int) "the fields, not the parameters" 3 arm
  | [] -> Alcotest.fail "no function named sum"

let functions_left_whole () =
  check_whole "a function that calls itself once"
    "fun f (n : int) = if n = 0 then 1 else n * f (n - 1)\nfun main () = f 3 + f 4\n";
  check_whole "a loop of two calls"
    "fun f (n : int) = if n = 0 then 1 else if n < 9 then f (n - 1) else f (n - 2)\n\
     fun main () = f 3 + f 4\n";
  check_whole "a loop"
    "fun f (n : int, a : int) = if n = 0 then a else f (n - 1, a + n)\nfun main () = f (3, 0) + f (4, 0)\n";
  check_whole "a call before the test"
    "fun f (n : int) = let val m = if n < 1 then 0 else f (n - 1) in if m = 5 then 1 else f (m - 1) + f 0 end\n\
     fun main () = f 3 + f 4\n";
  check_whole "no arm that only computes"
    "fun f (n : int) = if n = 0 then f 1 + f 2 else n * f (n - 1)\nfun main () = f 3 + f 4\n";
  check_whole ~basis:true "a function whose one arm that only computes faults"
    "fun main () =\n\
    \  let val a = Array.array (4, 1)\n\
    \  in Array.copy {src = a, dst = a, di = 0}; Array.copy {src = a, dst = a, di = 1} end\n";
  check_whole "a function that a guard calls"
    "fun f (n : int) = if n = 0 then 1 else f (n - 1) + f (n - 1)\n\
     fun g (n : int) = case n of m if f m = 1 => 0 | m => f m + 1\nfun main () = g 3\n";
  let wide = List.init 13 (fun i -> Printf.sprintf "v%d" i) in
  check_whole "an arm of more words than a call passes"
    (Printf.sprintf
       "datatype t = E | T of %s\n\
        fun f E = 0 | f (T (%s)) = f E + f E + %s\n\
        fun main () = f E + f (T (%s))\n"
       (String.concat " * " (List.map (fun _ -> "int") wide))
       (String.concat ", " wide) (String.concat " + " wide)
       (String.concat ", " (List.map (fun _ -> "1") wide)))

(* Both arms of [go] that call end in [walk], which takes more words than a
   call passes and is built in place. *)
let built_in_place_stays () =
  check_whole "two arms end in one function"
    "type c = int * int * int * int * int * int * int\n\
     fun walk (n : int, (a, b, c, d, e, f, g) : c, (h, i, j, k, l, m, r) : c) : int =\n\
    \  a + b + c + d + e + f + g + h + i + j + k + l + m + r + go (n - 1) + go (n - 2)\n\
     and go n = case n of 0 => 1 | 1 => walk (n, (1, 2, 3, 4, 5, 6, 7), (7, 6, 5, 4, 3, 2, n))\n\
    \  | _ => walk (n, (n, 2, 3, 4, 5, 6, 7), (7, 6, 5, 4, 3, 2, 1))\n\
     fun main () = go 5\n"

(* The head of [doubling] has some nodes and three calls. *)
let head_within_the_rule () =
  let at small heads = tested_at_calls ~switch:(Test_at_call { everything with small; heads }) doubling in
  let split small heads = Option.is_some (at small heads) in
  let size = List.find (fun small -> split small 0) (List.init 100 Fun.id) in
  Alcotest.(check bool) "three copies one node over" true (split (size - 1) 3);
  Alcotest.(check bool) "and no room for them" false (split (size - 1) 2)

(* A division in an arm that returns stands in each head, entered at the
   call the head was given to. *)
let places_in_heads () =
  let text =
    "fun f (n : int) =\n  if n > 5 then 60 div n\n  else f (n + 1) + f (n + 2)\nfun g (n : int) = if n = 0 then 0 else n * n\nfun main () = f (g 7) + 1\n"
  in
  let options = { Driver.chosen with calls = Keep_calls; first_tests = everywhere } in
  let program = accepted (Driver.program options ~path:"test.sml" text) in
  Alcotest.(check (list string)) "each head's division"
    [ "test.sml:2:17 in f inlined at test.sml:3:20 in f";
      "test.sml:2:17 in f inlined at test.sml:3:8 in f";
      "test.sml:2:17 in f inlined at test.sml:5:15 in main" ]
    (List.sort String.compare (divisions (accepted (Driver.listing program))))

let () =
  let case name run = Alcotest.test_case name `Quick run in
  Alcotest.run "inlining"
    [
      ( "copies",
        [
          case "a small callee has no call left" small_callee_has_no_call;
          case "a callee is copied with its loop" callee_copied_with_its_loop;
          case "a copy holds its own copies" copies_inside_copies;
          case "the growth of a doubling chain is bounded" growth_is_bounded;
          case "a loop is copied for each call from elsewhere" loop_is_copied;
          case "a function that reaches itself is not copied" recursion_is_not_copied;
          case "a call in a match's guard is no site" guards_are_left_alone;
          case "a call in a guard where the tree tries it is one" guards_in_place;
          case "regions" regions;
          case "functions that never run" functions_that_never_run;
          case "a copy is passed what its callee was" arguments_stay;
          case "a copy's names are its own" names_are_the_copy's_own;
          case "components" components;
        ] );
      ( "builds",
        [
          case "a frame too large only with copies" refused_only_with_copies;
          case "code too large only with work moved" refused_only_with_work_moved;
          case "a frame too large only with a guard's copies" large_in_a_guard;
          case "the place of a fault in a copy" places_in_copies;
          case "the regions of copies" regions_of_copies;
          case "refused either way" refused_either_way;
          case "the entry's frame and the manifest's stack" stack_of_the_manifest;
        ] );
      ( "first tests",
        [
          case "a head at each call" head_at_each_call;
          case "each arm that calls is a function" each_calling_arm_is_a_function;
          case "an arm takes what it reads" arm_takes_what_it_reads;
          case "functions left whole" functions_left_whole;
          case "a function built in place stays so" built_in_place_stays;
          case "a head within the rule" head_within_the_rule;
          case "the place of a fault in a head" places_in_heads;
        ] );
    ]
