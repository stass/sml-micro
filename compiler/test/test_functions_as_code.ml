(* Tests of functions as code: which calls give the code of a [fn], or of a
   known function named with fewer arguments than it takes, to a parameter
   their function only applies or passes on to itself (Code_parameter, Mono),
   counted on small programs whose keys are worked out by hand, one rule each, and on
   the tuning benchmarks, whose calls that give a [fn] a census of the
   compiled programs listed; that each function of the Basis that takes a
   function takes code; the functions declined, by cause; what a code
   holds and where the parameter it is given stands; that lowering finds the
   instance each call was decided to call; that the program as written has no
   code in any key; the core programs lowered from small programs, whole; and
   that the checks of a core program accept those of larger ones. *)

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

let lowered_exn authority expansion mono =
  match Lower.program authority expansion mono with
  | Ok program -> program
  | Error error -> Alcotest.fail (Lower.describe_error error)

let settled_exn = function
  | Ok mono -> mono
  | Error error -> Alcotest.fail (Mono.describe_error error)

(* The program as written, and the one with functions as code, which [lower]
   makes a core program. *)
type settled = { as_written : Mono.t; coded : Mono.t; lower : unit -> string }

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
  let names, authority = Core_name.program_names () in
  let coded =
    settled_exn
      (Mono.with_code names figures
         ~expanded:(Combinator_expansion.expands expansion)
         as_written)
  in
  let lower () = Core_print.program (lowered_exn authority expansion coded) in
  { as_written; coded; lower }

let place (span : Span.t) =
  let text = Span.describe span in
  match String.rindex_opt text '/' with
  | Some slash -> String.sub text (slash + 1) (String.length text - slash - 1)
  | None -> text

let place_file span = List.hd (String.split_on_char ':' (place span))

(* An instance's code, as "FUNCTION FILE:LINE:COLUMN", "value" where a
   parameter beside it is given a value. *)
let keys mono =
  List.filter_map
    (fun instance ->
      let given = Mono.given instance in
      if List.for_all (fun (g : Mono.given) -> Option.is_none g.given_code) given
      then None
      else
        let text (g : Mono.given) =
          match g.given_code with
          | None -> "value"
          | Some code -> place code.given_at
        in
        Some
          (String.concat " "
             (Value_var.name (Mono.binding instance).var :: List.map text given)))
    (Mono.functions mono)

let declined mono =
  List.map
    (fun ({ callee; given_at; cause } : Mono.declined) ->
      Printf.sprintf "%s %s %s" (Value_var.name callee) (place given_at)
        (match cause with
        | Versions -> "versions"
        | Leaves count -> Printf.sprintf "leaves %d" count
        | Written_in_callee -> "written in it"))
    (Mono.declined mono)

let strings = Alcotest.(list string)

let check_keys ?figures ?(gone = []) text expected =
  let { as_written; coded; lower = _ } = settled ?figures text in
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

(* Figures small enough for a short program to exceed. *)
let four : Mono.figures = { versions = 4; leaves = 4 }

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
    case "a function named with no argument, one missing and two"
      "fun inc x = x + 1\n\
       fun add a b = a + b\n\
       fun three a b c = a + b * c\n\
       fun ap (f : int -> int) = f 1\n\
       fun on (f : int -> int -> int) = f 1 2\n\
       fun main () = ap inc + ap (add 2) + ap (three 3 4) + on (three 5) + on add"
      [ "ap t:6:18"; "ap t:6:28"; "ap t:6:41"; "on t:6:58"; "on t:6:72" ];
    case "a function declared in another, which holds what it captures"
      (each
      ^ "fun main () = let val r = ref 0 fun put k i = r := !r + k * i in\n\
        \ each (put 2, 3); !r end")
      [ "each t:4:8" ];
    case "a function named through an opaque signature, given"
      "structure S :> sig val inc : int -> int end = struct\n\
       fun inc x = x + 1 end\n\
       fun ap (f : int -> int) = f 1\n\
       fun main () = ap S.inc"
      [ "ap t:4:18" ];
    case "an Array loop"
      "fun main () = let val k = 3 in\n\
      \ Array.length (Array.tabulate (4, fn i => i + k)) end"
      [ "arrayTabulate t:2:35" ];
  ]

(* Parameters that take code and that their function passes on to itself: one
   instance for the call from outside, which every call that passes them on
   calls. *)
