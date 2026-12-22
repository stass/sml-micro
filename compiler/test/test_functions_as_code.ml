(* Tests of functions as code: which calls give the code of a [fn] to a
   parameter their function only applies (Code_parameter, Mono), counted
   on small programs whose keys are worked out by hand, one rule each, and on
   the tuning benchmarks, whose calls that give a [fn] a census of the
   compiled programs listed; the [fn]s each figure declines; what a code
   holds and where the parameter it is given stands; that lowering finds the
   instance each call was decided to call; and that the program as written has
   no code in any key. *)

let parse_exn ~path text =
  match Parse.program ~path text with
  | Ok program -> program
  | Error error -> Alcotest.fail (Parse.describe error)

let checked_exn ?(path = "t") text =
  match Basis_fixture.closed (parse_exn ~path text) with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok closed -> (
      match Match_check.closed closed with
      | Ok checked -> checked
      | Error errors ->
          Alcotest.fail
            (String.concat "\n" (List.map Match_check.describe errors)))

let settled_exn = function
  | Ok mono -> mono
  | Error error -> Alcotest.fail (Mono.describe_error error)

(* The program as written, and the one with functions as code. *)
type settled = { as_written : Mono.t; coded : Mono.t }

let settled ?path ?(figures = Mono.chosen_figures) text =
  let checked = checked_exn ?path text in
  let written =
    match Write_back.program checked with
    | Ok written -> written
    | Error stop -> Alcotest.fail (Eval.describe_stop stop)
  in
  let as_written =
    settled_exn
      (Mono.program
         (fst (Core_name.program_names ()))
         written
         [ { qualifiers = []; name = "main" } ])
  in
  let expansion = Combinator_expansion.of_checked checked in
  let names, _ = Core_name.program_names () in
  let coded =
    settled_exn
      (Mono.with_code names figures
         ~expanded:(Combinator_expansion.expands expansion)
         as_written)
  in
  { as_written; coded }

let place (span : Span.t) =
  let text = Span.describe span in
  match String.rindex_opt text '/' with
  | Some slash -> String.sub text (slash + 1) (String.length text - slash - 1)
  | None -> text

(* An instance's code, as "FUNCTION FILE:LINE:COLUMN", "value" where a
   parameter beside it is given a value. *)
let keys mono =
  List.filter_map
    (fun instance ->
      let given = Mono.given instance in
      if List.for_all (fun (g : Mono.given) -> Option.is_none g.fn_code) given
      then None
      else
        let text (g : Mono.given) =
          match g.fn_code with
          | None -> "value"
          | Some code -> place code.fn_span
        in
        Some
          (String.concat " "
             (Value_var.name (Mono.binding instance).var :: List.map text given)))
    (Mono.functions mono)

let declined mono =
  List.map
    (fun ({ callee; fn; figure } : Mono.declined) ->
      Printf.sprintf "%s %s %s" (Value_var.name callee) (place fn)
        (match figure with
        | Versions -> "versions"
        | Leaves count -> Printf.sprintf "leaves %d" count))
    (Mono.declined mono)

let strings = Alcotest.(list string)

let check_keys ?figures ?(gone = []) text expected =
  let { as_written; coded } = settled ?figures text in
  Alcotest.check strings "keys of the program as written" [] (keys as_written);
  Alcotest.check strings "keys" expected (keys coded);
  Alcotest.check strings "declined" gone (declined coded)