let passed_on =
  [
    case "in tail position, by clauses that name the parameter apart"
      "fun app (f : int -> unit) (x :: xs) = (f x; app f xs)\n\
      \  | app _ [] = ()\n\
       fun some (f : int -> bool) [x] = f x\n\
      \  | some g (x :: xs) = g x orelse some g xs\n\
      \  | some _ [] = false\n\
       fun main () = (app (fn x => ()) [1]; some (fn x => x > 1) [1, 2])"
      [ "app t:6:21"; "some t:6:44" ];
    case "in a call that returns, through a tuple and a record"
      "fun sum (n, {f : int -> int, k : int}) = if n = 0 then k else f n + \
       sum (n - 1, {k = k, f = f})\n\
       fun main () = let val j = !(ref 1) in sum (3, {f = fn x => x + j, k = 1}) end"
      [ "sum t:2:52" ];
    case "from a nested function, a loop, a fn and a polymorphic val"
      "datatype tree = Node of int * tree list\n\
       fun walk (f : int -> int) (Node (x, ts)) =\n\
      \ let fun all [] = 0 | all (t :: ts) = walk f t + all ts in f x + all ts end\n\
       fun each (f : int -> unit) (Node (x, ts)) = (f x; List.app (fn t => \
       each f t) ts)\n\
       fun again (f : int -> int, n) = let val r = ref n in\n\
      \ while !r > 0 do r := again (f, !r - 1); f n end\n\
       fun poly (f : int -> int, n) =\n\
      \ let val p = fn y => (if n = 0 then f 0 else poly (f, n - 1); y) in\n\
      \ if p true then p 1 else 0 end\n\
       fun main () = let val t = Node (1, []) in\n\
      \ each (fn x => ()) t; walk (fn x => x) t + again (fn x => 0, 2) + poly (fn x => x, 1) end"
      [ "each t:11:8"; "walk t:11:29"; "again t:11:51"; "poly t:11:73"; "app t:4:61" ];
    case "a call that is an argument of another"
      "fun twice (f : int -> int, n) = if n > 9 then n else twice (f, twice (f, \
       f n))\n\
       fun main () = twice (fn x => x + 1, 0)"
      [ "twice t:2:22" ];
    case "a call whose result is applied further"
      "fun nth (f : int -> int) = fn n => if n = 0 then f 0 else nth f (n - 1)\n\
       fun main () = nth (fn x => x + 1) 3"
      [ "nth t:2:20" ];
    case "at two types of the elements"
      "fun fold f b (x :: xs) = fold f (f (x, b)) xs | fold _ b [] = b\n\
       fun main () = fold (fn (x, n) => x + n) 0 [1, 2]\n\
      \ + fold (fn (x, n) => if x then n else 0) 1 [true]"
      [ "fold t:2:21"; "fold t:3:10" ];
    case "two parameters, one of them given a value"
      "fun both (f : int -> int, g : int -> int, n) = if n = 0 then f 0 + g 0 \
       else both (f, g, n - 1)\n\
       fun main () = let val h = fn x => x * 2 in\n\
      \ both (fn x => x + 1, fn x => x + 2, 3) + both (h, fn x => x + 3, 4) end"
      [ "both t:3:8 t:3:23"; "both value t:3:52" ];
    (* A code for [k] would have the call name an instance that holds one of
       the two codes. *)
    case "beside a parameter given a new fn, which is a value"
      "fun fold (f : int * int -> int, k : int -> int, n) = if n = 0 then k 0 \
       else fold (f, fn x => k (f (n, x)), n - 1)\n\
       fun main () = fold (fn (x, y) => x + y, fn x => x, 3)"
      [ "fold t:2:21" ];
    case "beside a parameter given a new fn, each in one of two calls"
      "fun two (f : int -> int, g : int -> int, n) = if n = 0 then f 0 + g 0 \
       else if n = 1 then two (f, fn x => g x, 0) else two (fn x => f x, g, 1)\n\
       fun main () = two (fn x => x + 1, fn x => x + 2, 3)"
      [];
    case "beside a value that the call passes on, which leaves the other its code"
      "fun go (f : int -> int, k : int -> int, n) =\n\
      \ if n = 0 then k (List.length (List.map f [1])) else go (f, fn x => k x, n - 1)\n\
       fun main () = go (fn x => x, fn x => x + 1, 3)"
      ~gone:[ "go t:2:61 written in it"; "go t:2:61 written in it" ]
      [ "go t:3:30" ];
    case "in one call, where another gives a new fn"
      "fun go (f : int -> int, n) = if n = 0 then f 0 else if n > 5 then go (f, \
       n - 1) else go (fn x => f x + n, n - 1)\n\
       fun main () = go (fn x => x, 9)"
      ~gone:[ "go t:1:90 written in it"; "go t:1:90 written in it" ]
      [ "go t:2:19" ];
    case "past versions, by the instance of values"
      "fun rep (f : int -> int, n) = if n = 0 then f 0 else rep (f, n - 1)\n\
       fun main () = rep (fn x => x, 1) + rep (fn x => x + 1, 2)"
      ~figures:{ versions = 1; leaves = 4 }
      ~gone:[ "rep t:2:41 versions" ]
      [ "rep t:2:20" ];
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
    case "a parameter written in another's place in a call of its function"
      "fun turn (f : int -> int, g : int -> int, n) = if n = 0 then f 0 else \
       turn (g, f, n - 1)\n\
       fun main () = turn (fn x => x + 1, fn x => x + 2, 3)"
      [];
    case "another value of the parameter's name, passed in its place"
      "fun ap (f : int -> int, n) = if n = 0 then f 0 else\n\
      \ let val f = fn x => x + n in ap (f, 0) end\n\
       fun on (f : int -> int, n) = if n = 0 then f 0 else\n\
      \ let val g = f val f = fn x => x + n in on (f, 0) + g 1 end\n\
       fun main () = on (fn x => x + 1, 3)"
      [];
    case "a parameter given to its own function, an argument missing"
      "datatype tree = Node of int * tree list\n\
       fun walk (f : int -> unit) (Node (x, ts)) = (f x; List.app (walk f) ts)\n\
       fun main () = walk (fn x => ()) (Node (1, []))"
      [ "app t:2:61" ];
    case "a parameter passed to another function of its group"
      "fun even (f : int -> int, n) = if n = 0 then f 0 else odd (f, n - 1)\n\
       and odd (f : int -> int, n) = if n = 0 then f 1 else even (f, n - 1)\n\
       fun main () = even (fn x => x + 1, 3)"
      [];
    case "a parameter passed on by a fn written with at"
      "fun ap (f : int -> int, n) = if n = 0 then f 0 else\n\
      \ region r limit 1024 in let val g = (fn x => ap (f, x)) at r in g 0 end end\n\
       fun main () = ap (fn x => x + 1, 2)"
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
    case "a constructor, a primitive and a value"
      "datatype one = One of int\n\
       fun ap (f : int -> one) = f 1\n\
       fun two (f : int * int -> int) = f (1, 2)\n\
       fun three (f : int -> int) = f 3\n\
       fun main () = let val add = fn a => fn b => a + b in\n\
      \ (ap One; two op+; three (add 1)) end"
      [];
    case "a call of a function that answers one, all its arguments given"
      "fun add a = fn b => a + b\n\
       fun ap (f : int -> int) = f 1\n\
       fun main () = ap (add 2)"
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

let declines =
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
      ~figures:four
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
      ~figures:four
      ~gone:[ "ap t:8:6 leaves 5" ]
      [ "ap t:6:6"; "ap t:7:6" ];
    case "leaves counts the arguments given to a function, and its captures"
      "fun sum (a, b, c) (d : int * int) x = a + b + c + #1 d + #2 d + x\n\
       fun ap (f : int -> int) = f 1\n\
       fun main () = let val p = (4, 5) val z = !(ref 1)\n\
      \ fun more (a, b, c) x = a + b + c + z + x in\n\
      \ ap (sum (1, 2, 3) p) + ap (more (1, 2, 3)) end"
      ~figures:four
      ~gone:[ "ap t:5:6 leaves 5" ]
      [ "ap t:5:29" ];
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
      ~figures:four
      ~gone:
        [
          "a0 t:2:47 leaves 8"; "a0 t:2:64 leaves 8";
        ]
      [ "a3 t:5:40 t:5:56"; "a2 t:4:47 t:4:64"; "a1 t:3:47 t:3:64" ];
    (* Seed: decide the call as any other, and each function has as many
       instances as [versions] lets it. *)
    case "a function that gives itself a fn written in it"
      "fun f (g : int -> int, n) = if n = 0 then g 0 else f (fn x => g x + 1, \
       n - 1)\n\
       fun h (g : int -> int, n) = let fun go i = if i = 0 then g 0 else\n\
      \ h (fn x => g x + i, i - 1) in go n end\n\
       fun main () = f (fn x => x, 9) + h (fn x => x, 9)"
      ~gone:
        [
          "f t:1:55 written in it"; "f t:1:55 written in it";
          "h t:3:5 written in it"; "h t:3:5 written in it";
        ]
      [ "f t:4:18"; "h t:4:37" ];
    case "a function that gives itself a fn written in a polymorphic val"
      "fun k (g : int -> int, n) =\n\
      \ let val p = fn y => (if n = 0 then g 0 else k (fn x => g x + 1, n - 1); y) in\n\
      \ if p true then p 1 else 0 end\n\
       fun main () = k (fn x => x, 9)"
      ~gone:(List.init 4 (fun _ -> "k t:2:49 written in it"))
      [ "k t:4:18" ];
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
        (fun ({ parameter = _; leaf; given_code } : Mono.given) ->
          Option.map
            (fun (code : Mono.given_code) ->
              String.concat " "
                (Printf.sprintf "%d in %s:" leaf
                   (Value_var.name (Mono.binding instance).var)
                :: List.map
                     (fun (held : Mono.held_value) ->
                       Printf.sprintf "%s/%d" held.held_name
                         (List.length held.held_leaves))
                     code.holds))
            given_code)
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
            ~some:(fun (code : Mono.given_code) -> place code.given_at)
            given.given_code)
        (Mono.given callee)
  | Apply _ | Tuple _ | Literal _ | Var _ | Con _ | Operation _ | Select _
  | Record _ | List _ | Let _ | Andalso _ | Orelse _ | If _ | While _ | Case _
  | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      Alcotest.fail "a call"

let found () =
  let { coded; _ } =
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
      let { coded; _ } = settled ~path (read_file path) in
      Alcotest.check strings "keys" expected (keys coded);
      Alcotest.check strings "declined" gone (declined coded))

let benchmarks =
  [
    tuning "life"
      [
        "accumulate life.sml:146:15";
        "filter life.sml:122:31";
        "collect life.sml:123:33";
        "exists life.sml:63:26";
        "accumulate life.sml:71:56";
        "accumulate life.sml:53:22";
        "accumulate life.sml:53:22";
        "filter life.sml:80:26";
        "filter life.sml:81:28";
        "accumulate life.sml:69:29";
        "filter life.sml:92:28";
        "accumulate life.sml:53:22";
        "accumulate life.sml:53:22";
        "accumulate life.sml:53:22";
      ]
      [];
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
        "exists mpuz.sml:58:27";
        "map mpuz.sml:83:17";
        "fold mpuz.sml:38:35";
        "foldRow mpuz.sml:63:40";
        "fold mpuz.sml:66:43";
      ]
      [ "foreach mpuz.sml:89:28 leaves 11" ];
    tuning "twenty-four" [] [ "insert twenty_four.sml:105:22 written in it" ];
    tuning "navier-stokes"
      [
        "foldl navier_stokes.sml:241:18";
        "foldli array.sml:152:31";
        "modify navier_stokes.sml:213:29";
        "for navier_stokes.sml:207:16";
        "modifyi array.sml:130:29";
        "modifyi navier_stokes.sml:91:18";
        "for navier_stokes.sml:95:18";
        "for navier_stokes.sml:96:48";
        "for navier_stokes.sml:161:19";
        "for navier_stokes.sml:162:49";
        "for navier_stokes.sml:170:19";
        "for navier_stokes.sml:171:49";
        "for navier_stokes.sml:131:19";
        "for navier_stokes.sml:132:21";
        "for navier_stokes.sml:103:24";
        "for navier_stokes.sml:104:20";
        "for navier_stokes.sml:69:21";
        "for navier_stokes.sml:73:21";
      ]
      [];
    tuning "splay"
      [
        "repeat splay.sml:230:23";
        "repeat splay.sml:231:32";
        "foldKeys splay.sml:218:17";
        "arrayTabulate splay.sml:87:41";
      ]
      [];
    tuning "storage" [ "arrayTabulate storage.sml:49:18" ] [];
    tuning "bounce"
      [
        "arrayTabulate bounce.sml:70:44";
        "app bounce.sml:74:21";
        "appi array.sml:116:23";
      ]
      [];
    tuning "knuth-bendix"
      [
        "kb_completion knuth_bendix.sml:432:22";
        "rpo knuth_bendix.sml:417:32 knuth_bendix.sml:417:49";
        "foldl knuth_bendix.sml:427:15";
        "foldl knuth_bendix.sml:423:18";
        "for_all knuth_bendix.sml:277:29";
        "gt_ord knuth_bendix.sml:277:45";
        "exists knuth_bendix.sml:281:28";
        "ge_ord knuth_bendix.sml:281:44";
        "for_all knuth_bendix.sml:258:27";
        "exists knuth_bendix.sml:262:26";
        "allEq knuth_bendix.sml:113:40";
        "partition knuth_bendix.sml:360:34";
        "map knuth_bendix.sml:364:43";
        "map knuth_bendix.sml:367:39";
        "map knuth_bendix.sml:322:13";
        "it_list knuth_bendix.sml:193:16";
        "exists knuth_bendix.sml:166:45";
        "try_find knuth_bendix.sml:215:13";
        "map knuth_bendix.sml:332:60";
        "map knuth_bendix.sml:318:13";
        "exists knuth_bendix.sml:210:42";
        "it_list knuth_bendix.sml:293:30";
        "map knuth_bendix.sml:124:62";
        "change knuth_bendix.sml:142:31";
        "map knuth_bendix.sml:292:26";
        "super_sons knuth_bendix.sml:302:40";
        "exists knuth_bendix.sml:88:31";
        "it_list2 knuth_bendix.sml:154:38";
        "it_list knuth_bendix.sml:293:30";
        "it_list2 knuth_bendix.sml:177:19";
        "map knuth_bendix.sml:292:26";
        "map knuth_bendix.sml:161:13";
      ]
      [];
  ]

(* The Basis: a function there that takes a function only applies it, or passes
   it on to itself, so that it takes code.  A program that uses one that hands
   its parameter on to another function pays for a closure, and for a call
   through it at each step. *)

(* The functions that take a function and no code for it, each as "FILE NAME"
   with the reason it cannot be written as a loop that applies it. *)
let basis_exceptions : (string * string) list = []

let total count types =
  List.fold_left (fun sum ty -> sum + count ty) 0 types

let parts (view : Types.view) =
  match view with
  | Tuple types -> types
  | Record fields ->
      List.map (fun (field : Types.field) -> field.field_ty) fields
  | Function _ | Variable _ | Constructed _ -> []