(* A loop of the program's own, its function applied in a nested helper. *)
let each =
  "fun each (f : int -> unit, n) =\n\
  \  let fun go i = if i < n then (f i; go (i + 1)) else () in go 0 end\n"

let case name text ?figures ?gone expected =
  Alcotest.test_case name `Quick (fun () ->
      check_keys ?figures ?gone text expected)

(* Parameters that take code. *)
let taken =
  [
    case "two fns at one loop are two keys"
      (each
      ^ "fun main () =\n\
        \ let val r = ref 0 in\n\
        \ each (fn i => r := !r + i, 3);\n\
        \ each (fn i => r := !r * i, 3);\n\
        \ !r end")
      [ "each t:5:8"; "each t:6:8" ];
    case "a fn that captures at two types is two keys"
      (each
      ^ "fun show (x : 'a, id : 'a -> 'a) r =\n\
        \ each (fn i => (id x; r := !r + i), 3)\n\
         fun main () = let val r = ref 0 in\n\
        \ show (1, fn x => x) r; show (true, fn x => x) r; !r end")
      [ "show t:6:11"; "show t:6:37"; "each t:4:8"; "each t:4:8" ];
    case "clauses that name the parameter apart, or not at all"
      "fun ap (f : int -> int, 0) = f 0\n\
      \  | ap (g, 1) = g 1\n\
      \  | ap (_, n) = n\n\
       fun main () = ap (fn x => x + 1, 0)"
      [ "ap t:4:19" ];
    case "curried parameters, one of them given a value"
      "fun two f g x : int = f (g x)\n\
       fun main () =\n\
      \ let val h = fn x => x * 2 in\n\
      \ two (fn x => x + 1) (fn x => x + 2) 3 + two h (fn x => x + 3) 4 end"
      [ "two t:4:7 t:4:23"; "two value t:4:49" ];
    case "a record parameter, its fields out of order"
      "fun ap {n : int, f : int -> int} = f n\n\
       fun main () = ap {n = 1, f = fn x => x + 1}"
      [ "ap t:2:30" ];
    case "an adapter gives its own code on"
      (each
      ^ "fun both (f, n) = each (fn i => (f i; f i), n)\n\
         fun main () = let val r = ref 0 in both (fn i => r := !r + i, 3); !r \
         end")
      [ "both t:4:42"; "each t:3:25" ];
    case "a call that applies what the function returns further"
      "fun pick (f : int -> bool) = if f 1 then fn x => x + 1 else fn x => x\n\
       fun main () = pick (fn x => x > 0) 2"
      [ "pick t:2:21" ];
    case "a function declared by a val"
      "val ap = fn (f : int -> int) => f 1\n\
       fun main () = ap (fn x => x + 1)"
      [ "ap t:2:19" ];
    case "an Array loop"
      "fun main () = let val k = 3 in\n\
      \ Array.length (Array.tabulate (4, fn i => i + k)) end"
      [ "arrayTabulate t:2:35" ];
  ]

(* Parameters and calls that take a value. *)
let values =
  [
    case "a parameter that is stored"
      "fun keep (f : int -> int) = let val r = ref f in f 1 + !r 2 end\n\
       fun main () = keep (fn x => x + 1)"
      [];
    case "a parameter that is returned"
      "fun same (f : int -> int) = f\nfun main () = same (fn x => x + 1) 2"
      [];
    case "a parameter passed to its own function"
      "fun app (f : int -> unit) xs = case xs of [] => () | x :: t => (f x; \
       app f t)\n\
       fun main () = app (fn x => ()) [1]"
      [];
    case "a parameter passed to another function"
      "fun ap (f : int -> int) = f 1\n\
       fun on (f : int -> int) = f 1 + ap f\n\
       fun main () = on (fn x => x + 1)"
      [];
    case "a layered pattern names it twice"
      "fun ap (f as g : int -> int) = f 1 + g 2\n\
       fun main () = ap (fn x => x + 1)"
      [];
    case "a name of the whole argument holds it"
      "fun ap (p as (f, n) : (int -> int) * int) = f n + #2 p\n\
       fun main () = ap (fn x => x + 1, 2)"
      [];
    case "a parameter of a type variable"
      "fun ig (x : 'a) = 1\nfun main () = ig (fn x : int => x)"
      [];
    case "a function declared inside another"
      "fun main () = let fun ap (f : int -> int) = f 1 in ap (fn x => x + 1) \
       end"
      [];
    case "a conditional between two functions"
      "fun ap (f : int -> int) = f 1\n\
       fun main () = ap (if ap (fn x => x) = 1 then fn x => x + 1 else fn x \
       => x + 2)"
      [ "ap t:2:26" ];
    case "a fn bound by a val"
      "fun ap (f : int -> int) = f 1\n\
       fun main () = let val g = fn x => x + 1 in ap g end"
      [];
    case "a call with an argument missing"
      "fun two (f : int -> int) x = f x\n\
       fun main () = let val h = two (fn x => x + 1) in h 1 end"
      [];
    case "a function used as a value"
      "fun ap (f : int -> int) = f 1\n\
       fun main () = let val h = ap in h (fn x => x + 1) end"
      [];
    case "a combinator the compiler expands"
      "fun main () = let val k = 2 in\n\
      \ Option.getOpt (Option.map (fn x => x + k) (SOME 1), 0) end"
      [];
    case "a function named through an opaque signature"
      "structure S :> sig val ap : (int -> int) -> int end = struct\n\
       fun ap f = f 1 end\n\
       fun main () = let val k = 1 in S.ap (fn x => x + k) end"
      [];
    case "a parameter that a fn written with at captures"
      "fun ap (f : int -> int, n) = region r limit 1024 in let\n\
      \  val g = (fn x => f x) at r in g n end end\n\
       fun main () = ap (fn x => x + 1, 2)"
      [];
    case "a parameter that a fn written with at captures through a function"
      "fun ap (f : int -> int, n) = let fun h x = f x in region r limit 1024 in let\n\
      \  val g = (fn x => h x) at r in g n end end end\n\
       fun main () = ap (fn x => x + 1, 2)"
      [];
  ]

let figures =
  let calls count =
    each
    ^ "fun main () = let val r = ref 0 in\n"
    ^ String.concat ";\n"
        (List.init count (fun _ -> " each (fn i => r := !r + i, 3)"))
    ^ "; !r end"
  in
  let given line = Printf.sprintf "each t:%d:8" line in
  [
    case "versions counts the calls that gave code" (calls 5)
      ~gone:[ "each t:8:8 versions" ]
      [ given 4; given 5; given 6; given 7 ];
    case "versions counts a function at its type leaves"
      "fun ap (f : 'a -> 'a, x) = f x\n\
       fun main () = (ap (fn x => not x, true); ap (fn x => not x, true); ap \
       (fn x => x + 1, 1); ap (fn x => x + 2, 1))"
      ~figures:{ versions = 1; leaves = 4 }
      ~gone:[ "ap t:2:46 versions"; "ap t:2:95 versions" ]
      [ "ap t:2:20"; "ap t:2:72" ];
    case "leaves counts what a fn captures, a leaf of no word among them"
      "datatype one = One\n\
       fun ap (f : int -> int) = f 1\n\
       fun id (x : 'a) = x\n\
       fun main () = let val (a, b, c, d) = (id 1, id 2, id 3, id 4)\n\
      \ val z = id One and u = id () in\n\
      \ ap (fn x => a + b + c + d);\n\
      \ ap (fn x => (u; a + b + c + d));\n\
      \ ap (fn x => case z of One => a + b + c + d) end"
      ~gone:[ "ap t:8:6 leaves 5" ]
      [ "ap t:6:6"; "ap t:7:6" ];
    case "a chain of adapters stops widening at leaves"
      "fun a0 (f : int -> int, g : int -> int) = f 1 + g 2\n\
       fun a1 (f : int -> int, g : int -> int) = a0 (fn x => f (g x), fn x => \
       g (f x))\n\
       fun a2 (f : int -> int, g : int -> int) = a1 (fn x => f (g x), fn x => \
       g (f x))\n\
       fun a3 (f : int -> int, g : int -> int) = a2 (fn x => f (g x), fn x => \
       g (f x))\n\
       fun main () = let val r = ref 1 in a3 (fn x => !r + x, fn x => !r * x) \
       end"
      ~gone:
        [
          "a0 t:2:47 leaves 8"; "a0 t:2:64 leaves 8";
        ]
      [ "a3 t:5:40 t:5:56"; "a2 t:4:47 t:4:64"; "a1 t:3:47 t:3:64" ];
    case "two functions that give each other a new fn end"
      "fun f (g : int -> int, n) = if n = 0 then g 0 else h (fn x => g x + 1, \
       n - 1)\n\
       and h (g : int -> int, n) = if n = 0 then g 0 else f (fn x => g x + 2, \
       n - 1)\n\
       fun main () = f (fn x => x, 9)"
      ~figures:{ versions = 2; leaves = 4 }
      ~gone:[ "f t:2:55 versions"; "h t:1:55 versions"; "f t:2:55 versions" ]
      [ "f t:3:18"; "h t:1:55"; "f t:2:55"; "h t:1:55" ];
  ]

(* Each code as "LEAF in FUNCTION: NAME/LEAVES ...": the place of its
   parameter among the leaves of the function's parameters, and the values it
   holds. *)
let holdings mono =
  List.concat_map
    (fun instance ->
      List.filter_map
        (fun ({ parameter = _; leaf; fn_code } : Mono.given) ->
          Option.map
            (fun (code : Mono.fn_code) ->
              String.concat " "
                (Printf.sprintf "%d in %s:" leaf
                   (Value_var.name (Mono.binding instance).var)
                :: List.map
                     (fun (held : Mono.held_value) ->
                       Printf.sprintf "%s/%d" held.held_name
                         (List.length held.held_leaves))
                     code.holds))
            fn_code)
        (Mono.given instance))
    (Mono.functions mono)

let holds =
  let case ?figures name text expected =
    Alcotest.test_case name `Quick (fun () ->
        Alcotest.check strings "holdings" expected
          (holdings (settled ?figures text).coded))
  in
  [
    case "the parameter after leaves of several kinds"
      "fun ap (x : 'a) (((y : int, u : unit), z : int * int), f : int -> int) \
       =\n\
      \ f y\n\
       fun main () = ap (1, 2, 3) (((1, ()), (2, 3)), fn x => x)"
      [ "6 in ap:" ];
    case ~figures:{ versions = 4; leaves = 5 }
      "a code's values stand where the variable that holds it was bound"
      "fun ap (f : int -> int) = f 1\n\
       fun on (j, f : int -> int, k : int) = ap (fn x => f x + j + k)\n\
       fun main () = let val r = ref 1 val k = !r val p = (k, true)\n\
      \ val u = () in on (k, fn x => (u; #1 p + x + !r), 2) end"
      [ "1 in on: r/1 p/2"; "0 in ap: j/1 r/1 p/2 k/1" ];
    case "values of no leaf are none, however long the chain of adapters"
      (let adapter n =
         Printf.sprintf
           "fun a%d (f : int -> int, g : int -> int) =\n\
           \ a%d (fn x => f (g x), fn x => g (f x))\n"
           n (n - 1)
       in
       "fun id (x : 'a) = x\n\
        fun a0 (f : int -> int, g : int -> int) = f 1 + g 2\n"
       ^ String.concat "" (List.init 16 (fun n -> adapter (n + 1)))
       ^ "fun main () = let val u = id () in\n\
         \ a16 (fn x => (u; x), fn x => (u; x)) end")
      (List.concat_map
         (fun n ->
           [ Printf.sprintf "0 in a%d:" n; Printf.sprintf "1 in a%d:" n ])
         (List.init 17 (fun n -> 16 - n)));
  ]

(* Lowering's question about each call of [main]'s body, a sequence, answered
   with the instance the walk made for it: its code, or a value where the
   figure declined it. *)
let rec calls coded main (exp : Typed_tree.exp) =
  match exp.desc with
  | Sequence parts -> List.concat_map (calls coded main) parts
  | Apply { func = { desc = Var var; ty; span }; arg } ->
      let callee =
        Mono.callee coded (Mono.function_place main) span var ty [ arg ]
      in
      List.map
        (fun (given : Mono.given) ->
          Option.fold ~none:"value"
            ~some:(fun (code : Mono.fn_code) -> place code.fn_span)
            given.fn_code)
        (Mono.given callee)
  | Apply _ | Tuple _ | Literal _ | Var _ | Con _ | Operation _ | Select _
  | Record _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _ | Case _
  | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      Alcotest.fail "a call"

let found () =
  let { coded; as_written = _ } =
    settled
      ~figures:{ versions = 1; leaves = 4 }
      "fun ap (f : int -> int) = f 1\n\
       fun main () = (ap (fn x => x); ap (fn x => x + 1))"
  in
  Alcotest.check strings "found" [ "t:2:20"; "value" ]
    (match Mono.functions coded with
    | main :: _ ->
        List.concat_map
          (fun (clause : Typed_tree.clause Ast.node) ->
            calls coded main clause.desc.clause_body)
          (Mono.binding main).clauses
    | [] -> [])

(* The tuning benchmarks: the calls that give a [fn], in the order they are
   decided. *)

let benchmark_path name =
  Printf.sprintf "../../bench/%s/%s.sml" name
    (String.map (fun c -> if c = '-' then '_' else c) name)

let read_file path = In_channel.with_open_bin path In_channel.input_all

let tuning name expected gone =
  Alcotest.test_case name `Quick (fun () ->
      let path = benchmark_path name in
      let { coded; as_written = _ } = settled ~path (read_file path) in
      Alcotest.check strings "keys" expected (keys coded);
      Alcotest.check strings "declined" gone (declined coded))

let benchmarks =
  [
    tuning "life" [ "accumulate life.sml:146:15" ] [];
    tuning "fannkuch"
      [
        "arrayTabulate fannkuch.sml:67:36";
        "for fannkuch.sml:85:37";
        "for fannkuch.sml:76:26";
        "for fannkuch.sml:52:29";
      ]
      [];
    tuning "mpuz"
      [
        "fold mpuz.sml:56:34";
        "foldRow mpuz.sml:57:30";
        "fold mpuz.sml:38:35";
        "foldRow mpuz.sml:63:40";
        "fold mpuz.sml:66:43";
      ]
      [ "foreach mpuz.sml:89:28 leaves 11" ];
    tuning "storage" [ "arrayTabulate storage.sml:49:18" ] [];
    tuning "bounce"
      [
        "arrayTabulate bounce.sml:70:44";
        "app bounce.sml:74:21";
        "appi array.sml:115:23";
      ]
      [];
    tuning "knuth-bendix"
      [
        "for_all knuth_bendix.sml:277:29";
        "exists knuth_bendix.sml:281:28";
        "for_all knuth_bendix.sml:258:27";
        "exists knuth_bendix.sml:262:26";
        "partition knuth_bendix.sml:360:34";
        "it_list knuth_bendix.sml:193:16";
        "try_find knuth_bendix.sml:215:13";
        "change knuth_bendix.sml:142:31";
        "exists knuth_bendix.sml:88:31";
        "it_list2 knuth_bendix.sml:177:19";
      ]
      [];
  ]

(* The sections and the listing of a build. *)
let built options text =
  let made = function
    | Ok made -> made
    | Error (Driver.Refused texts) -> Alcotest.fail (String.concat "\n" texts)
    | Error (Internal text) -> Alcotest.fail text
  in
  let program = made (Driver.program options ~path:"t" text) in
  (Driver.sections program, made (Driver.listing program))

(* The switch: the listing of a build that has it on ends with the instances
   the program with functions as code would have, said to be uncompiled, and
   its sections are those of the build with it off. *)
let switch () =
  let text =
    each ^ "fun main () = let val r = ref 0 in each (fn i => r := !r + i, 3); \
            !r end"
  in
  let kept, plain = built Driver.chosen text
  and given, listed = built { Driver.chosen with closures = Give_code } text in
  Alcotest.(check bool) "the same sections" true (kept = given);
  let length = String.length plain in
  Alcotest.(check string)
    "the listing starts alike" plain
    (String.sub listed 0 length);
  let rest = String.sub listed length (String.length listed - length) in
  Alcotest.check strings "the instances"
    [
      "functions as code, not compiled:";
      "function main.0 = main";
      "function each.2 = each given f = fn.1 (t:3:42)";
      "function go.3 = go in each.2";
    ]
    (List.filter
       (fun line ->
         String.starts_with ~prefix:"functions as code" line
         || String.starts_with ~prefix:"function " line)
       (String.split_on_char '\n' rest))

let () =
  Alcotest.run "functions_as_code"
    [
      ("parameters that take code", taken);
      ("values", values);
      ("figures", figures);
      ("holdings", holds);
      ( "lookup",
        [ Alcotest.test_case "each call's instance is found" `Quick found ] );
      ("tuning benchmarks", benchmarks);
      ( "switch",
        [ Alcotest.test_case "the listing of a build" `Quick switch ] );
    ]