(* The function leaves of a type, through its tuples and records. *)
let rec function_leaves ty =
  match Types.revealed_view ty with
  | Function _ -> 1
  | (Tuple _ | Record _) as view -> total function_leaves (parts view)
  | Variable _ | Constructed _ -> 0

(* The functions that a function of type [ty] is given, by every argument it
   takes in turn, or that the functions in a tuple or a record are. *)
let rec functions_given ty =
  match Types.revealed_view ty with
  | Function { domain; range } ->
      function_leaves domain + functions_given range
  | (Tuple _ | Record _) as view -> total functions_given (parts view)
  | Variable _ | Constructed _ -> 0

let takes_code (binding : Typed_tree.function_binding) =
  (* What a name refers to matters only to a [fn] written with [at], which no
     function of the Basis has. *)
  let captures = Captures.of_functions (fun _ -> Captures.Value) [ binding ] in
  List.length (Code_parameter.of_function captures binding)
  = functions_given binding.function_ty

let is_name (exp : Typed_tree.exp) =
  match exp.desc with
  | Var _ | Operation _ -> true
  | Literal _ | Con _ | Tuple _ | Select _ | Record _
  | Sequence _ | List _ | Let _ | Apply _ | Andalso _ | Orelse _ | If _
  | While _ | Case _ | Fn _ | Region_block _ | At _ | Build _ | Parse _ ->
      false

(* The functions of [dec] that take a function and no code for it.  A [val]
   may only give another name to a function, or name a primitive, whose body
   is a function judged where it is declared; any other [val] of such a type
   is listed by its place. *)
let rec without_code (dec : Typed_tree.dec) =
  match dec.desc with
  | Fun { functions; _ } ->
      List.filter_map
        (fun (binding : Typed_tree.function_binding) ->
          if takes_code binding then None
          else
            let file = place_file (Value_var.span binding.var) in
            Some (file ^ " " ^ Value_var.name binding.var))
        functions
  | Val bindings ->
      List.filter_map
        (fun ({ pattern; definition; _ } : Typed_tree.val_binding) ->
          if functions_given pattern.ty = 0 || is_name definition then None
          else Some (place pattern.span))
        bindings
  | Local { hidden; visible } -> List.concat_map without_code (hidden @ visible)
  | Datatype _ -> []

let basis () =
  match Basis_fixture.infer [] with
  | Error error -> Alcotest.fail (Type_error.describe error)
  | Ok declarations ->
      Alcotest.check strings "the functions that take no code"
        (List.map fst basis_exceptions)
        (List.concat_map without_code declarations)

(* The core programs, worked out by hand: a code is direct code with its
   argument and then what it holds, in the order those were bound; a call of
   an instance passes its values and then what each code it gives holds; and
   nested functions, a loop, a [fn] of a closure and a further code take what
   a code holds as they take variables. *)
let core_programs =
  let case name text expected =
    Alcotest.test_case name `Quick (fun () ->
        Alcotest.(check string)
          "the core program" expected
          ((settled text).lower ()))
  in
  [
    (* Seed: give a call the values that the outermost call being lowered
       holds, and the [fn]'s call names a variable out of its scope. *)
    case "a parameter passed on by a fn in an argument of a call that passes it on"
      "fun ap (g : int -> int, n) = g n\n\
       fun go (f : int -> int, n) = if n < 1 then f n else go (f, ap (fn y => go (f, y), n))\n\
       fun main () = let val j = !(ref 1) in go (fn x => x + j, 0) end"
      {|fun main.0 () : (int) =
  let t.5 : int ref = ref (1:int)
  let j.6 : int = read t.5.0
  let t.10 : int = call go.2 (0:int, j.6)
  in (t.10)
fun fn.1 (x.8 : int, j.7 : int) : (int) =
  let t.9 : int = add@int x.8 j.7
  in (t.9)
fun go.2 (n.13 : int, j.11 : int) : (int) =
  let t.14 : bool = lt@int n.13 1:int
  let t.21 : int = match (t.14)
    | true =>
      let t.20 : int = call fn.1 (n.13, j.11)
      in (t.20)
    | false =>
      let t.18 : int = call ap.4 (n.13, j.11)
      let t.19 : int = call go.2 (t.18, j.11)
      in (t.19)
  in (t.21)
fun fn.3 (y.16 : int, j.15 : int) : (int) =
  let t.17 : int = call go.2 (y.16, j.15)
  in (t.17)
fun ap.4 (n.24 : int, j.22 : int) : (int) =
  let t.25 : int = call fn.3 (n.24, j.22)
  in (t.25)
|};
    (* Seeds: drop the values the code holds at the call that passes it on, or
       give that call a value, and no such program is made. *)
    case "a parameter passed on, in an argument of a call that passes it on"
      "fun go (f : int -> int, n) = if n > 9 then n else go (f, go (f, f n))\n\
       fun main () = let val j = !(ref 1) in go (fn x => x + j, 0) end"
      {|fun main.0 () : (int) =
  let t.3 : int ref = ref (1:int)
  let j.4 : int = read t.3.0
  let t.8 : int = call go.2 (0:int, j.4)
  in (t.8)
fun fn.1 (x.6 : int, j.5 : int) : (int) =
  let t.7 : int = add@int x.6 j.5
  in (t.7)
fun go.2 (n.11 : int, j.9 : int) : (int) =
  let t.12 : bool = gt@int n.11 9:int
  let t.16 : int = match (t.12)
    | true =>
      in (n.11)
    | false =>
      let t.13 : int = call fn.1 (n.11, j.9)
      let t.14 : int = call go.2 (t.13, j.9)
      let t.15 : int = call go.2 (t.14, j.9)
      in (t.15)
  in (t.16)
|};
    case "every use of a code"
      {|fun each (f : int -> unit, n) =
  let fun go i = if i < n then (f i; go (i + 1)) else () in go 0 end
fun twice f 0 = f 0
  | twice (g : int -> int) n = let val k = ref 0 val h = fn x => g (g x) in while !k < n do k := g (!k); h (!k) end
fun never (_ : int -> int, x) = x : int
fun both (f, n) = each (fn i => (f i; f i), n)
fun main () = let val a = ref 1 val b = ref 2 val u = () val c = !a in
  both (fn i => (u; a := !b - i), 3);
  twice (fn x => x * c + 1) 5 + never (fn x => x + c, 1) end
|}
      {|fun main.0 () : (int) =
  let a.10 : int ref = ref (1:int)
  let b.11 : int ref = ref (2:int)
  let c.12 : int = read a.10.0
  let () = call both.2 (3:int, a.10, b.11)
  let t.22 : int = call twice.4 (5:int, c.12)
  let t.26 : int = call never.6 (1:int, c.12)
  let t.27 : int = add@int t.22 t.26
  in (t.27)
fun fn.1 (i.15 : int, a.13 : int ref, b.14 : int ref) : () =
  let t.16 : int = read b.14.0
  let t.17 : int = sub@int t.16 i.15
  let () = write a.13.0 t.17
  in ()
fun fn.3 (x.19 : int, c.18 : int) : (int) =
  let t.20 : int = mul@int x.19 c.18
  let t.21 : int = add@int t.20 1:int
  in (t.21)
fun fn.5 (x.24 : int, c.23 : int) : (int) =
  let t.25 : int = add@int x.24 c.23
  in (t.25)
fun both.2 (n.31 : int, a.28 : int ref, b.29 : int ref) : () =
  let () = call each.8 (n.31, a.28, b.29)
  in ()
fun fn.7 (i.34 : int, a.32 : int ref, b.33 : int ref) : () =
  let () = call fn.1 (i.34, a.32, b.33)
  let () = call fn.1 (i.34, a.32, b.33)
  in ()
fun twice.4 (arg.37 : int, c.35 : int) : (int) =
  let t.59 : int = match (arg.37)
    | 0:int =>
      let t.39 : int = call fn.3 (0:int, c.35)
      in (t.39)
    | n.41 =>
      let k.42 : int ref = ref (0:int)
      let h.48 : (int -> int) = fn h.47 (c.35)
      let () = call while.52 (c.35, n.41, k.42)
      let t.57 : int = read k.42.0
      let t.58 : int = call h.47 with h.48 (t.57)
      in (t.58)
  in (t.59)
fun h.47 (x.44 : int, c.43 : int) : (int) =
  let t.45 : int = call fn.3 (x.44, c.43)
  let t.46 : int = call fn.3 (t.45, c.43)
  in (t.46)
fun while.52 (c.49 : int, n.50 : int, k.51 : int ref) : () =
  let t.53 : int = read k.51.0
  let t.54 : bool = lt@int t.53 n.50
  let () = match (t.54)
    | true =>
      let t.55 : int = read k.51.0
      let t.56 : int = call fn.3 (t.55, c.49)
      let () = write k.51.0 t.56
      let () = call while.52 (c.49, n.50, k.51)
      in ()
    | false =>
      in ()
  in ()
fun never.6 (x.62 : int, c.60 : int) : (int) =
  in (x.62)
fun each.8 (n.66 : int, a.63 : int ref, b.64 : int ref) : () =
  let () = call go.9 (0:int, a.63, b.64, n.66)
  in ()
fun go.9 (i.70 : int, a.67 : int ref, b.68 : int ref, n.69 : int) : () =
  let t.71 : bool = lt@int i.70 n.69
  let () = match (t.71)
    | true =>
      let () = call fn.7 (i.70, a.67, b.68)
      let t.72 : int = add@int i.70 1:int
      let () = call go.9 (t.72, a.67, b.68, n.69)
      in ()
    | false =>
      in ()
  in ()
|};
    (* Each instance calls its own code (seed: leave the code out of the key,
       and both calls reach one instance). *)
    case "two fns at one loop"
      {|fun each (f : int -> unit, n) =
  let fun go i = if i < n then (f i; go (i + 1)) else () in go 0 end
fun main () = let val a = ref 0 val b = ref 0 in
  each (fn i => a := i, 3); each (fn i => b := i, 3) end
|}
      {|fun main.0 () : () =
  let a.7 : int ref = ref (0:int)
  let b.8 : int ref = ref (0:int)
  let () = call each.2 (3:int, a.7)
  let () = call each.4 (3:int, b.8)
  in ()
fun fn.1 (i.10 : int, a.9 : int ref) : () =
  let () = write a.9.0 i.10
  in ()
fun fn.3 (i.12 : int, b.11 : int ref) : () =
  let () = write b.11.0 i.12
  in ()
fun each.2 (n.15 : int, a.13 : int ref) : () =
  let () = call go.5 (0:int, a.13, n.15)
  in ()
fun each.4 (n.18 : int, b.16 : int ref) : () =
  let () = call go.6 (0:int, b.16, n.18)
  in ()
fun go.5 (i.21 : int, a.19 : int ref, n.20 : int) : () =
  let t.22 : bool = lt@int i.21 n.20
  let () = match (t.22)
    | true =>
      let () = call fn.1 (i.21, a.19)
      let t.23 : int = add@int i.21 1:int
      let () = call go.5 (t.23, a.19, n.20)
      in ()
    | false =>
      in ()
  in ()
fun go.6 (i.26 : int, b.24 : int ref, n.25 : int) : () =
  let t.27 : bool = lt@int i.26 n.25
  let () = match (t.27)
    | true =>
      let () = call fn.3 (i.26, b.24)
      let t.28 : int = add@int i.26 1:int
      let () = call go.6 (t.28, b.24, n.25)
      in ()
    | false =>
      in ()
  in ()
|};
    (* Each entry passes the refs it has (seed: pass what the code holds
       reversed). *)
    case "one fn, its function entered twice with different refs"
      {|fun ap (f : int -> unit) = f 1
fun move (a, b, u : unit) = ap (fn i => (u; a := !b + i))
fun main () = let val a = ref 1 val b = ref 2 in
  move (a, b, ()); move (b, a, ()) end
|}
      {|fun main.0 () : () =
  let a.4 : int ref = ref (1:int)
  let b.5 : int ref = ref (2:int)
  let () = call move.1 (a.4, b.5)
  let () = call move.1 (b.5, a.4)
  in ()
fun move.1 (a.6 : int ref, b.7 : int ref) : () =
  let () = call ap.3 (a.6, b.7)
  in ()
fun fn.2 (i.10 : int, a.8 : int ref, b.9 : int ref) : () =
  let t.11 : int = read b.9.0
  let t.12 : int = add@int t.11 i.10
  let () = write a.8.0 t.12
  in ()
fun ap.3 (a.13 : int ref, b.14 : int ref) : () =
  let () = call fn.2 (1:int, a.13, b.14)
  in ()
|};
    (* What each code holds follows in the order of the parameters (seed:
       reverse the codes on one side, and the types still agree). *)
    case "two codes in one call, a value between them"
      {|fun ap (f : int -> int, n, g : int -> int) = f n + g 2
fun main () = let val r = ref 3 val a = !r val b = a + 1 in
  ap (fn x => x + a, 5, fn x => x * b) end
|}
      {|fun main.0 () : (int) =
  let r.4 : int ref = ref (3:int)
  let a.5 : int = read r.4.0
  let b.6 : int = add@int a.5 1:int
  let t.13 : int = call ap.3 (5:int, a.5, b.6)
  in (t.13)
fun fn.1 (x.8 : int, a.7 : int) : (int) =
  let t.9 : int = add@int x.8 a.7
  in (t.9)
fun fn.2 (x.11 : int, b.10 : int) : (int) =
  let t.12 : int = mul@int x.11 b.10
  in (t.12)
fun ap.3 (n.17 : int, a.14 : int, b.15 : int) : (int) =
  let t.19 : int = call fn.1 (n.17, a.14)
  let t.20 : int = call fn.2 (2:int, b.15)
  let t.21 : int = add@int t.19 t.20
  in (t.21)
|};
    (* Its parameter is a value, so the closure in the region holds one
       function (seed: read the fn's own text alone, and it holds what the
       code does). *)
    case "a fn written with at"
      {|fun ap (f : int -> int, n) = let fun h x = f x in
  region r limit 1024 in let val g = (fn x => h x) at r in g n end end end
fun main () = let val k = ref 1 val j = !k in ap (fn x => x + j, 2) end
|}
      {|fun main.0 () : (int) =
  let k.3 : int ref = ref (1:int)
  let j.4 : int = read k.3.0
  let t.9 : (int -> int) = fn fn.8 (j.4)
  let t.10 : int = call ap.1 (t.9, 2:int)
  in (t.10)
fun fn.8 (x.6 : int, j.5 : int) : (int) =
  let t.7 : int = add@int x.6 j.5
  in (t.7)
fun ap.1 (f.11 : (int -> int), n.12 : int) : (int) =
  let t.20 : int = region r.13 limit 1024
    let g.18 : (int -> int) = fn g.17 (f.11) at r.13
    let t.19 : int = call g.17 with g.18 (n.12)
    in (t.19)
  in (t.20)
fun g.17 (x.15 : int, f.14 : (int -> int)) : (int) =
  let t.16 : int = call h.2 (x.15, f.14)
  in (t.16)
fun h.2 (x.22 : int, f.21 : (int -> int)) : (int) =
  let t.23 : int = call value f.21 (x.22)
  in (t.23)
|};
    (* The leaf dropped is the one the parameter has among those of the
       record. *)
    case "a record parameter, a guard and values of several leaves"
      {|fun ap {f : int -> int, m, n} = f m + n
fun on f if f 0 > 1 = f 1
  | on _ = 7
fun main () = let val r = ref 3 val p = (!r, r) in
  ap {m = 1, n = 2, f = fn x => x + #1 p + !(#2 p)} + on (fn x => x + #1 p) end
|}
      {|fun main.0 () : (int) =
  let r.5 : int ref = ref (3:int)
  let t.6 : int = read r.5.0
  let t.13 : int = call ap.2 (1:int, 2:int, t.6, r.5)
  let t.18 : int = call on.4 (t.6, r.5)
  let t.19 : int = add@int t.13 t.18
  in (t.19)
fun fn.1 (x.9 : int, p.7 : int, p.8 : int ref) : (int) =
  let t.10 : int = add@int x.9 p.7
  let t.11 : int = read p.8.0
  let t.12 : int = add@int t.10 t.11
  in (t.12)
fun fn.3 (x.16 : int, p.14 : int, p.15 : int ref) : (int) =
  let t.17 : int = add@int x.16 p.14
  in (t.17)
fun ap.2 (m.23 : int, n.24 : int, p.20 : int, p.21 : int ref) : (int) =
  let t.25 : int = call fn.1 (m.23, p.20, p.21)
  let t.26 : int = add@int t.25 n.24
  in (t.26)
fun on.4 (p.27 : int, p.28 : int ref) : (int) =
  let t.34 : int = match ()
    |  if
        let t.31 : int = call fn.3 (0:int, p.27, p.28)
        let t.32 : bool = gt@int t.31 1:int
        in (t.32)
      =>
      let t.33 : int = call fn.3 (1:int, p.27, p.28)
      in (t.33)
    |  =>
      in (7:int)
  in (t.34)
|};
    (* The argument given is evaluated where the use stands, before the one
       after it, and the code passes it on; the second stage of [three] is a
       closure that the first builds; and a function that returns its loop
       builds that over what the code holds (seed: pass what the code holds
       before its argument, and the types still agree). *)
    case "functions named with arguments missing"
      {|fun three a b c = a - b * c : int
fun ap (f : int -> int -> int, n) = f n (n + 1)
fun some p = let fun go n = if p n then n else go (n + 1) in go end
fun above a b = a < b : bool
fun main () = let val r = ref 1 in ap (three (!r), (r := 5; !r)) + some (above (!r)) 0 end
|}
      {|fun main.0 () : (int) =
  let r.8 : int ref = ref (1:int)
  let t.9 : int = read r.8.0
  let () = write r.8.0 5:int
  let t.18 : int = read r.8.0
  let t.19 : int = call ap.2 (t.18, t.9)
  let t.20 : int = read r.8.0
  let t.24 : (int -> int) = call some.5 (t.20)
  let t.25 : int = call value t.24 (0:int)
  let t.26 : int = add@int t.19 t.25
  in (t.26)
fun three.16 (arg.12 : int, arg.13 : int, arg.14 : int) : (int) =
  let three.15 : int = call three.3 (arg.13, arg.14, arg.12)
  in (three.15)
fun three.1 (arg.10 : int, arg.11 : int) : ((int -> int)) =
  let three.17 : (int -> int) = fn three.16 (arg.11, arg.10)
  in (three.17)
fun above.4 (arg.21 : int, arg.22 : int) : (bool) =
  let above.23 : bool = call above.6 (arg.22, arg.21)
  in (above.23)
fun ap.2 (n.29 : int, arg.27 : int) : (int) =
  let t.30 : (int -> int) = call three.1 (n.29, arg.27)
  let t.31 : int = add@int n.29 1:int
  let t.32 : int = call value t.30 (t.31)
  in (t.32)
fun three.3 (a.33 : int, b.34 : int, c.35 : int) : (int) =
  let t.36 : int = mul@int b.34 c.35
  let t.37 : int = sub@int a.33 t.36
  in (t.37)
fun some.5 (arg.38 : int) : ((int -> int)) =
  let t.44 : (int -> int) = fn go.43 (arg.38)
  in (t.44)
fun go.43 (arg.40 : int, arg.41 : int) : (int) =
  let go.42 : int = call go.7 (arg.40, arg.41)
  in (go.42)
fun above.6 (a.45 : int, b.46 : int) : (bool) =
  let t.47 : bool = lt@int a.45 b.46
  in (t.47)
fun go.7 (n.49 : int, arg.48 : int) : (int) =
  let t.50 : bool = call above.4 (n.49, arg.48)
  let t.53 : int = match (t.50)
    | true =>
      in (n.49)
    | false =>
      let t.51 : int = add@int n.49 1:int
      let t.52 : int = call go.7 (t.51, arg.48)
      in (t.52)
  in (t.53)
|};
    (* The call passes the region that is open, and a value instance has its
       own code. *)
    case "a code that takes a region, and one in a polymorphic value"
      {|datatype list = Nil | Cons of int * list
fun w (f : region -> int) = region r limit 64 in f r end
fun ap (f : int -> int) = f 1
fun main () = let val k = ref 5 val g = fn y => (ap (fn x => x + !k); y) in
  w (fn s => case Cons (!k, Nil) at s of Cons (n, _) => n | Nil => 0)
  + (if g true then g 1 else 0) end
|}
      {|datatype list.0 =
  | Nil
  | Cons of int, list.0
fun main.0 () : (int) =
  let k.7 : int ref = ref (5:int)
  let g.16 : (bool -> bool) = fn g.15 (k.7)
  let g.25 : (int -> int) = fn g.24 (k.7)
  let t.32 : int = call w.2 (k.7)
  let t.33 : bool = call g.15 with g.16 (true)
  let t.35 : int = match (t.33)
    | true =>
      let t.34 : int = call g.24 with g.25 (1:int)
      in (t.34)
    | false =>
      in (0:int)
  let t.36 : int = add@int t.32 t.35
  in (t.36)
fun fn.3 (x.11 : int, k.10 : int ref) : (int) =
  let t.12 : int = read k.10.0
  let t.13 : int = add@int x.11 t.12
  in (t.13)
fun g.15 (y.9 : bool, k.8 : int ref) : (bool) =
  let t.14 : int = call ap.4 (k.8)
  in (y.9)
fun fn.5 (x.20 : int, k.19 : int ref) : (int) =
  let t.21 : int = read k.19.0
  let t.22 : int = add@int x.20 t.21
  in (t.22)
fun g.24 (y.18 : int, k.17 : int ref) : (int) =
  let t.23 : int = call ap.6 (k.17)
  in (y.18)
fun fn.1 region r.27 (k.26 : int ref) : (int) =
  let t.28 : int = read k.26.0
  let t.29 : list.0 = Cons (t.28, Nil) at r.27
  let t.31 : int = match (t.29)
    | Cons (n.30, _) =>
      in (n.30)
    | Nil =>
      in (0:int)
  in (t.31)
fun w.2 (k.37 : int ref) : (int) =
  let t.41 : int = region r.39 limit 64
    let t.40 : int = call fn.1 (k.37) passing r.39
    in (t.40)
  in (t.41)
fun ap.4 (k.42 : int ref) : (int) =
  let t.44 : int = call fn.3 (1:int, k.42)
  in (t.44)
fun ap.6 (k.45 : int ref) : (int) =
  let t.47 : int = call fn.5 (1:int, k.45)
  in (t.47)
|};
  ]

(* The builds of a program. *)

let given = { Driver.chosen with closures = Give_code Mono.chosen_figures }
let kept = { Driver.chosen with closures = Keep_closures }

(* Inlining's figures at which every callee it may copy is copied. *)
let every_copy : Inlining.switch = Copy_calls { small = 10_000; spread = 10_000; loops = 10_000; heads = 10_000 }

let refusal_text : Driver.refusal -> string = function
  | Refused texts -> "refused: " ^ String.concat "; " texts
  | Internal text -> "internal: " ^ text

let made = function
  | Ok made -> made
  | Error refusal -> Alcotest.fail (refusal_text refusal)

let built options text = made (Driver.program options ~path:"t" text)
let image program = made (Driver.image program)

let mentions part text =
  let length = String.length part in
  let rec from i =
    i + length <= String.length text
    && (String.equal (String.sub text i length) part || from (i + 1))
  in
  from 0

let fell_back = "\nthe program as written built, every call kept, since this was refused: "

(* The end-to-end programs with a call that gives code. *)
let giving_end_to_end = [ "closures.sml"; "numbers_as_text.sml"; "regions.sml" ]

(* The checks of a core program accept the one with functions as code, and so
   does the rest of the build: of the end-to-end programs, few of which give
   code, and of the tuning benchmarks that do. *)
let corpus =
  let accepted ~gives name text =
    Alcotest.test_case name `Quick (fun () ->
        let program = built given text in
        Alcotest.(check bool) "compiled with code" gives (Driver.gives_code program);
        Alcotest.(check bool)
          "accepted" false
          (mentions fell_back (made (Driver.listing program))))
  in
  let end_to_end =
    List.filter
      (fun file -> Filename.check_suffix file ".sml")
      (List.sort String.compare
         (Array.to_list (Sys.readdir "end_to_end")))
  in
  List.map
    (fun file ->
      accepted ~gives:(List.mem file giving_end_to_end) file
        (read_file ("end_to_end/" ^ file)))
    end_to_end
  @ List.map
      (fun name -> accepted ~gives:true name (read_file (benchmark_path name)))
      [
        "life"; "fannkuch"; "mpuz"; "storage"; "bounce"; "knuth-bendix";
        "navier-stokes"; "splay";
      ]

(* The listing says which program it is of: with the switch on it ends with
   the instances of the program with functions as code. *)
let listed () =
  let text =
    each ^ "fun main () = let val r = ref 0 in each (fn i => r := !r + i, 3); \
            !r end"
  in
  let part listing =
    let lines = String.split_on_char '\n' listing in
    let rec after = function
      | "functions as code" :: rest -> rest
      | _ :: rest -> after rest
      | [] -> []
    in
    List.filter (fun line -> not (String.starts_with ~prefix:"datatype" line)) (after lines)
  in
  let listing options = part (made (Driver.listing (built options text))) in
  Alcotest.check strings "nothing with the switch off" [] (listing kept);
  Alcotest.check strings "the instances"
    [
      "function main.0 = main";
      "function each.2 = each given f = fn.1 (t:3:42)";
      "function go.3 = go in each.2";
      "";
    ]
    (listing given)

(* A program none of whose calls gives code is compiled as written. *)
let nothing_given () =
  let text = "fun main () = let val h = fn x => x + 1 in h 2 end" in
  let program = built given text in
  Alcotest.(check bool) "no code" false (Driver.gives_code program);
  Alcotest.(check bool) "the image as written" true (image program = image (built kept text))

(* The builds of one prepared program are those of the program built anew each
   time, to the byte, whatever was built before them (seed: a build that
   leaves a name's number in its image). *)
let prepared_once () =
  let text =
    "fun each (f : int -> int, n) = if n = 0 then 0 else f n + each (f, n - 1)\n\
     fun twice (x : int) = x * 2\n\
     fun main () = let val k = !(ref 3) in each (fn x => x + k, 4) + each (twice, 3) end"
  in
  let prepared = made (Driver.prepared ~path:"t" text) in
  let builds =
    [ Driver.chosen; kept; { kept with closures = Give_code Mono.chosen_figures };
      { Driver.chosen with order = Ssa_order; merging = Emit_every } ]
  in
  List.iter
    (fun options ->
      Alcotest.(check bool) "the image of a build of its own" true
        (image (built options text) = image (made (Driver.build options prepared))))
    (builds @ List.rev builds)

(* A build that falls back is the build of the program as written with every
   call kept, whether copies were asked for or not, and says what refused the
   other (seed: raise the refusal, and the build stops).  Every ref stays an
   object, so what a program reads from one is a number that no build knows. *)
let falls_back ?(app = fun options text -> Driver.program options ~path:"t" text) text refusal =
  let as_written = image (made (app { kept with refs = Keep_refs } text)) in
  List.iter
    (fun calls ->
      let program = made (app { given with calls; refs = Keep_refs } text) in
      Alcotest.(check bool) "no code" false (Driver.gives_code program);
      Alcotest.(check bool) "the image as written" true (image program = as_written);
      let listing = made (Driver.listing program) in
      Alcotest.(check bool)
        "the listing names the check" true
        (mentions fell_back listing && mentions refusal listing))
    [ Inlining.Keep_calls; every_copy ]

(* [go] takes ten words with its loop's bound, eleven with a closure and
   fourteen with the four leaves of the code. *)
let refused_by_a_check () =
  falls_back
    "fun each (f : int -> int, n) =\n\
    \  let fun go (a, b, c, d, e, g, h, i, j) =\n\
    \        if a = n then b + c + d + e + g + h + i + j\n\
    \        else f a + go (a + 1, c, d, e, g, h, i, j, b)\n\
    \  in go (0, 1, 2, 3, 4, 5, 6, 7, 8) end\n\
     fun main () =\n\
    \  let val r = ref 1 val (p, q, s, t) = (!r, !r + 1, !r + 2, !r + 3)\n\
    \  in each (fn x => x * p + q * s + t, 3) end"
    "go uses p (1 word), q (1 word)"

(* The code holds sixty values at once and is built in the entry's frame. *)
let refused_by_the_stack () =
  let names = List.init 60 (fun i -> Printf.sprintf "b%d" i) in
  let text =
    Printf.sprintf
      "fun ap (f : int -> int, n) = f n + 1\n\
       fun main () = let val r = ref 1 in ap (fn x => let %s in x * (%s) end, !r) end"
      (String.concat " "
         (List.mapi (fun i name -> Printf.sprintf "val %s = x + %d" name i) names))
      (String.concat " + " names)
  in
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
  falls_back
    ~app:(fun options text -> Driver.app options ~kinds:(Kinds.release ()) ~manifest ~path:"t" text)
    text "stack_bytes is 128";
  Alcotest.(check bool)
    "with room, compiled with code" true
    (Driver.gives_code
       (made
          (Driver.app given ~kinds:(Kinds.release ())
             ~manifest:
               { manifest with
                 classes =
                   List.map
                     (fun (c : Manifest.process_class) -> { c with stack_bytes = Some 1024 })
                     manifest.classes }
             ~path:"t" text)))

(* The verdicts are those on the program as written: a build whose loop
   allocates nothing but the closure is refused, with one diagnostic, under
   every setting (seed: check the program with functions as code alone). *)
let one_verdict () =
  let text =
    "fun each (f : int -> int, n) =\n\
    \  let fun go (i, sum) = if i < n then go (i + 1, sum + f i) else sum in go (0, 0) end\n\
     @noheap fun total (k, n) = each (fn i => i + k, n)\n\
     fun main () = total (2, 3)"
  in
  let refusal options =
    match Driver.program options ~path:"t" text with
    | Ok _ -> Alcotest.fail "a heap closure in a @noheap function was built"
    | Error refusal -> refusal_text refusal
  in
  let as_written = refusal kept in
  Alcotest.(check bool) "the check" true
    (mentions "total is annotated @noheap" as_written);
  List.iter
    (fun options -> Alcotest.(check string) "one refusal" as_written (refusal options))
    [ given; { given with calls = every_copy }; { kept with calls = every_copy } ]

(* Where every build is refused, the diagnostic is the one of the program as
   written with its calls kept. *)
let refused_either_way () =
  let names = List.init 300 (fun i -> Printf.sprintf "b%d" i) in
  let text =
    Printf.sprintf
      "fun ap (f : int -> int, n) = f n + 1\n\
       fun wide x = let %s in x * (%s) end\n\
       fun main () = let val r = ref 1 in ap (fn x => x + !r, 2) + wide (!r) + wide 2 end"
      (String.concat " "
         (List.mapi (fun i name -> Printf.sprintf "val %s = x + %d" name i) names))
      (String.concat " + " names)
  in
  match (Driver.program given ~path:"t" text, Driver.program kept ~path:"t" text) with
  | Error on, Error off ->
      Alcotest.(check string) "one refusal" (refusal_text off) (refusal_text on)
  | Ok _, _ | _, Ok _ -> Alcotest.fail "a frame of 300 slots was built"

let () =
  let case name run = Alcotest.test_case name `Quick run in
  Alcotest.run "functions_as_code"
    [
      ("parameters that take code", taken);
      ("parameters passed on", passed_on);
      ("values", values);
      ("declined", declines);
      ("holdings", holds);
      ("lookup", [ case "each call's instance is found" found ]);
      ("basis", [ case "every function given a function" basis ]);
      ("tuning benchmarks", benchmarks);
      ("core programs", core_programs);
      ("corpus", corpus);
      ( "builds",
        [
          case "the listing" listed;
          case "no call gives code" nothing_given;
          case "builds of one prepared program" prepared_once;
          case "refused by the limits of a call" refused_by_a_check;
          case "refused by the manifest's stack" refused_by_the_stack;
          case "one verdict under every setting" one_verdict;
          case "refused as written too" refused_either_way;
        ] );
    ]
